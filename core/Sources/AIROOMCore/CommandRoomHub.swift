import Foundation

/// The command rooms (指揮室) as the owner works with them: make, start, talk to, stop and end
/// a room, and let AI Room set up its repository. The work itself is `CommandRoomEngine`'s;
/// saving is `CommandRoomRecords`', the running engines are `CommandRoomEngines`', and what
/// becomes of a finished room is `CommandRoomHandover`'s.
@MainActor
public final class CommandRoomHub {
    /// Called before `lastError` or `pendingRepository` changes. Rooms change through
    /// the saved state, which reports its own changes.
    public var onChange: (() -> Void)?
    /// The last thing that kept a room from starting, for the owner to read.
    public var lastError: CommandRoomIssue? { records.lastError }
    /// A room whose folder is not a git repository yet, waiting for the owner to let AI Room initialise it.
    public private(set) var pendingRepository: UUID? { willSet { onChange?() } }

    public let quotaWaits: CommandQuotaWaits
    private let activity: ActivityState
    private let worktree: CommandWorktree
    private let records: CommandRoomRecords
    private let engines: CommandRoomEngines
    private let handover: CommandRoomHandover
    private var repositoryStarts: [UUID: Task<Void, Never>] = [:]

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
                notify: @escaping @MainActor (CommandNotice) -> Void) {
        self.activity = activity
        self.worktree = worktree
        quotaWaits = CommandQuotaWaits(state: archiveStore, quotas: quotas, notify: notify)
        records = CommandRoomRecords(state: archiveStore)
        engines = CommandRoomEngines(records: records, quotaWaits: quotaWaits, runner: runner, worktree: worktree,
                                     dataFolder: dataFolder, socketFolder: socketFolder, toolExecutable: toolExecutable,
                                     makeCommander: makeCommander, notify: notify)
        handover = CommandRoomHandover(records: records, engines: engines, worktree: worktree, dataFolder: dataFolder,
                                       delivery: delivery, moveAside: moveAside, prepareProject: prepareProject,
                                       selectProject: selectProject, notify: notify)
        records.onChange = { [weak self] in self?.onChange?() }
        engines.onRoomChange = { [weak self] in self?.refreshActivity() }
        #if os(Windows)
        // A worker can claim files without editing the room. Refresh the
        // Windows task board without changing its date or scheduling a save.
        engines.onClaimsChanged = { [weak self] in self?.onChange?() }
        #endif
        handover.onBusyChange = { [weak self] in self?.refreshActivity() }
    }

    /// Not a temporary folder: members' sandboxes may write there.
    public nonisolated static var defaultSocketFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIROOMNative", isDirectory: true)
    }

    public nonisolated static func bundledTool() -> URL? {
        ExecutableDiscovery.companion(named: CommandAgentPlan.executableName)
    }

    private var archive: SavedState {
        get { records.archive }
        set { records.archive = newValue }
    }

    public var language: InterfaceLanguage { records.language }

    public var rooms: [CommandRoom] { records.rooms }
    public func room(_ id: UUID) -> CommandRoom? { records.room(id) }
    /// Whether the room has a live engine (started or continued since launch).
    public func isOpen(_ id: UUID) -> Bool { engines[id] != nil }
    /// Includes running or settling work, plus repository setup, delivery and upgrade.
    public var anyRunning: Bool { handover.anyBusy || !repositoryStarts.isEmpty || engines.anyWorking }
    /// Whether Stop has anything to stop in this room.
    public func hasWorkToStop(_ id: UUID) -> Bool {
        isInitializing(id) || handover.isBusy(id) || engines.isWorking(id)
    }
    public var pendingApprovalCount: Int { rooms.reduce(0) { $0 + $1.pendingApprovals.count } }

    // MARK: Members

    public var enabledMemberIDs: [MemberID] { records.state.enabledMemberIDs }
    public var ownerName: String { archive.settings.ownerName }
    public func memberName(_ member: MemberID) -> String { archive.memberName(member) }
    public func executor(of member: MemberID) -> Executor { records.state.executor(of: member) }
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
        guard records.checkStorage() else { return nil }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let room = CommandRoom(title: title.isEmpty ? AppName.commandRoom.text(in: archive.settings.language) : title, goal: goal, folder: folder,
                               commander: commander, members: members, budget: CommandBudget(limit: budgetLimit))
        archive.commandRooms.rooms.append(room)
        guard records.checkpoint() else {
            archive.commandRooms.rooms.removeAll { $0.id == room.id }
            return nil
        }
        return room.id
    }

    /// Starts a new room, or continues a paused one with a new commander conversation.
    public func start(_ id: UUID) async {
        guard !handover.isBusy(id), room(id) != nil, records.checkpoint(),
              let engine = engines.open(id) else { return }
        records.clearError()
        do {
            try await engine.resume()
        } catch is CancellationError {
            records.saveNow()
        } catch CommandRoomError.notRepository {
            pendingRepository = id
            records.saveNow()
        } catch {
            records.fail(.operationFailed(detail: error.localizedDescription))
            records.saveNow()
        }
        refreshActivity()
    }

    /// The owner agreed: `git init` the room's folder with sensitive files left
    /// out through `.git/info/exclude`, make the first commit, then start.
    @discardableResult
    public func initializeRepository(_ id: UUID) -> Task<Void, Never>? {
        guard pendingRepository == id, !isInitializing(id), let room = room(id) else { return nil }
        pendingRepository = nil
        guard records.checkStorage() else { return nil }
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
                guard self.records.checkpoint() else { return }
                try await self.worktree.ownerRepository.initializeRepository(at: folder, excluding: withheld)
                try Task.checkCancellation()
                await self.start(id)
            } catch is CancellationError {
                return
            } catch {
                self.records.fail(.operationFailed(detail: error.localizedDescription))
            }
        }
        repositoryStarts[id] = startup
        refreshActivity()
        return startup
    }

    public func isInitializing(_ id: UUID) -> Bool { repositoryStarts[id] != nil }
    public func cancelRepositoryInitialization() { pendingRepository = nil }

    public func clearError() { records.clearError() }

    package func flushPendingSave() { records.flushPendingSave() }

    public func send(_ id: UUID, _ text: String) {
        guard !handover.isBusy(id) else { return }
        engines.open(id)?.ownerSays(text)
    }
    public func pause(_ id: UUID) { engines[id]?.pause() }
    public func setBudget(_ id: UUID, limit: Int) {
        guard !handover.isBusy(id) else { return }
        engines.open(id)?.setBudgetLimit(limit)
    }

    public func decide(_ id: UUID, approval: UUID, approve: Bool, budgetLimit: Int? = nil) async {
        guard !handover.isBusy(id) else { return }
        if approve, let pending = room(id)?.pendingApprovals.first(where: { $0.id == approval }),
           case .spend = pending.action, !records.checkpoint() { return }
        await engines.open(id)?.decide(approval, approve: approve, budgetLimit: budgetLimit)
    }

    /// Stops one room's commander and tasks; it can be continued later.
    public func stop(_ id: UUID) {
        repositoryStarts[id]?.cancel()
        handover.stop(id)
        engines[id]?.stopAll()
        records.saveNow()
    }

    /// Ends a room for good. Its branch and worktree stay where they are.
    public func end(_ id: UUID) {
        guard !handover.isBusy(id) else { return }
        repositoryStarts[id]?.cancel()
        engines.open(id)?.end()
        records.saveNow()
    }

    /// Stop All: every room's commander and tasks, and every lock.
    public func stopAll() {
        repositoryStarts.values.forEach { $0.cancel() }
        handover.stopAll()
        engines.stopAll()
        records.saveNow()
    }

    /// After a relaunch nothing resumes by itself: running work is marked
    /// interrupted and each room waits for the owner to continue it.
    public func recoverAfterLaunch(now: Date = .now) {
        StateRecovery.recoverCommands(in: records.state, now: now)
    }

    public func reloadAfterRestore(now: Date = .now) {
        records.dropPendingSave()
        engines.discardAll()
        pendingRepository = nil
        records.clearError()
        recoverAfterLaunch(now: now)
        refreshActivity()
    }

    // MARK: The end

    /// The branch can go back to the owner: the room made one, did not become a
    /// project (whose folder is the WIP area), and an earlier delivery did not finish.
    public func canDeliver(_ id: UUID) -> Bool { handover.canDeliver(id) }

    /// What handing the branch back would deliver, for the owner to review.
    public func deliveryPlan(_ id: UUID) async -> Result<CommandDeliveryPlan, Error> { await handover.plan(id) }

    public func pullRequestBody(_ id: UUID, plan: CommandDeliveryPlan) -> String { handover.pullRequestBody(id, plan: plan) }

    /// Stops the room, hands its branch back to the owner's repository, and
    /// pushes / opens the pull request / retires the WIP area as the owner chose.
    @discardableResult
    public func deliver(_ id: UUID, approved: CommandDeliveryPlan, push: Bool, openPullRequest: Bool, title: String, body: String) async -> CommandDeliverySubmission {
        await handover.deliver(id, approved: approved, push: push, openPullRequest: openPullRequest, title: title, body: body)
    }

    /// Members a project made from this room would have: its members and its commander.
    public func projectMembers(_ id: UUID) -> [MemberID] { handover.projectMembers(id) }
    public func canUpgrade(_ id: UUID) -> Bool { handover.canUpgrade(id) }

    /// Ends the room and opens a project on its WIP area, which then goes
    /// through the project's own steps from the discussion on.
    public func upgradeToProject(_ id: UUID) async { await handover.upgradeToProject(id) }

    private func refreshActivity() {
        let running = anyRunning
        if activity.commandRoomRunning != running { activity.commandRoomRunning = running }
    }
}
