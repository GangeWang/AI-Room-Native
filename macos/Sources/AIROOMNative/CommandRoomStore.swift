import Combine
import Foundation
import AIROOMCore

enum CommandDeliverySubmission: Equatable {
    case delivered
    case previewChanged(CommandDeliveryPlan)
    case failed(String)
}

/// The command rooms (指揮室): the saved rooms, and a running engine for each
/// room the owner has started or continued. The work itself is
/// `CommandRoomEngine`'s; this store publishes it, saves it, and supplies
/// members, settings and quota.
@MainActor
final class CommandRoomStore: ObservableObject {
    /// The last thing that kept a room from starting, for the owner to read.
    @Published private(set) var lastError: String?
    /// A room whose folder is not a git repository yet, waiting for the owner to let AI Room initialise it.
    @Published private(set) var pendingRepository: UUID?

    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let quotas: AccountQuotaStore
    private let notify: @MainActor (String, String) -> Void
    private let runner: any CLITaskRunning
    private let worktree: CommandWorktree
    private let dataFolder: URL
    private let socketFolder: URL
    private let toolExecutable: () -> URL?
    private let makeCommander: (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
    private let delivery: CommandRoomDelivery
    /// Puts the retired WIP area aside; nil means the Trash.
    private let moveAside: (@Sendable (URL) throws -> Void)?
    private let prepareProject: (String, String, [MemberID]) -> ProjectFlowStore.Draft?
    private let selectProject: (UUID) -> Void
    private var engines: [UUID: CommandRoomEngine] = [:]
    private var finishingRooms: Set<UUID> = []
    private var deliveries: [UUID: Task<CommandDeliveryOutcome, Error>] = [:]
    private var repositoryStarts: [UUID: Task<Void, Never>] = [:]
    private var pendingSave: Task<Void, Never>?
    private var sharedChanges: AnyCancellable?

    init(archiveStore: ArchiveStore, activity: AgentActivity, quotas: AccountQuotaStore, runner: any CLITaskRunning, dataFolder: URL,
         socketFolder: URL = CommandRoomStore.defaultSocketFolder,
         worktree: CommandWorktree = CommandWorktree(),
         toolExecutable: @escaping () -> URL? = CommandRoomStore.bundledTool,
         makeCommander: @escaping (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
            = CommandRoomServices.agentSession,
         delivery: CommandRoomDelivery = CommandRoomDelivery(),
         moveAside: (@Sendable (URL) throws -> Void)? = nil,
         prepareProject: @escaping (String, String, [MemberID]) -> ProjectFlowStore.Draft? = { _, _, _ in nil },
         selectProject: @escaping (UUID) -> Void = { _ in },
         notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.quotas = quotas
        self.runner = runner
        self.dataFolder = dataFolder
        self.socketFolder = socketFolder
        self.worktree = worktree
        self.toolExecutable = toolExecutable
        self.makeCommander = makeCommander
        self.delivery = delivery
        self.moveAside = moveAside
        self.prepareProject = prepareProject
        self.selectProject = selectProject
        self.notify = notify
        sharedChanges = archiveStore.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// Not a temporary folder: members' sandboxes may write there.
    nonisolated static var defaultSocketFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIROOMNative", isDirectory: true)
    }

    nonisolated static func bundledTool() -> URL? {
        guard let tool = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("airoom-command"),
              FileManager.default.isExecutableFile(atPath: tool.path) else { return nil }
        return tool
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }

    var language: InterfaceLanguage { archive.settings.language }
    private var english: Bool { language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var rooms: [CommandRoom] { archive.commandRooms.rooms }
    func room(_ id: UUID) -> CommandRoom? { rooms.first { $0.id == id } }
    /// Whether the room has a live engine (started or continued since launch).
    func isOpen(_ id: UUID) -> Bool { engines[id] != nil }
    /// A room is running, its commander's CLI is still open (a paused room keeps it), or a
    /// task is still running (a paused room lets running tasks finish). Stop All ends all three.
    var anyRunning: Bool { !finishingRooms.isEmpty || !repositoryStarts.isEmpty || engines.keys.contains(where: hasWorkToStop) }
    /// Whether Stop has anything to stop in this room.
    func hasWorkToStop(_ id: UUID) -> Bool {
        if isInitializing(id) || deliveries[id] != nil { return true }
        guard let engine = engines[id] else { return false }
        return engine.isSettling || engine.room.status == .running || engine.hasCommander
    }
    var pendingApprovalCount: Int { rooms.reduce(0) { $0 + $1.pendingApprovals.count } }

    // MARK: Members

    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }
    var ownerName: String { archive.settings.ownerName }
    var labels: CommandRoomLabels { CommandRoomLabels(language: language, name: { [unowned self] in self.memberName($0) }) }
    func memberName(_ member: MemberID) -> String { archive.memberName(member) }
    func executor(of member: MemberID) -> Executor { archiveStore.executor(of: member) }
    /// Commanders need MCP tools, which only Claude Code and Codex load today.
    func canCommand(_ member: MemberID) -> Bool {
        CommandRoomCapabilities(executor: executor(of: member)).canCommand
    }
    /// Members without MCP tools can work, but AI Room claims and commits their declared files.
    func usesTools(_ member: MemberID) -> Bool { CommandWorkerRun.loadsTools(executor(of: member)) }

    /// Files a task holds right now; empty when the room is not open.
    func heldFiles(_ room: UUID, task: UUID) -> [String] { engines[room]?.heldFiles(of: task) ?? [] }

    // MARK: Rooms

    @discardableResult
    func create(title: String, goal: String, folder: String, commander: MemberID, members: [MemberID], budgetLimit: Int) -> UUID? {
        guard checkStorage() else { return nil }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let room = CommandRoom(title: title.isEmpty ? t("指揮室", "Command room") : title, goal: goal, folder: folder,
                               commander: commander, members: members, budget: CommandBudget(limit: budgetLimit))
        archive.commandRooms.rooms.append(room)
        guard checkpoint() else {
            archive.commandRooms.rooms.removeAll { $0.id == room.id }
            return nil
        }
        return room.id
    }

    /// Starts a new room, or continues a paused one with a new commander conversation.
    func start(_ id: UUID) async {
        guard !finishingRooms.contains(id), room(id) != nil, checkpoint(),
              let engine = engine(for: id) else { return }
        lastError = nil
        do {
            try await engine.resume()
        } catch is CancellationError {
            saveNow()
        } catch CommandRoomError.notRepository {
            pendingRepository = id
            saveNow()
        } catch {
            lastError = error.localizedDescription
            saveNow()
        }
        refreshActivity()
    }

    /// The owner agreed: `git init` the room's folder with sensitive files left
    /// out through `.git/info/exclude`, make the first commit, then start.
    @discardableResult
    func initializeRepository(_ id: UUID) -> Task<Void, Never>? {
        guard pendingRepository == id, !isInitializing(id), let room = room(id) else { return nil }
        pendingRepository = nil
        guard checkStorage() else { return nil }
        let folder = URL(fileURLWithPath: room.folder, isDirectory: true)
        let startup = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.repositoryStarts[id] = nil
                self.refreshActivity()
            }
            do {
                let withheld = try await Task.detached { try WorkspaceStaging.survey(folder).map(\.path) }.value
                try Task.checkCancellation()
                guard self.checkpoint() else { return }
                try await self.worktree.initializeRepository(at: folder, excluding: withheld)
                try Task.checkCancellation()
                await self.start(id)
            } catch is CancellationError {
                return
            } catch {
                self.lastError = error.localizedDescription
            }
        }
        repositoryStarts[id] = startup
        refreshActivity()
        return startup
    }

    func isInitializing(_ id: UUID) -> Bool { repositoryStarts[id] != nil }
    func cancelRepositoryInitialization() { pendingRepository = nil }
    func clearError() { lastError = nil }

    private func checkStorage() -> Bool {
        guard archiveStore.storageAvailable else {
            lastError = t("無法儲存指揮室。請先解鎖本機存檔。", "Command rooms cannot be saved. Unlock local storage before starting.")
            return false
        }
        return true
    }

    private func checkpoint() -> Bool {
        guard checkStorage() else { return false }
        do {
            try archiveStore.saveArchive()
            lastError = nil
            return true
        } catch {
            lastError = t("無法儲存指揮室。", "The command room could not be saved.") + " " + error.localizedDescription
            return false
        }
    }

    func send(_ id: UUID, _ text: String) {
        guard !finishingRooms.contains(id) else { return }
        engine(for: id)?.ownerSays(text)
    }
    func pause(_ id: UUID) { engines[id]?.pause() }
    func setBudget(_ id: UUID, limit: Int) {
        guard !finishingRooms.contains(id) else { return }
        engine(for: id)?.setBudgetLimit(limit)
    }

    func decide(_ id: UUID, approval: UUID, approve: Bool, budgetLimit: Int? = nil) async {
        guard !finishingRooms.contains(id) else { return }
        if approve, let pending = room(id)?.pendingApprovals.first(where: { $0.id == approval }),
           case .spend = pending.action, !checkpoint() { return }
        await engine(for: id)?.decide(approval, approve: approve, budgetLimit: budgetLimit)
    }

    /// Stops one room's commander and tasks; it can be continued later.
    func stop(_ id: UUID) {
        repositoryStarts[id]?.cancel()
        deliveries[id]?.cancel()
        engines[id]?.stopAll()
        saveNow()
    }

    /// Ends a room for good. Its branch and worktree stay where they are.
    func end(_ id: UUID) {
        guard !finishingRooms.contains(id) else { return }
        repositoryStarts[id]?.cancel()
        engine(for: id)?.end()
        saveNow()
    }

    /// Stop All: every room's commander and tasks, and every lock.
    func stopAll() {
        repositoryStarts.values.forEach { $0.cancel() }
        deliveries.values.forEach { $0.cancel() }
        engines.values.forEach { $0.stopAll() }
        saveNow()
    }

    /// After a relaunch nothing resumes by itself: running work is marked
    /// interrupted and each room waits for the owner to continue it.
    func recoverAfterLaunch(now: Date = .now) {
        var changed = false
        for index in archive.commandRooms.rooms.indices {
            let before = archive.commandRooms.rooms[index]
            archive.commandRooms.rooms[index].markInterrupted(at: now)
            changed = changed || archive.commandRooms.rooms[index] != before
        }
        if changed { archiveStore.persist() }
    }

    func reloadAfterRestore(now: Date = .now) {
        pendingSave?.cancel()
        pendingSave = nil
        for engine in engines.values {
            engine.onChange = nil
            engine.onNotice = nil
            engine.stopAll()
        }
        engines.removeAll()
        pendingRepository = nil
        lastError = nil
        recoverAfterLaunch(now: now)
        refreshActivity()
    }

    // MARK: The end

    /// The branch can go back to the owner: the room made one, did not become a
    /// project (whose folder is the WIP area), and an earlier delivery did not finish.
    func canDeliver(_ id: UUID) -> Bool {
        guard !finishingRooms.contains(id), let room = room(id), room.head != nil, !room.branch.isEmpty, room.project == nil else { return false }
        guard let done = room.delivery else { return true }
        return !done.retired && !done.pushed
    }

    /// What handing the branch back would deliver, for the owner to review.
    func deliveryPlan(_ id: UUID) async -> Result<CommandDeliveryPlan, Error> {
        guard !finishingRooms.contains(id) else { return .failure(CommandDeliveryError.busy) }
        guard canDeliver(id), let room = room(id), let workspace = RoomWorkspace(room: room, dataFolder: dataFolder) else {
            return .failure(CommandDeliveryError.notStarted)
        }
        do { return .success(try await delivery.preview(for: room, workspace: workspace)) }
        catch { return .failure(error) }
    }

    func pullRequestBody(_ id: UUID, plan: CommandDeliveryPlan) -> String {
        CommandRoomDelivery.pullRequestBody(goal: room(id)?.goal ?? "", commits: plan.commits, english: english)
    }

    /// Stops the room, hands its branch back to the owner's repository, and
    /// pushes / opens the pull request / retires the WIP area as the owner chose.
    @discardableResult
    func deliver(_ id: UUID, approved: CommandDeliveryPlan, push: Bool, openPullRequest: Bool, title: String, body: String) async -> CommandDeliverySubmission {
        guard !finishingRooms.contains(id) else { return .failed(CommandDeliveryError.busy.localizedDescription) }
        guard canDeliver(id), let engine = engine(for: id), let workspace = engine.workspace else {
            return .failed(CommandDeliveryError.notStarted.localizedDescription)
        }
        finishingRooms.insert(id)
        let operation = Task { @MainActor in
            await engine.stopForDelivery()
            try Task.checkCancellation()
            return try await delivery.deliver(engine.room, workspace: workspace, approved: approved,
                                              push: push, openPullRequest: openPullRequest,
                                              title: title, body: body, english: english, moveAside: moveAside)
        }
        deliveries[id] = operation
        refreshActivity()
        defer { deliveries[id] = nil; finishingRooms.remove(id); refreshActivity() }
        lastError = nil
        do {
            let outcome = try await operation.value
            engine.delivered(outcome)
            notify(t("分支已交回", "The branch is handed back"), outcome.pullRequestURL ?? outcome.branch)
            saveNow()
            return .delivered
        } catch is CancellationError {
            saveNow()
            let message = t("交回已中止。", "Delivery was stopped.")
            lastError = message
            return .failed(message)
        } catch CommandDeliveryError.planChanged {
            saveNow()
            do { return .previewChanged(try await delivery.plan(for: engine.room, workspace: workspace)) }
            catch { return deliveryFailed(error) }
        } catch {
            saveNow()
            return deliveryFailed(error)
        }
    }

    private func deliveryFailed(_ error: Error) -> CommandDeliverySubmission {
        let message = error.localizedDescription
        lastError = message
        return .failed(message)
    }

    /// Members a project made from this room would have: its members and its commander.
    func projectMembers(_ id: UUID) -> [MemberID] {
        guard let room = room(id) else { return [] }
        let wanted = Set(room.members + [room.commander])
        return enabledMemberIDs.filter(wanted.contains)
    }

    func canUpgrade(_ id: UUID) -> Bool {
        guard !finishingRooms.contains(id), let room = room(id) else { return false }
        return room.head != nil && !room.branch.isEmpty && room.project == nil && room.delivery?.retired != true && projectMembers(id).count >= 2
    }

    /// Ends the room and opens a project on its WIP area, which then goes
    /// through the project's own steps from the discussion on.
    func upgradeToProject(_ id: UUID) async {
        guard canUpgrade(id), checkStorage(), let engine = engine(for: id), let workspace = engine.workspace else { return }
        lastError = nil
        let members = projectMembers(id)
        // Preparing the values only validates inputs. Neither project record exists yet.
        guard let draft = prepareProject(engine.room.title, workspace.work.path, members) else {
            lastError = t("沒有建立專案。", "No project was created.")
            return
        }
        finishingRooms.insert(id)
        refreshActivity()
        defer { finishingRooms.remove(id); refreshActivity() }
        await engine.stopForDelivery()
        do {
            try await worktree.verifyLink(workspace)
            guard engines[id] === engine, projectMembers(id) == members,
                  let index = archive.commandRooms.rooms.firstIndex(where: { $0.id == id }) else {
                lastError = t("升級期間指揮室或成員有變更，請重新確認。", "The room or its members changed during the upgrade. Review it again.")
                return
            }
            var next = archive
            next.rooms.append(draft.room)
            next.projectFlows.insert(draft.flow, at: 0)
            next.commandRooms.rooms[index] = engine.upgradedRecord(to: draft.flow.id, title: draft.flow.title)
            try archiveStore.saveArchive(next)
            engine.onChange = nil
            engine.onNotice = nil
            engines.removeValue(forKey: id)
            archive = next
            selectProject(draft.flow.id)
        } catch {
            lastError = t("沒有建立專案。", "No project was created.") + " " + error.localizedDescription
        }
    }

    // MARK: Engines

    private func engine(for id: UUID) -> CommandRoomEngine? {
        if let engine = engines[id] { return engine }
        guard let room = room(id) else { return nil }
        let engine = CommandRoomEngine(room: room, services: services())
        engine.onChange = { [weak self] room in self?.update(room) }
        engine.onNotice = { [weak self] title, body in self?.notify(title, body) }
        engines[id] = engine
        return engine
    }

    private func services() -> CommandRoomServices {
        CommandRoomServices(
            runner: runner, worktree: worktree, dataFolder: dataFolder, socketFolder: socketFolder,
            toolExecutable: toolExecutable,
            settings: { [weak self] in self?.archive.settings ?? NativeSettings() },
            executor: { [weak self] in self?.archiveStore.executor(of: $0) ?? .claude },
            memberName: { [weak self] in self?.archive.memberName($0) ?? $0.rawValue },
            persona: { [weak self] member in
                guard let self else { return "" }
                return MemberPersona.workPersona(for: member, in: self.archive)
            },
            unavailable: { [weak self] in self?.unavailable($0) },
            quotaFailure: { [weak self] in self?.recordQuotaWait($0, message: $1) },
            makeCommander: makeCommander)
    }

    private func update(_ room: CommandRoom) {
        guard let index = archive.commandRooms.rooms.firstIndex(where: { $0.id == room.id }) else { return }
        archive.commandRooms.rooms[index] = room
        refreshActivity()
        scheduleSave()
    }

    private func refreshActivity() {
        let running = anyRunning
        if activity.commandRoomRunning != running { activity.commandRoomRunning = running }
    }

    /// Rooms change with every log line; saving waits a moment so a burst is written once.
    private func scheduleSave() {
        guard pendingSave == nil else { return }
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 500_000_000) }
            catch { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        archiveStore.persist()
    }

    // MARK: Quota (the same rules as project quota waits)

    /// Why a member gets no new task now, or nil. Members on one program share
    /// its account, so one member's wait holds them all. Saved, so a relaunch keeps it.
    func unavailable(_ member: MemberID) -> String? {
        let executor = archiveStore.executor(of: member)
        if let index = archive.commandQuotaWaits.firstIndex(where: { ($0.executor ?? archiveStore.executor(of: $0.agent)) == executor }) {
            let wait = archive.commandQuotaWaits[index]
            if QuotaSignal.recovered(wait, quota: quotas.quota(of: member)) {
                archive.commandQuotaWaits.remove(at: index)
                archiveStore.persist()
            } else if let reset = wait.resetAt {
                return t("額度用完了，預計 \(reset.formatted(date: .omitted, time: .shortened)) 恢復。",
                         "Out of quota until about \(reset.formatted(date: .omitted, time: .shortened)).")
            } else {
                return t("額度用完了，還不知道何時恢復。", "Out of quota; the reset time is not known yet.")
            }
        }
        if QuotaSignal.blocks(quotas.quota(of: member)) {
            return t("最新的官方額度顯示已經用完。", "The latest official quota sample shows none left.")
        }
        return nil
    }

    func recordQuotaWait(_ member: MemberID, message: String) {
        let executor = archiveStore.executor(of: member)
        let reset = QuotaSignal.resetHint(message) ?? QuotaSignal.resetAt(quotas.quota(of: member))
        let wait = FlowQuotaWait(agent: member, stage: t("指揮室", "Command room"), resetAt: reset, message: message, executor: executor)
        archive.commandQuotaWaits.removeAll { ($0.executor ?? archiveStore.executor(of: $0.agent)) == executor }
        archive.commandQuotaWaits.append(wait)
        archiveStore.persist()
        notify(t("\(archive.memberName(member)) 的額度用完了", "\(archive.memberName(member)) is out of quota"),
               t("指揮室裡 TA 的工作先停下，不會自動重送。", "Its command room work stops here; nothing is re-sent by itself."))
        guard reset == nil else { return }
        let settings = archive.settings
        Task { [weak self] in
            guard let self else { return }
            let latest = await self.quotas.queryForRecovery(executor, settings: settings)
            guard let reset = QuotaSignal.resetAt(latest),
                  let index = self.archive.commandQuotaWaits.firstIndex(where: { $0.id == wait.id }) else { return }
            self.archive.commandQuotaWaits[index].resetAt = reset
            self.archiveStore.persist()
        }
    }
}
