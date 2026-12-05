import Combine
import Foundation
import AIROOMCore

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
    private let runner: any CLIRunning
    private let worktree: CommandWorktree
    private let dataFolder: URL
    private let socketFolder: URL
    private let toolExecutable: () -> URL?
    private let makeCommander: (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
    private var engines: [UUID: CommandRoomEngine] = [:]
    private var pendingSave: Task<Void, Never>?
    private var sharedChanges: AnyCancellable?

    init(archiveStore: ArchiveStore, activity: AgentActivity, quotas: AccountQuotaStore, runner: any CLIRunning, dataFolder: URL,
         socketFolder: URL = CommandRoomStore.defaultSocketFolder,
         worktree: CommandWorktree = CommandWorktree(),
         toolExecutable: @escaping () -> URL? = CommandRoomStore.bundledTool,
         makeCommander: @escaping (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
            = CommandRoomServices.agentSession,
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
    var anyRunning: Bool { engines.keys.contains(where: hasWorkToStop) }
    /// Whether Stop has anything to stop in this room.
    func hasWorkToStop(_ id: UUID) -> Bool {
        guard let engine = engines[id] else { return false }
        return engine.room.status == .running || engine.hasCommander || engine.room.tasks.contains { $0.status == .running }
    }
    var pendingApprovalCount: Int { rooms.reduce(0) { $0 + $1.pendingApprovals.count } }

    // MARK: Members

    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }
    var ownerName: String { archive.settings.ownerName }
    var labels: CommandRoomLabels { CommandRoomLabels(language: language, name: { [unowned self] in self.memberName($0) }) }
    func memberName(_ member: MemberID) -> String { archive.memberName(member) }
    func executor(of member: MemberID) -> Executor { archiveStore.executor(of: member) }
    /// Commanders need MCP tools, which only Claude Code and Codex load today.
    func canCommand(_ member: MemberID) -> Bool { [.claude, .codex].contains(executor(of: member)) }
    /// Members without MCP tools can work, but AI Room claims and commits their declared files.
    func usesTools(_ member: MemberID) -> Bool { CommandWorkerRun.loadsTools(executor(of: member)) }

    /// Files a task holds right now; empty when the room is not open.
    func heldFiles(_ room: UUID, task: UUID) -> [String] { engines[room]?.heldFiles(of: task) ?? [] }

    // MARK: Rooms

    @discardableResult
    func create(title: String, goal: String, folder: String, commander: MemberID, members: [MemberID], budgetLimit: Int) -> UUID {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let room = CommandRoom(title: title.isEmpty ? t("指揮室", "Command room") : title, goal: goal, folder: folder,
                               commander: commander, members: members, budget: CommandBudget(limit: budgetLimit))
        archive.commandRooms.rooms.append(room)
        archiveStore.persist()
        return room.id
    }

    /// Starts a new room, or continues a paused one with a new commander conversation.
    func start(_ id: UUID) async {
        guard let engine = engine(for: id) else { return }
        lastError = nil
        do {
            try await engine.resume()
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
    func initializeRepository(_ id: UUID) async {
        guard pendingRepository == id, let room = room(id) else { return }
        pendingRepository = nil
        let folder = URL(fileURLWithPath: room.folder, isDirectory: true)
        do {
            let withheld = try await Task.detached { try WorkspaceStaging.survey(folder).map(\.path) }.value
            try await worktree.initializeRepository(at: folder, excluding: withheld)
        } catch {
            lastError = error.localizedDescription
            return
        }
        await start(id)
    }

    func cancelRepositoryInitialization() { pendingRepository = nil }
    func clearError() { lastError = nil }

    func send(_ id: UUID, _ text: String) { engine(for: id)?.ownerSays(text) }
    func pause(_ id: UUID) { engines[id]?.pause() }
    func setBudget(_ id: UUID, limit: Int) { engine(for: id)?.setBudgetLimit(limit) }

    func decide(_ id: UUID, approval: UUID, approve: Bool) async {
        await engine(for: id)?.decide(approval, approve: approve)
    }

    /// Stops one room's commander and tasks; it can be continued later.
    func stop(_ id: UUID) {
        engines[id]?.stopAll()
        saveNow()
    }

    /// Ends a room for good. Its branch and worktree stay where they are.
    func end(_ id: UUID) {
        engine(for: id)?.end()
        saveNow()
    }

    /// Stop All: every room's commander and tasks, and every lock.
    func stopAll() {
        engines.values.forEach { $0.stopAll() }
        saveNow()
    }

    /// After a relaunch nothing resumes by itself: running work is marked
    /// interrupted and each room waits for the owner to continue it.
    func recoverAfterLaunch(now: Date = .now) {
        var changed = false
        for index in archive.commandRooms.rooms.indices {
            let before = archive.commandRooms.rooms[index]
            guard before.status != .finished, before.status != .stopped else { continue }
            archive.commandRooms.rooms[index].markInterrupted(at: now)
            changed = changed || archive.commandRooms.rooms[index] != before
        }
        if changed { archiveStore.persist() }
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
            try? await Task.sleep(nanoseconds: 500_000_000)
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
        if let index = archive.commandQuotaWaits.firstIndex(where: { archiveStore.executor(of: $0.agent) == executor }) {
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
        let wait = FlowQuotaWait(agent: member, stage: t("指揮室", "Command room"), resetAt: reset, message: message)
        archive.commandQuotaWaits.removeAll { archiveStore.executor(of: $0.agent) == executor }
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
