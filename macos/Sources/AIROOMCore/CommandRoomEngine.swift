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
            onChange?(room)
        }
    }
    /// Called after every change, to publish and save the room.
    public var onChange: ((CommandRoom) -> Void)?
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
    private lazy var taskRuns: CommandTaskRuns = CommandTaskRuns(services: services, commits: commits) { [weak self] task, executor, outcome in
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
            onChange?(room)
            let waiting = startupWaiters
            startupWaiters.removeAll()
            for waiter in waiting { waiter.resume() }
        }
        onChange?(room)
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
            log(.system, t("指揮室要從 repo 的最上層開，已改用「\(root.path)」。", "A command room works from the top of the repository, so it uses \(root.path)."))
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
        log(.system, t("WIP 區已建立：\(workspace.work.path)，分支 \(branch)。你 checkout 裡還沒提交的改動不會帶進來。",
                       "The worktree is ready at \(workspace.work.path), on the branch \(branch). Uncommitted changes in your checkout are not included."))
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
        log(.system, t("已暫停：不會開始新任務，也不會送訊息給指揮官。執行中的任務會繼續。",
                       "Paused: no new task starts and the commander gets no messages. Running tasks go on."))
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
            log(.system, t("已全部中止。WIP 區裡還沒提交的改動都保留著。按「繼續」會開新的指揮官對話。",
                           "Everything was stopped. Uncommitted changes stay in the worktree. Continue starts a new commander conversation."))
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
                log(.approval, t("擁有者拒絕提交 \(path)，改動留在 WIP 區。", "The owner rejected committing \(path); the change stays in the worktree."), taskID: taskID)
                deliver(t("[AI Room] 擁有者拒絕提交 \(path)（\(replies.reason(approval.reason))）。改動留在 WIP 區沒有提交。不要繞路做同一件事：換個方法，或回報擁有者。",
                          "[AI Room] The owner rejected the commit of \(path) (\(replies.reason(approval.reason))). The change stays uncommitted in the worktree. Do not do the same thing another way: change approach or report to the owner."))
            }
        case .spend:
            if approve {
                if let budgetLimit { setBudgetLimit(budgetLimit) }
                log(.approval, t("擁有者讓房間繼續。", "The owner let the room continue."))
                guard room.budget.allows(1) else { pauseForBudget(); return }
                do {
                    try await resume()
                } catch is CancellationError {
                    return
                } catch {
                    // The log observer can change the preference before the related notification.
                    let language = services.settings().language
                    let title = language == .english ? "The commander could not continue" : "指揮官無法繼續"
                    log(.system, "\(title) · \(error.localizedDescription)")
                    onNotice?(.init(kind: .resumeFailed(detail: error.localizedDescription), language: language))
                }
            } else {
                log(.approval, t("預算用完，房間維持暫停。", "The budget is used up; the room stays paused."))
            }
        case .push, .openPullRequest:
            // Approving happens through delivery (`delivered`); here only "not now".
            if !approve { log(.approval, t("擁有者先不交回分支。", "The owner is not handing the branch back for now.")) }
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

    /// Produces the project's room record after the caller has stopped and drained the engine.
    public func upgradedRecord(to project: UUID, title: String) -> CommandRoom {
        var record = room
        let now = services.now()
        record.closeApprovals(at: now)
        record.status = .stopped
        record.project = project
        record.updatedAt = now
        let body = t("已升級成專案「\(title)」，專案資料夾就是這間指揮室的 WIP 區。這間指揮室保留為紀錄。",
                     "Upgraded to the project \(title), whose folder is this room's worktree. This room stays as a record.")
        record.entries.append(CommandEntry(kind: .system, body: body, at: now))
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
            onChange?(room)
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
            message = t("指揮官這一輪失敗，本輪預算保留：", "The commander turn failed. This call still counts: ") + String(reason.prefix(2_000))
        case .notSent:
            message = t("訊息未送出，已退回本輪預算。", "The message was not sent. This call was refunded.")
        case .completed, .completionUnconfirmed:
            message = t("無法確認指揮官是否完成這一輪，本輪預算保留。", "The commander's turn did not finish in time or was interrupted. This call still counts.")
        }
        log(.system, message + t(" 房間已暫停。按「繼續」會開新的對話。", " The room is paused. Continue starts a new conversation."))
        onNotice?(.init(kind: .commanderStopped(room: room.title), language: services.settings().language))
    }

    private func commanderExited(_ reason: String, executor: Executor) {
        hub?.revoke(.commander(room: room.id))
        if QuotaSignal.isQuotaFailure(reason) { services.quotaFailure(room.commander, executor, reason) }
        if room.status == .running { room.status = .paused }
        log(.system, t("指揮官的對話結束了（\(reason)）。按「繼續」會開新的對話。",
                       "The commander's conversation ended (\(reason)). Continue starts a new one."))
        onNotice?(.init(kind: .commanderStopped(room: room.title), language: services.settings().language))
    }

    private func pauseForBudget() {
        if room.status == .running { room.status = .paused }
        guard !room.pendingApprovals.contains(where: { $0.reason == .budgetExhausted }) else { return }
        let approval = CommandApproval(action: .spend(calls: 1), reason: .budgetExhausted, requestedAt: services.now())
        room.approvals.append(approval)
        log(.approval, t("預算用完了（已用 \(room.budget.used)／\(room.budget.limit) 次），房間暫停。要繼續請先調高預算再核准。",
                         "The budget is used up (\(room.budget.used) of \(room.budget.limit) calls); the room is paused. Raise the budget, then approve to continue."))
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
                log(.system, t("指揮官回報目標完成，等你看過分支再決定。", "The commander reports the goal reached; the branch waits for your review."))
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
                log(.system, t("偵測到 AI Room 以外的 git 操作，已暫停房間：", "Git was changed outside AI Room, so the room is paused: ")
                    + (error.errorDescription ?? ""))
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
            log(.system, t("任務已中止。", "The task was cancelled."), taskID: task)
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
