import Foundation

/// Starts eligible tasks and settles their worker runs. The engine owns the room record.
@MainActor
final class CommandTaskRuns {
    enum Event {
        case roomChanged(CommandRoom)
        case pauseForBudget
        case dispatched(CommandTask)
        case cancelled(UUID)
        case settled(CommandTask, uncommitted: [String], unclaimed: [String])
    }

    @MainActor
    struct Context {
        let readRoom: () -> CommandRoom
        let ensureHub: () throws -> any CommandRoomToolLink
        let revoke: (CommandCaller) -> Void
        let emit: (Event) -> Void

        var room: CommandRoom {
            get { readRoom() }
            nonmutating set { emit(.roomChanged(newValue)) }
        }
    }

    private let services: CommandRoomServices
    private let commits: CommandRoomCommits
    private let completed: (UUID, Result<String, Error>) async -> Void
    private var runs: [UUID: (id: UUID, completion: Task<Void, Never>)] = [:]
    /// Unclaimed changes are reported once per room.
    private var strays: Set<String> = []

    init(services: CommandRoomServices, commits: CommandRoomCommits,
         completed: @escaping (UUID, Result<String, Error>) async -> Void) {
        self.services = services
        self.commits = commits
        self.completed = completed
    }

    var isActive: Bool { !runs.isEmpty }

    private var english: Bool { services.settings().language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private var replies: CommandRoomReplies { CommandRoomReplies(english: english, name: services.memberName) }

    private func workspace(in context: Context) -> RoomWorkspace? {
        RoomWorkspace(room: context.room, dataFolder: services.dataFolder)
    }

    func rememberChanges(_ paths: [String]) {
        strays.formUnion(paths.map(WorktreePath.lockKey))
    }

    func enqueue(_ task: CommandTask, in context: Context) {
        context.room.tasks.append(task)
        context.emit(.dispatched(task))
        schedule(in: context)
    }

    func cancel(_ taskID: UUID, running: Bool, in context: Context) {
        guard let index = context.room.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        context.room.tasks[index].status = .cancelled
        if running {
            cancelRun(taskID)
            return
        }
        context.room.tasks[index].finishedAt = services.now()
        commits.releaseFiles(for: taskID)
        context.emit(.cancelled(taskID))
        schedule(in: context)
    }

    func cancelAll(in context: Context) {
        for index in context.room.tasks.indices where !context.room.tasks[index].status.isFinished {
            cancelRun(context.room.tasks[index].id)
            context.room.tasks[index].status = .cancelled
            context.room.tasks[index].finishedAt = services.now()
        }
    }

    private func cancelRun(_ taskID: UUID) {
        if let run = runs[taskID] { services.runner.cancel(id: run.id) }
    }

    func drain() async {
        for run in runs.values { await run.completion.value }
    }

    // MARK: Tasks

    /// Starts queued tasks whose member and declared paths are free while there is budget left.
    func schedule(in context: Context) {
        guard context.room.status == .running, let workspace = workspace(in: context), commits.hasLockTable else { return }
        for index in context.room.tasks.indices where context.room.tasks[index].status == .queued {
            let task = context.room.tasks[index]
            if context.room.tasks.contains(where: { $0.member == task.member && runs[$0.id] != nil }) { continue }
            if let why = services.unavailable(task.member) {
                settle(task.id, status: .waitingQuota, result: why, context: context)
                continue
            }
            let usesTools = CommandWorkerRun.loadsTools(services.executor(task.member))
            if !usesTools {
                switch commits.claimFiles(task.declaredFiles, for: task.id) {
                case .granted?: break
                case .busy?, nil: continue // waits until those files are free
                case .invalid(let bad)?:
                    settle(task.id, status: .failed, result: t("這些路徑不能申請：", "These paths cannot be claimed: ") + replies.list(bad), context: context)
                    continue
                }
            }
            guard context.room.budget.allows(1) else {
                commits.releaseFiles(for: task.id)
                context.emit(.pauseForBudget)
                return
            }
            context.room.budget.spend(1)
            startRun(index, in: workspace, usesTools: usesTools, context: context)
        }
    }

    private func startRun(_ index: Int, in workspace: RoomWorkspace, usesTools: Bool, context: Context) {
        context.room.tasks[index].status = .running
        let task = context.room.tasks[index]
        var tools: MCPServerLaunch?
        if usesTools {
            guard let executable = services.toolExecutable(), let hub = try? context.ensureHub() else {
                context.room.budget.refundCall()
                settle(task.id, status: .failed, result: CommandRoomError.toolsMissing.localizedDescription, context: context)
                return
            }
            let secret = hub.register(.worker(room: context.room.id, task: task.id), english: english)
            tools = CommandAgentPlan.launch(executable: executable, server: .worktree, socket: hub.path, secret: secret, english: english)
        }
        let worker = CommandWorkerRun(tools: tools, shielded: CommandWorkerRun.shieldedPaths(repository: URL(fileURLWithPath: context.room.folder, isDirectory: true), work: workspace.work))
        let prompt = CommandWorkerPrompt.task(task, goal: context.room.goal, branch: context.room.branch, member: services.memberName(task.member),
                                              persona: services.persona(task.member), usesTools: usesTools, english: english)
        var settings = services.settings()
        settings.workspacePath = workspace.work.path
        let runID = UUID()
        let runner = services.runner
        runner.reserve(runID)
        let completion = Task { @MainActor [completed] in
            let outcome: Result<String, Error>
            do {
                outcome = .success(try await runner.runDetailed(
                    id: runID, agent: task.member, prompt: prompt, settings: settings, fallbackWorkspace: workspace.work,
                    access: .inPlace, options: CLIRunOptions(worker: worker), onUpdate: { _ in }).text)
            } catch {
                outcome = .failure(error)
            }
            await completed(task.id, outcome)
        }
        runs[task.id] = (runID, completion)
    }

    /// Settles the worker after its final commits and status checks, then wakes waiters and schedules the next task.
    func runEnded(_ taskID: UUID, outcome: Result<String, Error>, in context: Context) async {
        context.revoke(.worker(room: context.room.id, task: taskID))
        guard let index = context.room.tasks.firstIndex(where: { $0.id == taskID }) else { runs[taskID] = nil; return }
        let member = context.room.tasks[index].member
        if case .success(let text) = outcome, context.room.tasks[index].status == .running,
           !CommandWorkerRun.loadsTools(services.executor(member)) {
            let summary = CommandWorkerPrompt.summaryLine(text)
            for path in commits.heldFiles(of: taskID) {
                _ = await commits.submitFile(taskID, path: path, summary: summary, readRoom: context.readRoom)
            }
        }
        var uncommitted: [String] = []
        var unclaimed: [String] = []
        if let workspace = workspace(in: context), let changes = try? await services.worktree.changes(in: workspace) {
            let waiting = Set(context.room.pendingApprovals.filter { $0.taskID == taskID }.compactMap { approval -> String? in
                if case .commit(let path, _, _) = approval.action { return WorktreePath.lockKey(path) }
                return nil
            })
            for change in changes {
                let holders = commits.holders(of: change.path)
                if holders.contains(taskID) {
                    if !waiting.contains(WorktreePath.lockKey(change.path)) { uncommitted.append(change.path) }
                } else if holders.isEmpty, !strays.contains(WorktreePath.lockKey(change.path)) {
                    // A stopped task's leftovers are not blamed on it, nor later on anyone else.
                    strays.insert(WorktreePath.lockKey(change.path))
                    if context.room.tasks[index].status != .cancelled { unclaimed.append(change.path) }
                }
            }
            // What it leaves uncommitted is known from now on; no later task is blamed for it.
            strays.formUnion(uncommitted.map(WorktreePath.lockKey))
            commits.releaseAfterRun(taskID, keeping: waiting)
        } else {
            commits.releaseFiles(for: taskID)
        }
        guard let index = context.room.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        let stopped = context.room.tasks[index].status == .cancelled
        switch outcome {
        case .success(let text):
            if !stopped { context.room.tasks[index].status = .done }
            context.room.tasks[index].result = String(text.prefix(6_000))
        case .failure(let failure):
            let message = failure.localizedDescription
            if !stopped {
                if QuotaSignal.isQuotaFailure(message) {
                    context.room.tasks[index].status = .waitingQuota
                    services.quotaFailure(member, message)
                } else {
                    context.room.tasks[index].status = .failed
                }
            }
            context.room.tasks[index].result = String(message.prefix(2_000))
        }
        context.room.tasks[index].unclaimedChanges = unclaimed
        context.room.tasks[index].finishedAt = services.now()
        let task = context.room.tasks[index]
        runs.removeValue(forKey: taskID)
        context.emit(.settled(task, uncommitted: uncommitted, unclaimed: unclaimed))
        schedule(in: context)
    }

    /// Ends a task that never ran.
    private func settle(_ taskID: UUID, status: CommandTaskStatus, result: String, context: Context) {
        guard let index = context.room.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        context.room.tasks[index].status = status
        context.room.tasks[index].result = result
        context.room.tasks[index].finishedAt = services.now()
        commits.releaseFiles(for: taskID)
        context.emit(.settled(context.room.tasks[index], uncommitted: [], unclaimed: []))
    }
}
