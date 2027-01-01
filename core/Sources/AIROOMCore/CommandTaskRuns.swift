import Foundation

/// Starts eligible tasks and settles their worker runs. The engine owns the room record.
@MainActor
final class CommandTaskRuns {
    enum Event {
        case edit(CommandRoom.TaskRunEdit)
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

        /// Edits the position selected from the current room, even if saved task IDs repeat.
        func updateTask(at index: Int, _ update: CommandRoom.TaskRunUpdate) {
            emit(.edit(.update(at: index, update)))
        }
    }

    private let services: CommandRoomServices
    private let commits: CommandRoomCommits
    private let claimRetries: CommandClaimRetries
    private let completed: (UUID, Executor, Result<String, Error>) async -> Void
    private var runs: [UUID: (id: UUID, completion: Task<Void, Never>)] = [:]
    /// Unclaimed changes are reported once per room.
    private var strays: Set<String> = []

    init(services: CommandRoomServices, commits: CommandRoomCommits, claimRetries: CommandClaimRetries,
         completed: @escaping (UUID, Executor, Result<String, Error>) async -> Void) {
        self.services = services
        self.commits = commits
        self.claimRetries = claimRetries
        self.completed = completed
    }

    var isActive: Bool { !runs.isEmpty }

    private var english: Bool { services.settings().language == .english }
    private var replies: CommandRoomReplies { CommandRoomReplies(english: english, name: services.memberName) }

    private func workspace(in context: Context) -> RoomWorkspace? {
        RoomWorkspace(room: context.readRoom(), dataFolder: services.dataFolder)
    }

    func rememberChanges(_ paths: [String]) {
        strays.formUnion(paths.map(WorktreePath.lockKey))
    }

    func enqueue(_ task: CommandTask, in context: Context) {
        context.emit(.edit(.append(task)))
        context.emit(.dispatched(task))
        schedule(in: context)
    }

    func cancel(_ taskID: UUID, running: Bool, in context: Context) {
        guard let index = context.readRoom().tasks.firstIndex(where: { $0.id == taskID }) else { return }
        context.updateTask(at: index, .status(.cancelled))
        if running {
            cancelRun(taskID)
            return
        }
        context.updateTask(at: index, .finishedAt(services.now()))
        claimRetries.end(for: taskID)
        commits.releaseFiles(for: taskID)
        context.emit(.cancelled(taskID))
        schedule(in: context)
    }

    func cancelAll(in context: Context) {
        for index in context.readRoom().tasks.indices where !context.readRoom().tasks[index].status.isFinished {
            cancelRun(context.readRoom().tasks[index].id)
            claimRetries.end(for: context.readRoom().tasks[index].id)
            context.updateTask(at: index, .status(.cancelled))
            context.updateTask(at: index, .finishedAt(services.now()))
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
        guard context.readRoom().status == .running, let workspace = workspace(in: context), commits.hasLockTable else { return }
        for index in context.readRoom().tasks.indices where context.readRoom().tasks[index].status == .queued {
            let task = context.readRoom().tasks[index]
            if context.readRoom().tasks.contains(where: { $0.member == task.member && runs[$0.id] != nil }) { continue }
            if let why = services.unavailable(task.member) {
                settle(task.id, status: .waitingQuota, result: why, context: context)
                continue
            }
            let executor = services.executor(task.member)
            if !CommandWorkerRun.loadsTools(executor) {
                switch commits.claimFiles(task.declaredFiles, for: task.id) {
                case .granted?: claimRetries.end(for: task.id)
                case .busy?, nil: // waits until those files are free
                    claimRetries.end(for: task.id)
                    continue
                case .undetermined(let unclear)?:
                    if claimRetries.wait(for: task.id) { continue }
                    settle(task.id, status: .failed, result: CommandLogText.pathsUnclear.text(replies.list(unclear), english: english), context: context)
                    continue
                case .invalid(let bad)?:
                    settle(task.id, status: .failed, result: CommandLogText.pathsRefused.text(replies.list(bad), english: english), context: context)
                    continue
                }
            }
            guard context.readRoom().budget.allows(1) else {
                commits.releaseFiles(for: task.id)
                context.emit(.pauseForBudget)
                return
            }
            context.emit(.edit(.spendCall))
            startRun(index, in: workspace, executor: executor, context: context)
        }
    }

    private func startRun(_ index: Int, in workspace: RoomWorkspace, executor: Executor, context: Context) {
        context.updateTask(at: index, .status(.running))
        let task = context.readRoom().tasks[index]
        let usesTools = CommandWorkerRun.loadsTools(executor)
        var tools: MCPServerLaunch?
        if usesTools {
            guard let executable = services.toolExecutable(), let hub = try? context.ensureHub() else {
                context.emit(.edit(.refundCall))
                settle(task.id, status: .failed, result: CommandRoomError.toolsMissing.localizedDescription, context: context)
                return
            }
            let secret = hub.register(.worker(room: context.readRoom().id, task: task.id), english: english)
            tools = CommandAgentPlan.launch(executable: executable, server: .worktree, socket: hub.path, secret: secret, english: english)
        }
        let worker = CommandWorkerRun(tools: tools, shielded: CommandWorkerRun.shieldedPaths(repository: URL(fileURLWithPath: context.readRoom().folder, isDirectory: true), work: workspace.work))
        let prompt = CommandWorkerPrompt.task(task, goal: context.readRoom().goal, branch: context.readRoom().branch, member: services.memberName(task.member),
                                              persona: services.persona(task.member), usesTools: usesTools, english: english)
        var settings = services.settings()
        settings.workspacePath = workspace.work.path
        let runID = UUID()
        let runner = services.runner
        let choice = runner.modelChoice(for: task.member)
        var options = CLIRunOptions(worker: worker)
        options.workerSelection = (executor, choice.model, choice.effort)
        runner.reserve(runID)
        let completion = Task { @MainActor [completed, options] in
            let outcome: Result<String, Error>
            do {
                outcome = .success(try await runner.runDetailed(
                    id: runID, agent: task.member, prompt: prompt, settings: settings, fallbackWorkspace: workspace.work,
                    access: .inPlace, options: options, onUpdate: { _ in }).text)
            } catch {
                outcome = .failure(error)
            }
            await completed(task.id, executor, outcome)
        }
        runs[task.id] = (runID, completion)
    }

    /// Settles the worker after its final commits and status checks, then wakes waiters and schedules the next task.
    func runEnded(_ taskID: UUID, executor: Executor, outcome: Result<String, Error>, in context: Context) async {
        context.revoke(.worker(room: context.readRoom().id, task: taskID))
        guard let index = context.readRoom().tasks.firstIndex(where: { $0.id == taskID }) else { runs[taskID] = nil; return }
        let member = context.readRoom().tasks[index].member
        if case .success(let text) = outcome, context.readRoom().tasks[index].status == .running,
           !CommandWorkerRun.loadsTools(executor) {
            let summary = CommandWorkerPrompt.summaryLine(text)
            for path in commits.heldFiles(of: taskID) {
                _ = await commits.submitFile(taskID, path: path, summary: summary, readRoom: context.readRoom)
            }
        }
        var uncommitted: [String] = []
        var unclaimed: [String] = []
        if let workspace = workspace(in: context), let changes = try? await services.worktree.changes(in: workspace) {
            let waiting = Set(context.readRoom().pendingApprovals.filter { $0.taskID == taskID }.compactMap { approval -> String? in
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
                    if context.readRoom().tasks[index].status != .cancelled { unclaimed.append(change.path) }
                }
            }
            // What it leaves uncommitted is known from now on; no later task is blamed for it.
            strays.formUnion(uncommitted.map(WorktreePath.lockKey))
            commits.releaseAfterRun(taskID, keeping: waiting)
        } else {
            commits.releaseFiles(for: taskID)
        }
        guard let index = context.readRoom().tasks.firstIndex(where: { $0.id == taskID }) else { return }
        let stopped = context.readRoom().tasks[index].status == .cancelled
        switch outcome {
        case .success(let text):
            if !stopped { context.updateTask(at: index, .status(.done)) }
            context.updateTask(at: index, .result(String(text.prefix(6_000))))
        case .failure(let failure):
            let message = failure.localizedDescription
            if !stopped {
                if QuotaSignal.isQuotaFailure(message) {
                    context.updateTask(at: index, .status(.waitingQuota))
                    services.quotaFailure(member, executor, message)
                } else {
                    context.updateTask(at: index, .status(.failed))
                }
            }
            context.updateTask(at: index, .result(String(message.prefix(2_000))))
        }
        context.updateTask(at: index, .unclaimedChanges(unclaimed))
        context.updateTask(at: index, .finishedAt(services.now()))
        let task = context.readRoom().tasks[index]
        runs.removeValue(forKey: taskID)
        context.emit(.settled(task, uncommitted: uncommitted, unclaimed: unclaimed))
        schedule(in: context)
    }

    /// Ends a task that never ran.
    private func settle(_ taskID: UUID, status: CommandTaskStatus, result: String, context: Context) {
        guard let index = context.readRoom().tasks.firstIndex(where: { $0.id == taskID }) else { return }
        context.updateTask(at: index, .status(status))
        context.updateTask(at: index, .result(result))
        context.updateTask(at: index, .finishedAt(services.now()))
        claimRetries.end(for: taskID)
        commits.releaseFiles(for: taskID)
        context.emit(.settled(context.readRoom().tasks[index], uncommitted: [], unclaimed: []))
    }
}
