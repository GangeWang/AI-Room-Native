import Foundation

/// Coordinates one command room on the main actor. Git and CLIs run separately.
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
    /// Something the owner should see now: a title and a line.
    public var onNotice: ((String, String) -> Void)?

    /// How long one commander turn may take before AI Room stops waiting for it.
    static let turnTimeout: TimeInterval = 3_600

    private let services: CommandRoomServices
    private var locks: FileLockTable?
    private var hub: CommandHub?
    private var commander: (any CommanderSession)?
    private var commanderBusy = false
    private var outbox: [String] = []
    private var runs: [UUID: (id: UUID, completion: Task<Void, Never>)] = [:]
    private let waits = CommandTaskWaits()
    /// Unclaimed changes already reported, by lock key, so one stray file is blamed once.
    private var strays: Set<String> = []
    private lazy var commits = CommandCommitQueue { [weak self] in
        if let self { self.onChange?(self.room) }
    }
    private var starting = false
    private var startCancelled = false

    public init(room: CommandRoom, services: CommandRoomServices) {
        self.room = room
        self.services = services
    }

    private var english: Bool { services.settings().language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private var replies: CommandRoomReplies { CommandRoomReplies(english: english, name: services.memberName) }
    private var repository: URL { URL(fileURLWithPath: room.folder, isDirectory: true) }

    public var workspace: RoomWorkspace? {
        guard !room.branch.isEmpty else { return nil }
        return RoomWorkspace(work: RoomWorkspace.workFolder(in: repository, branch: room.branch),
                             gitDirectory: services.dataFolder.appendingPathComponent("\(room.id.uuidString).git", isDirectory: true))
    }

    /// The tool socket's path while the room is running (for tests and diagnostics).
    public var socketPath: String? { hub?.path }
    public var isCommanderBusy: Bool { commanderBusy }
    /// A commander conversation (a CLI process) is open, even while the room is paused.
    public var hasCommander: Bool { commander != nil }
    public var isStarting: Bool { starting && !startCancelled }
    public var isSettling: Bool { starting || !runs.isEmpty || commits.isPending }
    /// Files `task` holds right now, for the owner's task board.
    public func heldFiles(of task: UUID) -> [String] { locks?.paths(heldBy: task) ?? [] }

    // MARK: Starting and stopping

    /// Creates the workspace the first time, then starts a commander
    /// conversation: the brief for a new room, a summary for one that ran before.
    public func start() async throws {
        guard !starting, room.status != .stopped, room.status != .finished else { return }
        guard commander == nil else { resumeWork(); return }
        starting = true
        startCancelled = false
        defer { starting = false; onChange?(room) }
        onChange?(room)
        if room.branch.isEmpty { try await prepareWorkspace() }
        try checkStartup()
        guard let workspace else { return }
        if locks == nil { locks = FileLockTable(root: workspace.work) }
        for approval in room.pendingApprovals where approval.snapshot != nil {
            if case .commit(let path, _, _) = approval.action, let task = approval.taskID {
                _ = reserveApprovalPath(path, task: task)
            }
        }
        // Changes already in the worktree (from before a stop or relaunch) are not blamed on the next task.
        if let changes = try? await services.worktree.changes(in: workspace) {
            strays.formUnion(changes.map { WorktreePath.lockKey($0.path) })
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
        let root = try await services.worktree.repositoryRoot(of: repository)
        try checkStartup()
        guard let root else {
            room.status = .paused
            throw CommandRoomError.notRepository(room.folder)
        }
        if WorktreePath.resolve(root.path, hops: 0) != WorktreePath.resolve(repository.path, hops: 0) {
            log(.system, t("指揮室要從 repo 的最上層開，已改用「\(root.path)」。", "A command room works from the top of the repository, so it uses \(root.path)."))
            room.folder = root.path
        }
        let branch = try await services.worktree.uniqueBranch(title: room.title, date: services.now(), in: root)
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
        let kind: AgentSession.Kind
        switch executor {
        case .claude: kind = .claude
        case .codex: kind = .codex
        default: throw CommandRoomError.commanderUnsupported(services.memberName(room.commander))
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
        session.onReply = { [weak self, weak session] text in
            Task { @MainActor in if let session { self?.commanderReplied(text, from: session) } }
        }
        session.onExit = { [weak self, weak session] reason in
            Task { @MainActor in if let session { self?.commanderExited(reason, from: session) } }
        }
        session.onNote = { [weak self, weak session] note in
            DispatchQueue.main.async {
                guard let self, let session, self.commander === session else { return }
                self.log(.system, note)
            }
        }
        commander = session
        commanderBusy = true
        let log = room.entries
        let resuming = !room.tasks.isEmpty || log.contains { $0.kind == .commander || $0.kind == .owner }
        outbox = []
        room.status = .running
        do {
            try await session.start()
        } catch {
            if commander === session {
                commander = nil
                commanderBusy = false
                hub.revoke(caller)
                room.status = .paused
            }
            throw error
        }
        guard commander === session else { session.stop(); return }
        let names = room.members.map(services.memberName)
        let brief = CommandPrompt.brief(goal: room.goal, branch: room.branch, members: names, budget: room.budget,
                                        commander: kind, english: english)
        outbox.insert(resuming ? CommandPrompt.resume(brief: brief, log: log.map(replies.summary),
                                                       tasks: room.tasks.map(replies.line), english: english) : brief, at: 0)
        commanderBusy = false
        pumpCommander()
        schedule()
    }

    private func ensureHub() throws -> CommandHub {
        if let hub { return hub }
        try FileManager.default.createDirectory(at: services.socketFolder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let hub = try CommandHub(folder: services.socketFolder) { [weak self] caller, call in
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
        if commander == nil { try await start() } else { resumeWork() }
    }

    private func resumeWork() {
        guard room.status == .paused || room.status == .preparing else { return }
        room.status = .running
        schedule()
        pumpCommander()
    }

    public func stopAll() {
        let hadWork = isStarting || commander != nil || !runs.isEmpty || room.tasks.contains { !$0.status.isFinished }
        startCancelled = true
        commits.stop()
        for index in room.tasks.indices where !room.tasks[index].status.isFinished {
            if let run = runs[room.tasks[index].id] { services.runner.cancel(id: run.id) }
            room.tasks[index].status = .cancelled
            room.tasks[index].finishedAt = services.now()
        }
        commander?.stop()
        commander = nil
        commanderBusy = false
        outbox = []
        hub?.stop()
        hub = nil
        locks?.clear()
        if room.status == .running || room.status == .preparing { room.status = .paused }
        wakeWaiters()
        if hadWork {
            log(.system, t("已全部中止。WIP 區裡還沒提交的改動都保留著。按「繼續」會開新的指揮官對話。",
                           "Everything was stopped. Uncommitted changes stay in the worktree. Continue starts a new commander conversation."))
        }
    }

    public func stopForDelivery() async {
        stopAll()
        await commits.drain()
        for run in runs.values { await run.completion.value }
    }

    /// Ends the room for good. Its branch and worktree stay.
    public func end() {
        stopAll()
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

    public func decide(_ approvalID: UUID, approve: Bool) async {
        guard room.status != .stopped, room.status != .finished,
              let index = room.approvals.firstIndex(where: { $0.id == approvalID }),
              room.approvals[index].decision == nil, commits.deciding.insert(approvalID).inserted else { return }
        defer { commits.deciding.remove(approvalID) }
        let approval = room.approvals[index]
        if case .commit(let path, _, _) = approval.action, approve, let task = approval.taskID {
            _ = await commits.submit({ await self.approveCommit(approval, task: task, path: path, generation: $0) },
                                     cancelled: stoppedCommit())
            return
        }
        room.decideApproval(approvalID, as: approve ? .approved : .rejected, at: services.now())
        switch approval.action {
        case .commit(let path, _, _):
            if let taskID = approval.taskID {
                locks?.release(path, for: taskID)
                schedule()
                strays.insert(WorktreePath.lockKey(path))
                log(.approval, t("擁有者拒絕提交 \(path)，改動留在 WIP 區。", "The owner rejected committing \(path); the change stays in the worktree."), taskID: taskID)
                deliver(t("[AI Room] 擁有者拒絕提交 \(path)（\(replies.reason(approval.reason))）。改動留在 WIP 區沒有提交。不要繞路做同一件事：換個方法，或回報擁有者。",
                          "[AI Room] The owner rejected the commit of \(path) (\(replies.reason(approval.reason))). The change stays uncommitted in the worktree. Do not do the same thing another way: change approach or report to the owner."))
            }
        case .spend:
            if approve {
                log(.approval, t("擁有者讓房間繼續。", "The owner let the room continue."))
                resumeWork()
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
        for index in room.approvals.indices where room.approvals[index].decision == nil {
            switch room.approvals[index].action {
            case .push, .openPullRequest:
                room.approvals[index].decision = .approved
                room.approvals[index].decidedAt = services.now()
            default: break
            }
        }
        room.delivery = outcome
        room.status = .finished
        log(.system, replies.delivery(outcome))
    }

    /// The room became a project: it ends and stays as a read-only record.
    public func upgraded(to project: UUID, title: String) {
        end()
        room.project = project
        log(.system, t("已升級成專案「\(title)」，專案資料夾就是這間指揮室的 WIP 區。這間指揮室保留為紀錄。",
                       "Upgraded to the project \(title), whose folder is this room's worktree. This room stays as a record."))
    }

    // MARK: The commander's conversation

    private func deliver(_ text: String) {
        outbox.append(text)
        pumpCommander()
    }

    /// Sends what is waiting as one message, when the commander is free. Each message is one call.
    private func pumpCommander() {
        guard room.status == .running, let session = commander, !commanderBusy, !outbox.isEmpty else { return }
        guard room.budget.allows(1) else { pauseForBudget(); return }
        room.budget.spend(1)
        let text = outbox.joined(separator: "\n\n")
        outbox = []
        commanderBusy = true
        Task { @MainActor [weak self] in
            _ = await session.sendAndWait(text, timeout: Self.turnTimeout)
            guard let self, self.commander === session else { return }
            self.commanderBusy = false
            self.pumpCommander()
        }
    }

    private func commanderReplied(_ text: String, from session: any CommanderSession) {
        guard commander === session else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        log(.commander, String(text.prefix(8_000)), author: room.commander)
    }

    private func commanderExited(_ reason: String, from session: any CommanderSession) {
        guard commander === session else { return }
        commander = nil
        commanderBusy = false
        hub?.revoke(.commander(room: room.id))
        if QuotaSignal.isQuotaFailure(reason) { services.quotaFailure(room.commander, reason) }
        if room.status == .running { room.status = .paused }
        log(.system, t("指揮官的對話結束了（\(reason)）。按「繼續」會開新的對話。",
                       "The commander's conversation ended (\(reason)). Continue starts a new one."))
        onNotice?(t("指揮官停下來了", "The commander stopped"), room.title)
    }

    private func pauseForBudget() {
        if room.status == .running { room.status = .paused }
        guard !room.pendingApprovals.contains(where: { $0.reason == .budgetExhausted }) else { return }
        let approval = CommandApproval(action: .spend(calls: 1), reason: .budgetExhausted, requestedAt: services.now())
        room.approvals.append(approval)
        log(.approval, t("預算用完了（已用 \(room.budget.used)／\(room.budget.limit) 次），房間暫停。要繼續請先調高預算再核准。",
                         "The budget is used up (\(room.budget.used) of \(room.budget.limit) calls); the room is paused. Raise the budget, then approve to continue."))
        onNotice?(t("指揮室預算用完了", "The command room's budget is used up"), room.title)
    }

    // MARK: Tool calls

    public func handle(_ caller: CommandCaller, _ call: CommandToolCall) async -> CommandToolReply {
        guard caller.room == room.id else { return error(t("這不是你的指揮室。", "This is not your room.")) }
        switch (caller, call) {
        case (.commander, .listMembers): return listMembers()
        case (.commander, .dispatch(let member, let instruction, let files)): return dispatch(member, instruction, files)
        case (.commander, .wait(let ids, let seconds)): return await wait(ids, seconds: seconds)
        case (.commander, .taskStatus(let id)): return taskStatus(id)
        case (.commander, .cancel(let id)): return cancel(id)
        case (.commander, .askOwner(let question)): return askOwner(question)
        case (.commander, .report(let summary, let done)): return report(summary, done: done)
        case (.worker(_, let task), .claimFiles(let paths)): return claim(paths, for: task)
        case (.worker(_, let task), .commit(let path, let message)):
            guard runningIndex(task) != nil else { return error(t("這個任務已經結束，不能再提交。", "This task has ended; it cannot commit any more.")) }
            return await commits.submit({ await self.commitFile(task, path: path, summary: message, generation: $0) },
                                        cancelled: stoppedCommit())
        default: return error(t("這個工具不是給你用的。", "This tool is not yours to call."))
        }
    }

    private func error(_ text: String) -> CommandToolReply { CommandToolReply(text, isError: true) }

    private func listMembers() -> CommandToolReply {
        let states = room.members.map { member in
            let executor = services.executor(member)
            return CommandRoomReplies.MemberState(
                member: member, executor: executor, usesTools: CommandWorkerRun.loadsTools(executor),
                running: room.tasks.filter { $0.member == member && $0.status == .running }.count,
                queued: room.tasks.filter { $0.member == member && $0.status == .queued }.count,
                unavailable: services.unavailable(member))
        }
        return CommandToolReply(replies.members(states))
    }

    private func member(named raw: String) -> MemberID? {
        let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
        return room.members.first { $0.rawValue.lowercased() == key }
            ?? room.members.first { services.memberName($0).lowercased() == key }
    }

    private func dispatch(_ raw: String, _ instruction: String, _ rawFiles: [String]) -> CommandToolReply {
        guard room.status == .running else { return error(t("房間暫停中，現在不能派工。", "The room is paused; nothing can be dispatched now.")) }
        guard let member = member(named: raw) else {
            return error(t("沒有這位成員：\(raw)。可以派工的有：", "No such member: \(raw). You can dispatch to: ")
                         + replies.list(room.members.map(services.memberName)))
        }
        if let why = services.unavailable(member) {
            return error(t("\(services.memberName(member)) 現在不能接工作：\(why)", "\(services.memberName(member)) cannot take work now: \(why)"))
        }
        var files: [String] = []
        for path in rawFiles {
            guard let normalized = WorktreePath.normalize(path) else {
                return error(t("「\(path)」不在 WIP 區裡，不能派這個任務。", "\(path) is outside the worktree; this task cannot be dispatched."))
            }
            if !files.contains(normalized) { files.append(normalized) }
        }
        let usesTools = CommandWorkerRun.loadsTools(services.executor(member))
        if !usesTools && files.isEmpty {
            return error(t("\(services.memberName(member)) 不能自己申請檔案，派工時要在 files 列出它會改的檔案。",
                           "\(services.memberName(member)) cannot claim files itself: list the files it will change in `files`."))
        }
        guard room.budget.allows(1) else {
            pauseForBudget()
            return error(t("預算用完了，房間已暫停，等擁有者決定。", "The budget is used up; the room is paused until the owner decides."))
        }
        let task = CommandTask(member: member, instruction: instruction, declaredFiles: files, createdAt: services.now())
        room.tasks.append(task)
        log(.dispatch, instruction, author: member, taskID: task.id)
        schedule()
        let state = room.tasks.first { $0.id == task.id }?.status ?? .queued
        return CommandToolReply(t("已派給 \(services.memberName(member))，任務 ID：\(task.id.uuidString.lowercased())（\(replies.status(state))）。用 wait 等它結束。",
                                  "Dispatched to \(services.memberName(member)); task ID \(task.id.uuidString.lowercased()) (\(replies.status(state))). Use wait to wait for it."))
    }

    private func taskIndex(_ raw: String) -> Int? { CommandTaskWaits.index(of: raw, in: room.tasks) }

    private func runningIndex(_ id: UUID) -> Int? {
        room.tasks.firstIndex { $0.id == id && $0.status == .running }
    }

    private func wait(_ raw: [String], seconds: Int) async -> CommandToolReply {
        switch await waits.wait(for: raw, seconds: seconds, tasks: { [unowned self] in room.tasks }, linkOpen: { [unowned self] in hub != nil }) {
        case .unknown(let id): return error(t("沒有這個任務：\(id)", "No such task: \(id)"))
        case .ready(let tasks): return CommandToolReply(tasks.map { replies.detail($0) }.joined(separator: "\n\n"))
        case .idle: return CommandToolReply(t("沒有執行中或排隊中的任務。", "No task is running or queued."))
        case .stillGoing(let open):
            return CommandToolReply(t("還沒結束：", "Still going: ") + "\n" + open.map(replies.line).joined(separator: "\n"))
        }
    }

    private func wakeWaiters() { waits.wakeAll() }

    private func taskStatus(_ raw: String) -> CommandToolReply {
        guard let index = taskIndex(raw) else { return error(t("沒有這個任務：\(raw)", "No such task: \(raw)")) }
        let task = room.tasks[index]
        waits.noteSeen(task)
        let held = locks?.paths(heldBy: task.id) ?? []
        var text = replies.detail(task)
        if !held.isEmpty { text += "\n" + t("持有的檔案：", "Holds: ") + replies.list(held) }
        return CommandToolReply(text)
    }

    private func cancel(_ raw: String) -> CommandToolReply {
        guard let index = taskIndex(raw) else { return error(t("沒有這個任務：\(raw)", "No such task: \(raw)")) }
        let task = room.tasks[index]
        switch task.status {
        case .queued, .waitingQuota:
            room.tasks[index].status = .cancelled
            room.tasks[index].finishedAt = services.now()
            locks?.releaseAll(for: task.id)
            log(.system, t("任務已中止。", "The task was cancelled."), taskID: task.id)
            wakeWaiters()
            schedule()
            return CommandToolReply(t("已中止，它還沒開始。", "Cancelled before it started."))
        case .running:
            room.tasks[index].status = .cancelled
            if let run = runs[task.id] { services.runner.cancel(id: run.id) }
            return CommandToolReply(t("正在中止。它沒提交的改動會留在 WIP 區；結束時會以訊息通知你。",
                                      "Stopping it. Its uncommitted changes stay in the worktree; you get a message when it has ended."))
        case .done, .failed, .cancelled, .interrupted:
            return CommandToolReply(t("這個任務已經結束了。", "This task has already ended."))
        }
    }

    private func askOwner(_ question: String) -> CommandToolReply {
        log(.commander, t("想問你：", "Question for you: ") + question, author: room.commander)
        onNotice?(t("指揮官有問題要問你", "The commander has a question"), String(question.prefix(200)))
        return CommandToolReply(t("已轉給擁有者。請結束這一輪，答覆會以訊息送回。", "Sent to the owner. End your turn; the answer comes as a message."))
    }

    private func report(_ summary: String, done: Bool) -> CommandToolReply {
        log(.commander, summary, author: room.commander)
        if done {
            log(.system, t("指揮官回報目標完成，等你看過分支再決定。", "The commander reports the goal reached; the branch waits for your review."))
            if room.delivery == nil, !room.pendingApprovals.contains(where: { $0.action == .openPullRequest(branch: room.branch) }) {
                room.approvals.append(CommandApproval(action: .openPullRequest(branch: room.branch), reason: .remote, requestedAt: services.now()))
            }
            onNotice?(t("指揮室回報完成", "The command room reports done"), room.title)
        }
        return CommandToolReply(t("已轉達擁有者。", "Passed on to the owner."))
    }

    private func claim(_ paths: [String], for taskID: UUID) -> CommandToolReply {
        guard runningIndex(taskID) != nil, var locks else {
            return error(t("這個任務已經結束，不能再申請檔案。", "This task has ended; it cannot claim files."))
        }
        for path in paths {
            if case .deny = services.policy.verdict(for: .touch(path: path), budget: room.budget) {
                return error(t("「\(path)」不在 WIP 區裡，不能申請。", "\(path) is outside the worktree and cannot be claimed."))
            }
        }
        let result = locks.claim(paths, for: taskID)
        self.locks = locks
        switch result {
        case .granted(let held):
            return CommandToolReply(t("已申請：", "Claimed: ") + replies.list(held))
        case .busy(let holders):
            let lines = holders.sorted { $0.key < $1.key }.map { path, holder in
                let member = room.tasks.first { $0.id == holder }.map { services.memberName($0.member) } ?? "?"
                return "\(path) ← \(member) (\(CommandRoomReplies.shortID(holder)))"
            }
            return error(t("這些檔案有別的任務持有，一個都沒申請到：", "Other tasks hold these files, so nothing was claimed: ")
                         + "\n" + lines.joined(separator: "\n"))
        case .invalid(let bad):
            return error(t("這些路徑不能申請：", "These paths cannot be claimed: ") + replies.list(bad))
        }
    }

    // MARK: Commits

    private func stoppedCommit() -> CommandToolReply {
        error(t("這次提交已中止。", "This commit was stopped."))
    }

    private func reserveApprovalPath(_ path: String, task: UUID) -> Bool {
        if locks == nil, let workspace { locks = FileLockTable(root: workspace.work) }
        if case .granted? = locks?.claim([path], for: task) { return true }
        return false
    }

    private func expire(_ approval: CommandApproval, path: String) -> CommandToolReply {
        room.decideApproval(approval.id, as: .expired, at: services.now())
        if let task = approval.taskID, runningIndex(task) == nil { locks?.release(path, for: task); schedule() }
        let text = t("「\(path)」的核准已失效。請重新送出目前的改動。", "Approval for \(path) expired. Submit the current change again.")
        log(.approval, text, taskID: approval.taskID)
        deliver(text)
        return error(text)
    }

    private func approveCommit(_ approval: CommandApproval, task: UUID, path: String, generation: Int) async -> CommandToolReply {
        guard let workspace, let head = room.head else { return stoppedCommit() }
        guard let snapshot = approval.snapshot, reserveApprovalPath(path, task: task) else { return expire(approval, path: path) }
        do {
            let prepared = try await services.worktree.prepareCommit(path: path, in: workspace, expectedHead: head)
            guard generation == commits.generation else { return stoppedCommit() }
            guard prepared.path == path, prepared.snapshot == snapshot, locks?.holders(of: path) == [task] else {
                return expire(approval, path: path)
            }
            let reply = await performCommit(task, prepared: prepared, summary: approval.message ?? "Update \(path)", in: workspace)
            if !reply.isError { room.decideApproval(approval.id, as: .approved, at: services.now()); schedule() }
            log(.approval, reply.text, taskID: task)
            deliver(t("[AI Room] 擁有者核准了 \(path) 的提交：", "[AI Room] The owner approved the commit of \(path): ") + reply.text)
            return reply
        } catch CommandWorktreeError.nothingToCommit(_), CommandWorktreeError.outsideWorktree(_) {
            return generation == commits.generation ? expire(approval, path: path) : stoppedCommit()
        } catch {
            return failed(error)
        }
    }

    private func commitFile(_ taskID: UUID, path: String, summary: String, generation: Int) async -> CommandToolReply {
        guard let workspace, let head = room.head, runningIndex(taskID) != nil else { return stoppedCommit() }
        let holders = locks?.holders(of: path) ?? []
        guard holders == [taskID] else {
            return error(holders.isEmpty ? t("先用 claim_files 申請「\(path)」再提交。", "Claim \(path) with claim_files before you commit it.")
                                         : t("「\(path)」由別的任務持有。", "Another task holds \(path)."))
        }
        let prepared: PreparedCommandCommit
        do { prepared = try await services.worktree.prepareCommit(path: path, in: workspace, expectedHead: head) }
        catch { return failed(error) }
        guard generation == commits.generation, runningIndex(taskID) != nil else { return stoppedCommit() }
        let selected = prepared.path
        guard locks?.holders(of: selected) == [taskID] else { return stoppedCommit() }
        switch services.policy.verdict(for: prepared.action, budget: room.budget) {
        case .deny(let reason):
            return error(t("不能提交「\(selected)」：\(replies.reason(reason))。", "You cannot commit \(selected): \(replies.reason(reason))."))
        case .ask(let reason):
            let approval = CommandApproval(action: prepared.action, reason: reason, taskID: taskID, requestedAt: services.now(),
                                           message: String(summary.prefix(CommandTools.maxText)), snapshot: prepared.snapshot)
            room.approvals.append(approval)
            log(.approval, t("要提交「\(selected)」需要你核准：\(replies.reason(reason))。", "Committing \(selected) needs your approval: \(replies.reason(reason))."),
                author: room.tasks.first { $0.id == taskID }?.member, taskID: taskID)
            onNotice?(t("指揮室有一張核准卡", "A command room needs your approval"), selected)
            return CommandToolReply(t("這個提交要等擁有者核准。在那之前不要再改這個檔案。",
                                      "This commit needs the owner's approval. Leave this file alone until then."))
        case .allow:
            return await performCommit(taskID, prepared: prepared, summary: summary, in: workspace)
        }
    }

    private func performCommit(_ taskID: UUID, prepared: PreparedCommandCommit, summary: String, in workspace: RoomWorkspace) async -> CommandToolReply {
        guard let task = room.tasks.first(where: { $0.id == taskID }) else { return stoppedCommit() }
        let path = prepared.path
        let message = CommandCommitMessage.make(summary: summary, path: path, room: room.id, task: taskID,
                                                member: services.memberName(task.member))
        do {
            let made = try await services.worktree.commit(prepared, message: message, in: workspace)
            room.head = made
            if let index = room.tasks.firstIndex(where: { $0.id == taskID }) { room.tasks[index].commits.append(made) }
            locks?.release(path, for: taskID)
            return CommandToolReply(t("已提交「\(path)」（\(made.prefix(8))），已釋放檔案鎖。", "Committed \(path) (\(made.prefix(8))) and released its lock."))
        } catch { return failed(error) }
    }

    /// A git step failed. Signs of tampering stop the room.
    private func failed(_ error: Error) -> CommandToolReply {
        if let error = error as? CommandWorktreeError {
            switch error {
            case .headMoved, .worktreeLinkChanged:
                if room.status == .running { room.status = .paused }
                log(.system, t("偵測到 AI Room 以外的 git 操作，已暫停房間：", "Git was changed outside AI Room, so the room is paused: ")
                    + (error.errorDescription ?? ""))
                onNotice?(t("指揮室暫停了", "The command room paused"), error.errorDescription ?? "")
            default: break
            }
        }
        return self.error(error.localizedDescription)
    }

    // MARK: Tasks

    private func schedule() {
        guard room.status == .running, let workspace, locks != nil else { return }
        for index in room.tasks.indices where room.tasks[index].status == .queued {
            let task = room.tasks[index]
            if room.tasks.contains(where: { $0.member == task.member && runs[$0.id] != nil }) { continue }
            if let why = services.unavailable(task.member) {
                settle(task.id, status: .waitingQuota, result: why)
                continue
            }
            let usesTools = CommandWorkerRun.loadsTools(services.executor(task.member))
            if !usesTools {
                switch locks?.claim(task.declaredFiles, for: task.id) {
                case .granted?: break
                case .busy?, nil: continue // waits until those files are free
                case .invalid(let bad)?:
                    settle(task.id, status: .failed, result: t("這些路徑不能申請：", "These paths cannot be claimed: ") + replies.list(bad))
                    continue
                }
            }
            guard room.budget.allows(1) else {
                locks?.releaseAll(for: task.id)
                pauseForBudget()
                return
            }
            room.budget.spend(1)
            startRun(index, in: workspace, usesTools: usesTools)
        }
    }

    private func startRun(_ index: Int, in workspace: RoomWorkspace, usesTools: Bool) {
        room.tasks[index].status = .running
        let task = room.tasks[index]
        var tools: MCPServerLaunch?
        if usesTools {
            guard let executable = services.toolExecutable(), let hub = try? ensureHub() else {
                settle(task.id, status: .failed, result: CommandRoomError.toolsMissing.localizedDescription)
                return
            }
            let secret = hub.register(.worker(room: room.id, task: task.id), english: english)
            tools = CommandAgentPlan.launch(executable: executable, server: .worktree, socket: hub.path, secret: secret, english: english)
        }
        let worker = CommandWorkerRun(tools: tools, shielded: CommandWorkerRun.shieldedPaths(repository: repository, work: workspace.work))
        let prompt = CommandWorkerPrompt.task(task, goal: room.goal, branch: room.branch, member: services.memberName(task.member),
                                              persona: services.persona(task.member), usesTools: usesTools, english: english)
        var settings = services.settings()
        settings.workspacePath = workspace.work.path
        let runID = UUID()
        let runner = services.runner
        runner.reserve(runID)
        let completion = Task { @MainActor [weak self] in
            let outcome: Result<String, Error>
            do {
                outcome = .success(try await runner.runDetailed(
                    id: runID, agent: task.member, prompt: prompt, settings: settings, fallbackWorkspace: workspace.work,
                    access: .inPlace, options: CLIRunOptions(worker: worker), onUpdate: { _ in }).text)
            } catch {
                outcome = .failure(error)
            }
            await self?.runEnded(task.id, outcome: outcome)
        }
        runs[task.id] = (runID, completion)
    }

    private func runEnded(_ taskID: UUID, outcome: Result<String, Error>) async {
        hub?.revoke(.worker(room: room.id, task: taskID))
        guard let index = room.tasks.firstIndex(where: { $0.id == taskID }) else { runs[taskID] = nil; return }
        let member = room.tasks[index].member
        if case .success(let text) = outcome, room.tasks[index].status == .running,
           !CommandWorkerRun.loadsTools(services.executor(member)) {
            let summary = CommandWorkerPrompt.summaryLine(text)
            for path in locks?.paths(heldBy: taskID) ?? [] {
                _ = await commits.submit({ await self.commitFile(taskID, path: path, summary: summary, generation: $0) },
                                         cancelled: stoppedCommit())
            }
        }
        var uncommitted: [String] = []
        var unclaimed: [String] = []
        if let workspace, let changes = try? await services.worktree.changes(in: workspace) {
            let waiting = Set(room.pendingApprovals.filter { $0.taskID == taskID }.compactMap { approval -> String? in
                if case .commit(let path, _, _) = approval.action { return WorktreePath.lockKey(path) }
                return nil
            })
            for change in changes {
                let holders = locks?.holders(of: change.path) ?? []
                if holders.contains(taskID) {
                    if !waiting.contains(WorktreePath.lockKey(change.path)) { uncommitted.append(change.path) }
                } else if holders.isEmpty, !strays.contains(WorktreePath.lockKey(change.path)) {
                    // A stopped task's leftovers are not blamed on it, nor later on anyone else.
                    strays.insert(WorktreePath.lockKey(change.path))
                    if room.tasks[index].status != .cancelled { unclaimed.append(change.path) }
                }
            }
            // What it leaves uncommitted is known from now on; no later task is blamed for it.
            strays.formUnion(uncommitted.map(WorktreePath.lockKey))
            for path in locks?.paths(heldBy: taskID) ?? [] where !waiting.contains(WorktreePath.lockKey(path)) {
                locks?.release(path, for: taskID)
            }
        } else {
            locks?.releaseAll(for: taskID)
        }
        guard let index = room.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        let stopped = room.tasks[index].status == .cancelled
        switch outcome {
        case .success(let text):
            if !stopped { room.tasks[index].status = .done }
            room.tasks[index].result = String(text.prefix(6_000))
        case .failure(let failure):
            let message = failure.localizedDescription
            if !stopped {
                if QuotaSignal.isQuotaFailure(message) {
                    room.tasks[index].status = .waitingQuota
                    services.quotaFailure(member, message)
                } else {
                    room.tasks[index].status = .failed
                }
            }
            room.tasks[index].result = String(message.prefix(2_000))
        }
        room.tasks[index].unclaimedChanges = unclaimed
        room.tasks[index].finishedAt = services.now()
        let task = room.tasks[index]
        runs.removeValue(forKey: taskID)
        log(.taskResult, replies.detail(task, uncommitted: uncommitted), author: member, taskID: taskID)
        if !unclaimed.isEmpty {
            onNotice?(t("有成員改了沒申請的檔案", "A member changed files it did not claim"), replies.list(unclaimed))
        }
        deliver(replies.taskEvent(task, uncommitted: uncommitted))
        wakeWaiters()
        schedule()
    }

    /// Ends a task that never ran.
    private func settle(_ taskID: UUID, status: CommandTaskStatus, result: String) {
        guard let index = room.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        room.tasks[index].status = status
        room.tasks[index].result = result
        room.tasks[index].finishedAt = services.now()
        locks?.releaseAll(for: taskID)
        log(.taskResult, replies.detail(room.tasks[index]), author: room.tasks[index].member, taskID: taskID)
        deliver(replies.taskEvent(room.tasks[index], uncommitted: []))
        wakeWaiters()
    }

    private func log(_ kind: CommandEntryKind, _ body: String, author: MemberID? = nil, taskID: UUID? = nil) {
        room.entries.append(CommandEntry(kind: kind, author: author, body: body, taskID: taskID, at: services.now()))
    }
}
