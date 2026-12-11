import Foundation

public enum CommandDeliverySubmission: Equatable {
    case delivered
    case previewChanged(CommandDeliveryPlan)
    case failed(String)
}

/// The command rooms (指揮室): the saved rooms, and a running engine for each
/// room the owner has started or continued. The work itself is
/// `CommandRoomEngine`'s; this hub saves it and supplies members, settings
/// and quota, and coordinates repository setup, delivery and upgrade.
@MainActor
public final class CommandRoomHub {
    /// Called before `lastError` or `pendingRepository` changes. Rooms change through
    /// the saved state, which reports its own changes.
    public var onChange: (() -> Void)?
    /// The last thing that kept a room from starting, for the owner to read.
    public private(set) var lastError: String? { willSet { onChange?() } }
    /// A room whose folder is not a git repository yet, waiting for the owner to let AI Room initialise it.
    public private(set) var pendingRepository: UUID? { willSet { onChange?() } }

    private let archiveStore: ArchiveState
    private let activity: ActivityState
    public let quotaWaits: CommandQuotaWaits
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
    private let prepareProject: (String, String, [MemberID]) -> ProjectFlowDraft?
    private let selectProject: (UUID) -> Void
    private var engines: [UUID: CommandRoomEngine] = [:]
    /// Cancellation for each room's in-progress delivery or upgrade.
    private var finishingRooms: [UUID: () -> Void] = [:]
    private var repositoryStarts: [UUID: Task<Void, Never>] = [:]
    private var pendingSave: Task<Void, Never>?

    public init(archiveStore: ArchiveState, activity: ActivityState, quotas: AccountQuotas, runner: any CLITaskRunning, dataFolder: URL,
                socketFolder: URL = CommandRoomHub.defaultSocketFolder,
                worktree: CommandWorktree = CommandWorktree(),
                toolExecutable: @escaping () -> URL? = CommandRoomHub.bundledTool,
                makeCommander: @escaping (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
                   = CommandRoomServices.agentSession,
                delivery: CommandRoomDelivery = CommandRoomDelivery(),
                moveAside: (@Sendable (URL) throws -> Void)? = nil,
                prepareProject: @escaping (String, String, [MemberID]) -> ProjectFlowDraft? = { _, _, _ in nil },
                selectProject: @escaping (UUID) -> Void = { _ in },
                notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        quotaWaits = CommandQuotaWaits(state: archiveStore, quotas: quotas, notify: notify)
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
    }

    /// Not a temporary folder: members' sandboxes may write there.
    public nonisolated static var defaultSocketFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIROOMNative", isDirectory: true)
    }

    public nonisolated static func bundledTool() -> URL? {
        guard let tool = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("airoom-command"),
              FileManager.default.isExecutableFile(atPath: tool.path) else { return nil }
        return tool
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }

    public var language: InterfaceLanguage { archive.settings.language }
    private var english: Bool { language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    public var rooms: [CommandRoom] { archive.commandRooms.rooms }
    public func room(_ id: UUID) -> CommandRoom? { rooms.first { $0.id == id } }
    /// Whether the room has a live engine (started or continued since launch).
    public func isOpen(_ id: UUID) -> Bool { engines[id] != nil }
    /// Includes running or settling work, plus repository setup, delivery and upgrade.
    public var anyRunning: Bool { !finishingRooms.isEmpty || !repositoryStarts.isEmpty || engines.keys.contains(where: hasWorkToStop) }
    /// Whether Stop has anything to stop in this room.
    public func hasWorkToStop(_ id: UUID) -> Bool {
        if isInitializing(id) || finishingRooms[id] != nil { return true }
        guard let engine = engines[id] else { return false }
        return engine.isSettling || engine.room.status == .running || engine.hasCommander
    }
    public var pendingApprovalCount: Int { rooms.reduce(0) { $0 + $1.pendingApprovals.count } }

    // MARK: Members

    public var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }
    public var ownerName: String { archive.settings.ownerName }
    public func memberName(_ member: MemberID) -> String { archive.memberName(member) }
    public func executor(of member: MemberID) -> Executor { archiveStore.executor(of: member) }
    /// Commanders need MCP tools, which only Claude Code and Codex load today.
    public func canCommand(_ member: MemberID) -> Bool {
        CommandRoomCapabilities(executor: executor(of: member)).canCommand
    }
    /// Members without MCP tools can work, but AI Room claims and commits their declared files.
    public func usesTools(_ member: MemberID) -> Bool { CommandWorkerRun.loadsTools(executor(of: member)) }

    /// Files a task holds right now; empty when the room is not open.
    public func heldFiles(_ room: UUID, task: UUID) -> [String] { engines[room]?.heldFiles(of: task) ?? [] }

    // MARK: Rooms

    @discardableResult
    public func create(title: String, goal: String, folder: String, commander: MemberID, members: [MemberID], budgetLimit: Int) -> UUID? {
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
    public func start(_ id: UUID) async {
        guard finishingRooms[id] == nil, room(id) != nil, checkpoint(),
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
    public func initializeRepository(_ id: UUID) -> Task<Void, Never>? {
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
                try await self.worktree.ownerRepository.initializeRepository(at: folder, excluding: withheld)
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

    public func isInitializing(_ id: UUID) -> Bool { repositoryStarts[id] != nil }
    public func cancelRepositoryInitialization() { pendingRepository = nil }
    public func clearError() { lastError = nil }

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

    public func send(_ id: UUID, _ text: String) {
        guard finishingRooms[id] == nil else { return }
        engine(for: id)?.ownerSays(text)
    }
    public func pause(_ id: UUID) { engines[id]?.pause() }
    public func setBudget(_ id: UUID, limit: Int) {
        guard finishingRooms[id] == nil else { return }
        engine(for: id)?.setBudgetLimit(limit)
    }

    public func decide(_ id: UUID, approval: UUID, approve: Bool, budgetLimit: Int? = nil) async {
        guard finishingRooms[id] == nil else { return }
        if approve, let pending = room(id)?.pendingApprovals.first(where: { $0.id == approval }),
           case .spend = pending.action, !checkpoint() { return }
        await engine(for: id)?.decide(approval, approve: approve, budgetLimit: budgetLimit)
    }

    /// Stops one room's commander and tasks; it can be continued later.
    public func stop(_ id: UUID) {
        repositoryStarts[id]?.cancel()
        finishingRooms[id]?()
        engines[id]?.stopAll()
        saveNow()
    }

    /// Ends a room for good. Its branch and worktree stay where they are.
    public func end(_ id: UUID) {
        guard finishingRooms[id] == nil else { return }
        repositoryStarts[id]?.cancel()
        engine(for: id)?.end()
        saveNow()
    }

    /// Stop All: every room's commander and tasks, and every lock.
    public func stopAll() {
        repositoryStarts.values.forEach { $0.cancel() }
        finishingRooms.values.forEach { $0() }
        engines.values.forEach { $0.stopAll() }
        saveNow()
    }

    /// After a relaunch nothing resumes by itself: running work is marked
    /// interrupted and each room waits for the owner to continue it.
    public func recoverAfterLaunch(now: Date = .now) {
        var changed = false
        for index in archive.commandRooms.rooms.indices {
            let before = archive.commandRooms.rooms[index]
            archive.commandRooms.rooms[index].markInterrupted(at: now)
            changed = changed || archive.commandRooms.rooms[index] != before
        }
        if changed { archiveStore.persist() }
    }

    public func reloadAfterRestore(now: Date = .now) {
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
    public func canDeliver(_ id: UUID) -> Bool {
        guard finishingRooms[id] == nil, let room = room(id), room.head != nil, !room.branch.isEmpty, room.project == nil else { return false }
        guard let done = room.delivery else { return true }
        return !done.retired && !done.pushed
    }

    /// What handing the branch back would deliver, for the owner to review.
    public func deliveryPlan(_ id: UUID) async -> Result<CommandDeliveryPlan, Error> {
        guard finishingRooms[id] == nil else { return .failure(CommandDeliveryError.busy) }
        guard canDeliver(id), let room = room(id), let workspace = RoomWorkspace(room: room, dataFolder: dataFolder) else {
            return .failure(CommandDeliveryError.notStarted)
        }
        do { return .success(try await delivery.preview(for: room, workspace: workspace)) }
        catch { return .failure(error) }
    }

    public func pullRequestBody(_ id: UUID, plan: CommandDeliveryPlan) -> String {
        CommandRoomDelivery.pullRequestBody(goal: room(id)?.goal ?? "", commits: plan.commits, english: english)
    }

    /// Stops the room, hands its branch back to the owner's repository, and
    /// pushes / opens the pull request / retires the WIP area as the owner chose.
    @discardableResult
    public func deliver(_ id: UUID, approved: CommandDeliveryPlan, push: Bool, openPullRequest: Bool, title: String, body: String) async -> CommandDeliverySubmission {
        guard finishingRooms[id] == nil else { return .failed(CommandDeliveryError.busy.localizedDescription) }
        guard canDeliver(id), let engine = engine(for: id), let workspace = engine.workspace else {
            return .failed(CommandDeliveryError.notStarted.localizedDescription)
        }
        let operation = Task { @MainActor in
            await engine.stopForDelivery()
            try Task.checkCancellation()
            return try await delivery.deliver(engine.room, workspace: workspace, approved: approved,
                                              push: push, openPullRequest: openPullRequest,
                                              title: title, body: body, english: english, moveAside: moveAside)
        }
        finishingRooms[id] = { operation.cancel() }
        refreshActivity()
        defer { finishingRooms[id] = nil; refreshActivity() }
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
    public func projectMembers(_ id: UUID) -> [MemberID] {
        guard let room = room(id) else { return [] }
        let wanted = Set(room.members + [room.commander])
        return enabledMemberIDs.filter(wanted.contains)
    }

    public func canUpgrade(_ id: UUID) -> Bool {
        guard finishingRooms[id] == nil, let room = room(id) else { return false }
        return room.head != nil && !room.branch.isEmpty && room.project == nil && room.delivery?.retired != true && projectMembers(id).count >= 2
    }

    /// Ends the room and opens a project on its WIP area, which then goes
    /// through the project's own steps from the discussion on.
    public func upgradeToProject(_ id: UUID) async {
        guard canUpgrade(id), checkStorage(), let engine = engine(for: id), let workspace = engine.workspace else { return }
        lastError = nil
        let members = projectMembers(id)
        // Preparing the values only validates inputs. Neither project record exists yet.
        guard let draft = prepareProject(engine.room.title, workspace.work.path, members) else {
            lastError = t("沒有建立專案。", "No project was created.")
            return
        }
        let operation = Task { @MainActor in
            await engine.stopForDelivery()
            try Task.checkCancellation()
            try await worktree.verifyLink(workspace)
            try Task.checkCancellation()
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
        }
        finishingRooms[id] = { operation.cancel() }
        refreshActivity()
        defer { finishingRooms[id] = nil; refreshActivity() }
        do {
            try await operation.value
        } catch is CancellationError {
            lastError = t("升級已中止。", "The upgrade was stopped.")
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
            unavailable: { [weak quotaWaits] in quotaWaits?.refreshAvailability($0) },
            quotaFailure: { [weak quotaWaits] member, executor, message in
                quotaWaits?.record(member, executor: executor, message: message)
            },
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
}
