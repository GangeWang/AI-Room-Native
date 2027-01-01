import Foundation

/// Coordinates a command room's task scheduling, tools, and published record.
///
/// The main actor serializes room state while Git and the CLIs do their work asynchronously.
/// The commit service also serializes Git writes so two tasks never advance the same HEAD at once.
@MainActor
public final class CommandRoomEngine {
    public private(set) var room: CommandRoom {
        didSet {
            if room != oldValue { room.updatedAt = services.now() }
            publish(.room(room))
        }
    }
    /// Called after every change, including transient file claims. Read those
    /// through heldFiles(of:), as they are not part of the saved room.
    public var onChange: ((CommandRoom) -> Void)?

    enum Publication {
        case room(CommandRoom)
        case locks
    }
    var onPublication: ((Publication) -> Void)?

    private func publish(_ change: Publication) {
        onPublication?(change)
        onChange?(room)
    }

    /// A notification to present, separate from the room’s saved log.
    public var onNotice: ((CommandNotice) -> Void)?

    /// How long one commander turn may take before AI Room stops waiting for it.
    static let turnTimeout: TimeInterval = 3_600

    private let services: CommandRoomServices
    private var hub: (any CommandRoomToolLink)?
    private lazy var commander = CommandRoomCommander { [weak self] event in self?.handleCommander(event) }
    private lazy var toolHandler = CommandRoomToolCalls(services: services, commits: commits)
    private lazy var commits = CommandRoomCommits(services: services) { [weak self] event in
        self?.handleCommit(event)
    }
    private lazy var taskRuns: CommandTaskRuns = CommandTaskRuns(services: services, commits: commits, claimRetries: CommandClaimRetries { [weak self] in
        guard let self else { return }
        self.taskRuns.schedule(in: self.taskContext)
    }) { [weak self] task, executor, outcome in
        guard let self else { return }
        await self.taskRuns.runEnded(task, executor: executor, outcome: outcome, in: self.taskContext)
    }
    private var starting = false
    private var startupWaiters: [CheckedContinuation<Void, Never>] = []
    private var startCancelled = false

    public init(room: CommandRoom, services: CommandRoomServices) {
        self.room = room
        self.services = services
    }

    private var english: Bool { services.settings().language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private func line(_ text: CommandLogText, _ details: String...) -> String {
        text.text(details, english: services.settings().language == .english)
    }
    private var replies: CommandRoomReplies { CommandRoomReplies(english: english, name: services.memberName) }
    private var repository: URL { URL(fileURLWithPath: room.folder, isDirectory: true) }

    public var workspace: RoomWorkspace? { RoomWorkspace(room: room, dataFolder: services.dataFolder) }

    /// The tool socket's path while the room is running (for tests and diagnostics).
    public var socketPath: String? { hub?.path }
    public var isCommanderBusy: Bool { commander.isBusy }
    /// A commander conversation (a CLI process) is open, even while the room is paused.
    public var hasCommander: Bool { commander.isOpen }
    public var isStarting: Bool { starting && !startCancelled }
    public var isSettling: Bool { starting || taskRuns.isActive || commits.isPending }
    /// Files `task` holds right now, for the owner's task board.
    public func heldFiles(of task: UUID) -> [String] { commits.heldFiles(of: task) }

    // MARK: Starting and stopping

    /// Creates the workspace the first time, then starts a commander
    /// conversation: the brief for a new room, a summary for one that ran before.
    public func start() async throws {
        guard !starting, room.status != .stopped, room.status != .finished else { return }
        guard !commander.isOpen else { resumeWork(); return }
        starting = true
        startCancelled = false
        defer {
            if room.status == .preparing { room.status = .paused }
            starting = false
            publish(.room(room))
            let waiting = startupWaiters
            startupWaiters.removeAll()
            for waiter in waiting { waiter.resume() }
        }
        publish(.room(room))
        if room.branch.isEmpty { try await prepareWorkspace() }
        try checkStartup()
        guard let workspace else { return }
        commits.prepareFileLocks(in: workspace, pendingApprovals: room.pendingApprovals)
        // Changes already in the worktree (from before a stop or relaunch) are not blamed on the next task.
        if let changes = try? await services.worktree.changes(in: workspace) {
            taskRuns.rememberChanges(changes.map(\.path))
        }
        try checkStartup()
        try await startCommander(in: workspace)
    }

    private func checkStartup() throws {
        guard !startCancelled else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func prepareWorkspace() async throws {
        room.status = .preparing
        let root = try await services.worktree.ownerRepository.repositoryRoot(of: repository)
        try checkStartup()
        guard let root else {
            room.status = .paused
            throw CommandRoomError.notRepository(room.folder)
        }
        if WorktreePath.resolve(root.path, hops: 0) != WorktreePath.resolve(repository.path, hops: 0) {
            log(.system, line(.movedToRepositoryRoot, root.path))
            room.folder = root.path
        }
        let branch = try await services.worktree.ownerRepository.uniqueBranch(title: room.title, date: services.now(), in: root)
        try checkStartup()
        room.branch = branch
        guard let workspace else { return }
        do {
            let executors = Set(room.members.map(services.executor))
            room.head = try await services.worktree.createWorkspace(workspace, from: root, branch: branch, workerExecutors: executors)
        } catch {
            room.branch = ""
            if !startCancelled { room.status = .paused }
            throw error
        }
        log(.system, line(.worktreeReady, workspace.work.path, branch))
    }

    private func startCommander(in workspace: RoomWorkspace) async throws {
        let settings = services.settings()
        let executor = services.executor(room.commander)
        guard let kind = CommandRoomCapabilities(executor: executor).commanderKind else {
            throw CommandRoomError.commanderUnsupported(services.memberName(room.commander))
        }
        guard let tool = services.toolExecutable() else { throw CommandRoomError.toolsMissing }
        let hub = try ensureHub()
        let caller = CommandCaller.commander(room: room.id)
        let launch = CommandAgentPlan.launch(executable: tool, server: .command, socket: hub.path,
                                             secret: hub.register(caller, english: english), english: english)
        let choice = services.runner.modelChoice(for: room.commander)
        let plan = CommandAgentPlan.commander(launch: launch, model: choice.model, effort: choice.effort)
        let session: any CommanderSession
        do { session = try services.makeCommander(executor, workspace.work, plan, choice.model, choice.effort, settings) }
        catch { hub.revoke(caller); throw error }
        let log = room.entries
        let resuming = !room.tasks.isEmpty || log.contains { $0.kind == .commander || $0.kind == .owner }
        let opened = try await commander.start(session, executor: executor, starting: {
            room.status = .running
        }, failed: {
            hub.revoke(caller)
            room.status = .paused
        })
        guard opened else { return }
        let names = room.members.map(services.memberName)
        let brief = CommandPrompt.brief(goal: room.goal, branch: room.branch, members: names, budget: room.budget,
                                        commander: kind, english: english)
        commander.prime(resuming ? CommandPrompt.resume(brief: brief, log: log.map(replies.summary),
                                                          tasks: room.tasks.map(replies.line), english: english) : brief)
        pumpCommander()
        taskRuns.schedule(in: taskContext)
    }

    private func ensureHub() throws -> any CommandRoomToolLink {
        if let hub { return hub }
        let hub = try services.openToolLink(services.socketFolder) { [weak self] caller, call in
            guard let self else { return CommandToolReply("AI Room closed this room.", isError: true) }
            return await self.handle(caller, call)
        }
        self.hub = hub
        return hub
    }

    /// Holds new work: no task starts and the commander gets no message.
    /// Running tasks go on.
    public func pause() {
        guard room.status == .running else { return }
        room.status = .paused
        log(.system, line(.paused))
    }

    /// Continues a paused room; a room with no commander gets a new conversation.
    public func resume() async throws {
        guard room.status != .stopped, room.status != .finished else { return }
        if commander.isOpen { resumeWork() } else { try await start() }
    }

    private func resumeWork() {
        guard room.status == .paused || room.status == .preparing else { return }
        room.status = .running
        taskRuns.schedule(in: taskContext)
        pumpCommander()
    }

    /// Cancels tasks and closes the conversation, keeping the room and its uncommitted work for Continue.
    public func stopAll() {
        let hadWork = isStarting || commander.isOpen || taskRuns.isActive || room.tasks.contains { !$0.status.isFinished }
        startCancelled = true
        commits.stop()
        taskRuns.cancelAll(in: taskContext)
        commander.stop()
        hub?.stop()
        hub = nil
        commits.clearFileLocks()
        if room.status == .running || room.status == .preparing { room.status = .paused }
        toolHandler.wakeWaiters()
        if hadWork {
            log(.system, line(.stoppedAll))
        }
    }

    public func stopForDelivery() async {
        stopAll()
        if starting { await withCheckedContinuation { startupWaiters.append($0) } }
        await commander.drainTurn()
        await commits.drain()
        await taskRuns.drain()
    }

    /// Ends the room for good. Its branch and worktree stay.
    public func end() {
        stopAll()
        room.closeApprovals(at: services.now())
        room.status = .stopped
    }

    // MARK: The owner

    public func ownerSays(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        log(.owner, text)
        deliver(CommandPrompt.owner(String(text.prefix(CommandTools.maxInstruction)), english: english))
    }

    /// 0 means no limit. Lowering it below what is used pauses at the next call.
    public func setBudgetLimit(_ limit: Int) {
        room.budget.limit = max(0, limit)
    }

    public func decide(_ approvalID: UUID, approve: Bool, budgetLimit: Int? = nil) async {
        guard room.status != .stopped, room.status != .finished,
              let index = room.approvals.firstIndex(where: { $0.id == approvalID }),
              room.approvals[index].decision == nil, commits.deciding.insert(approvalID).inserted else { return }
        defer { commits.deciding.remove(approvalID) }
        let approval = room.approvals[index]
        if case .commit(let path, _, _) = approval.action, approve, let task = approval.taskID {
            _ = await commits.submitApproval(approval, task: task, path: path) { self.room }
            return
        }
        room.decideApproval(approvalID, as: approve ? .approved : .rejected, at: services.now())
        switch approval.action {
        case .commit(let path, _, _):
            if let taskID = approval.taskID {
                commits.releaseFile(path, for: taskID)
                taskRuns.schedule(in: taskContext)
                taskRuns.rememberChanges([path])
                log(.approval, line(.commitRejected, path), taskID: taskID)
                deliver(t("[AI Room] 擁有者拒絕提交 \(path)（\(replies.reason(approval.reason))）。改動留在 WIP 區沒有提交。不要繞路做同一件事：換個方法，或回報擁有者。",
                          "[AI Room] The owner rejected the commit of \(path) (\(replies.reason(approval.reason))). The change stays uncommitted in the worktree. Do not do the same thing another way: change approach or report to the owner."))
            }
        case .spend:
            if approve {
                if let budgetLimit { setBudgetLimit(budgetLimit) }
                log(.approval, line(.ownerContinued))
                guard room.budget.allows(1) else { pauseForBudget(); return }
                do {
                    try await resume()
                } catch is CancellationError {
                    return
                } catch {
                    // The log observer can change the preference before the related notification.
                    let language = services.settings().language
                    log(.system, CommandLogText.cannotContinue.text(error.localizedDescription, english: language == .english))
                    onNotice?(.init(kind: .resumeFailed(detail: error.localizedDescription), language: language))
                }
            } else {
                log(.approval, line(.stillOutOfBudget))
            }
        case .push, .openPullRequest:
            // Approving happens through delivery (`delivered`); here only "not now".
            if !approve { log(.approval, line(.keepsBranch)) }
        case .touch:
            break
        }
    }

    // MARK: The end

    /// The branch was handed back (`CommandRoomDelivery`): the room stops for good.
    public func delivered(_ outcome: CommandDeliveryOutcome) {
        stopAll()
        room.delivery = outcome
        room.closeApprovals(at: outcome.at)
        room.status = .finished
        log(.system, replies.delivery(outcome))
    }

    func recycled(_ outcome: CommandDeliveryOutcome, gitDataOnly: Bool) {
        room.delivery = outcome
        log(.system, line(gitDataOnly ? .recycledGitData : .retired))
    }

    #if os(Windows)
    func recordRecycleFailure(_ error: any Error, in workspace: RoomWorkspace, english: Bool) -> [String]? {
        guard var delivery = room.delivery, room.isRetryingRecycle,
              let notes = delivery.recordRefusal(error, workspace: workspace, english: english) else { return nil }
        room.delivery = delivery
        for note in notes { log(.system, note) }
        return notes
    }
    #endif

    /// Produces the project's room record after the caller has stopped and drained the engine.
    public func upgradedRecord(to project: UUID, title: String) -> CommandRoom {
        var record = room
        let now = services.now()
        record.closeApprovals(at: now)
        record.status = .stopped
        record.project = project
        record.updatedAt = now
        record.entries.append(CommandEntry(kind: .system, body: line(.upgraded, title), at: now))
        return record
    }

    // MARK: The commander's conversation

    private func deliver(_ text: String) {
        commander.enqueue(text)
        pumpCommander()
    }

    private func pumpCommander() {
        guard room.status == .running else { return }
        commander.sendNext(timeout: Self.turnTimeout) {
            guard room.budget.allows(1) else { pauseForBudget(); return false }
            room.budget.spend(1)
            return true
        }
    }

    private func handleCommander(_ event: CommandRoomCommander.Event) {
        switch event {
        case .reply(let text):
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { log(.commander, String(line.prefix(8_000)), author: room.commander) }
        case .note(let text):
            log(.system, text)
        case .exited(let reason, let executor):
            commanderExited(reason, executor: executor)
        case .messageNotSent:
            room.budget.refundCall()
        case .turnEnded(let outcome, let executor):
            if outcome == .completed { pumpCommander() }
            else { pauseAfterUnfinishedTurn(outcome, executor: executor) }
        }
    }

    private func handleCommit(_ event: CommandRoomCommits.Event) {
        switch event {
        case .queueChanged:
            publish(.room(room))
        case .locksChanged:
            publish(.locks)
        case .committed(let head, let task):
            room.head = head
            if let index = room.tasks.firstIndex(where: { $0.id == task }) {
                room.tasks[index].commits.append(head)
            }
        case .requestedApproval(let approval):
            room.approvals.append(approval)
        case .decidedApproval(let id, let decision, let date):
            room.decideApproval(id, as: decision, at: date)
        case .schedule:
            taskRuns.schedule(in: taskContext)
        case .log(let kind, let text, let author, let task):
            log(kind, text, author: author, taskID: task)
        case .deliver(let text):
            deliver(text)
        case .notice(let notice):
            onNotice?(notice)
        case .gitFailed(let cause):
            handleGitFailure(cause)
        }
    }

    private func pauseAfterUnfinishedTurn(_ outcome: AgentTurnOutcome, executor: Executor) {
        commander.stopUnfinishedTurn { hub?.revoke(.commander(room: room.id)) }
        if room.status == .running { room.status = .paused }
        let message: String
        switch outcome {
        case .failed(let reason):
            if QuotaSignal.isQuotaFailure(reason) { services.quotaFailure(room.commander, executor, reason) }
            message = line(.turnFailed, String(reason.prefix(2_000)))
        case .notSent:
            message = line(.turnNotSent)
        case .completed, .completionUnconfirmed:
            message = line(.turnUnconfirmed)
        }
        log(.system, message)
        onNotice?(.init(kind: .commanderStopped(room: room.title), language: services.settings().language))
    }

    private func commanderExited(_ reason: String, executor: Executor) {
        hub?.revoke(.commander(room: room.id))
        if QuotaSignal.isQuotaFailure(reason) { services.quotaFailure(room.commander, executor, reason) }
        if room.status == .running { room.status = .paused }
        log(.system, line(.conversationEnded, reason))
        onNotice?(.init(kind: .commanderStopped(room: room.title), language: services.settings().language))
    }

    private func pauseForBudget() {
        if room.status == .running { room.status = .paused }
        guard !room.pendingApprovals.contains(where: { $0.reason == .budgetExhausted }) else { return }
        let approval = CommandApproval(action: .spend(calls: 1), reason: .budgetExhausted, requestedAt: services.now())
        room.approvals.append(approval)
        log(.approval, line(.budgetUsedUp, "\(room.budget.used)", "\(room.budget.limit)"))
        onNotice?(.init(kind: .budgetExhausted(room: room.title), language: services.settings().language))
    }

    // MARK: Tool calls

    public func handle(_ caller: CommandCaller, _ call: CommandToolCall) async -> CommandToolReply {
        await toolHandler.handle(caller, call, readRoom: { self.room }, linkOpen: { self.hub != nil }, apply: handleTool)
    }

    private func handleTool(_ action: CommandRoomToolCalls.Action) {
        switch action {
        case .enqueue(let task): taskRuns.enqueue(task, in: taskContext)
        case .pauseForBudget: pauseForBudget()
        case .cancelPending(let task): taskRuns.cancel(task, running: false, in: taskContext)
        case .cancelRunning(let task): taskRuns.cancel(task, running: true, in: taskContext)
        case .askOwner(let question):
            log(.commander, t("想問你：", "Question for you: ") + question, author: room.commander)
            onNotice?(.init(kind: .question(String(question.prefix(200))), language: services.settings().language))
        case .report(let summary, let done):
            log(.commander, summary, author: room.commander)
            if done {
                log(.system, line(.goalReached))
                if room.delivery == nil, !room.pendingApprovals.contains(where: { $0.action == .openPullRequest(branch: room.branch) }) {
                    room.approvals.append(CommandApproval(action: .openPullRequest(branch: room.branch), reason: .remote, requestedAt: services.now()))
                }
                onNotice?(.init(kind: .reportedDone(room: room.title), language: services.settings().language))
            }
        }
    }

    /// A git step failed. Signs of tampering stop the room.
    private func handleGitFailure(_ error: Error) {
        if let error = error as? CommandWorktreeError {
            switch error {
            case .headMoved, .worktreeLinkChanged:
                if room.status == .running { room.status = .paused }
                log(.system, line(.gitChanged, error.localizedDescription))
                onNotice?(.init(kind: .paused(error), language: services.settings().language))
            default: break
            }
        }
    }

    private var taskContext: CommandTaskRuns.Context {
        .init(readRoom: { self.room }, ensureHub: ensureHub, revoke: { self.hub?.revoke($0) }, emit: handleTaskRun)
    }

    private func handleTaskRun(_ event: CommandTaskRuns.Event) {
        switch event {
        case .edit(let edit): room.applyTaskRunEdit(edit)
        case .pauseForBudget: pauseForBudget()
        case .dispatched(let task): log(.dispatch, task.instruction, author: task.member, taskID: task.id)
        case .cancelled(let task):
            log(.system, line(.taskCancelled), taskID: task)
            toolHandler.wakeWaiters()
        case .settled(let task, let uncommitted, let unclaimed):
            log(.taskResult, replies.detail(task, uncommitted: uncommitted), author: task.member, taskID: task.id)
            if !unclaimed.isEmpty {
                onNotice?(.init(kind: .unclaimedFiles(unclaimed), language: services.settings().language))
            }
            deliver(replies.taskEvent(task, uncommitted: uncommitted))
            toolHandler.wakeWaiters()
        }
    }

    private func log(_ kind: CommandEntryKind, _ body: String, author: MemberID? = nil, taskID: UUID? = nil) {
        room.entries.append(CommandEntry(kind: kind, author: author, body: body, taskID: taskID, at: services.now()))
    }
}
