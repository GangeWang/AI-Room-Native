import Foundation

/// Owns file locks and the serial queue for reviewing and applying Git commits.
@MainActor
final class CommandRoomCommits {
    struct Context {
        let room: () -> CommandRoom
        let updateRoom: ((inout CommandRoom) -> Void) -> Void
        let workspace: () -> RoomWorkspace?
        let isRunning: (UUID) -> Bool
        let schedule: () -> Void
        let appendEntry: (CommandEntryKind, String, MemberID?, UUID?) -> Void
        let deliver: (String) -> Void
        let notify: (String, String) -> Void
        let failed: (Error) -> CommandToolReply

        func log(_ kind: CommandEntryKind, _ body: String, author: MemberID? = nil, taskID: UUID? = nil) {
            appendEntry(kind, body, author, taskID)
        }
    }

    var locks: FileLockTable?
    var deciding: Set<UUID> = []
    private let services: CommandRoomServices
    private let queue: CommandCommitQueue

    init(services: CommandRoomServices, changed: @escaping () -> Void) {
        self.services = services
        self.queue = CommandCommitQueue(changed: changed)
    }

    var isPending: Bool { queue.isPending }
    func stop() { queue.stop() }
    func drain() async { await queue.drain() }

    func submitFile(_ task: UUID, path: String, summary: String, in context: Context) async -> CommandToolReply {
        await queue.submit({ await self.commitFile(task, path: path, summary: summary, generation: $0, in: context) },
                           cancelled: stoppedCommit())
    }

    func submitApproval(_ approval: CommandApproval, task: UUID, path: String, in context: Context) async -> CommandToolReply {
        await queue.submit({ await self.approveCommit(approval, task: task, path: path, generation: $0, in: context) },
                           cancelled: stoppedCommit())
    }

    private var english: Bool { services.settings().language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private var replies: CommandRoomReplies { CommandRoomReplies(english: english, name: services.memberName) }
    private func error(_ text: String) -> CommandToolReply { CommandToolReply(text, isError: true) }

    private func stoppedCommit() -> CommandToolReply {
        error(t("這次提交已中止。", "This commit was stopped."))
    }

    func reserveApprovalPath(_ path: String, task: UUID, workspace: RoomWorkspace?) -> Bool {
        if locks == nil, let workspace { locks = FileLockTable(root: workspace.work) }
        if case .granted? = locks?.claim([path], for: task) { return true }
        return false
    }

    private func expire(_ approval: CommandApproval, path: String, in context: Context) -> CommandToolReply {
        context.updateRoom { $0.decideApproval(approval.id, as: .expired, at: services.now()) }
        if let task = approval.taskID, !context.isRunning(task) {
            locks?.release(path, for: task)
            context.schedule()
        }
        let text = t("「\(path)」的核准已失效。請重新送出目前的改動。", "Approval for \(path) expired. Submit the current change again.")
        context.log(.approval, text, taskID: approval.taskID)
        context.deliver(text)
        return error(text)
    }

    private func approveCommit(_ approval: CommandApproval, task: UUID, path: String, generation: Int, in context: Context) async -> CommandToolReply {
        guard let workspace = context.workspace(), let head = context.room().head else { return stoppedCommit() }
        guard let snapshot = approval.snapshot, reserveApprovalPath(path, task: task, workspace: workspace) else { return expire(approval, path: path, in: context) }
        do {
            let prepared = try await services.worktree.prepareCommit(path: path, in: workspace, expectedHead: head)
            guard generation == queue.generation else { return stoppedCommit() }
            guard prepared.path == path, prepared.snapshot == snapshot, locks?.holders(of: path) == [task] else {
                return expire(approval, path: path, in: context)
            }
            let reply = await performCommit(task, prepared: prepared, summary: approval.message ?? "Update \(path)", in: workspace, context: context)
            if !reply.isError {
                context.updateRoom { $0.decideApproval(approval.id, as: .approved, at: services.now()) }
                context.schedule()
            }
            context.log(.approval, reply.text, taskID: task)
            context.deliver(t("[AI Room] 擁有者核准了 \(path) 的提交：", "[AI Room] The owner approved the commit of \(path): ") + reply.text)
            return reply
        } catch CommandWorktreeError.nothingToCommit(_), CommandWorktreeError.outsideWorktree(_) {
            return generation == queue.generation ? expire(approval, path: path, in: context) : stoppedCommit()
        } catch {
            return context.failed(error)
        }
    }

    private func commitFile(_ taskID: UUID, path: String, summary: String, generation: Int, in context: Context) async -> CommandToolReply {
        guard let workspace = context.workspace(), let head = context.room().head, context.isRunning(taskID) else { return stoppedCommit() }
        let holders = locks?.holders(of: path) ?? []
        guard holders == [taskID] else {
            return error(holders.isEmpty ? t("先用 claim_files 申請「\(path)」再提交。", "Claim \(path) with claim_files before you commit it.")
                                         : t("「\(path)」由別的任務持有。", "Another task holds \(path)."))
        }
        let prepared: PreparedCommandCommit
        do { prepared = try await services.worktree.prepareCommit(path: path, in: workspace, expectedHead: head) }
        catch { return context.failed(error) }
        guard generation == queue.generation, context.isRunning(taskID) else { return stoppedCommit() }
        let selected = prepared.path
        guard locks?.holders(of: selected) == [taskID] else { return stoppedCommit() }
        switch services.policy.verdict(for: prepared.action, budget: context.room().budget) {
        case .deny(let reason):
            return error(t("不能提交「\(selected)」：\(replies.reason(reason))。", "You cannot commit \(selected): \(replies.reason(reason))."))
        case .ask(let reason):
            let approval = CommandApproval(action: prepared.action, reason: reason, taskID: taskID, requestedAt: services.now(),
                                           message: String(summary.prefix(CommandTools.maxText)), snapshot: prepared.snapshot)
            context.updateRoom { $0.approvals.append(approval) }
            context.log(.approval, t("要提交「\(selected)」需要你核准：\(replies.reason(reason))。", "Committing \(selected) needs your approval: \(replies.reason(reason))."),
                author: context.room().tasks.first { $0.id == taskID }?.member, taskID: taskID)
            context.notify(t("指揮室有一張核准卡", "A command room needs your approval"), selected)
            return CommandToolReply(t("這個提交要等擁有者核准。在那之前不要再改這個檔案。",
                                      "This commit needs the owner's approval. Leave this file alone until then."))
        case .allow:
            return await performCommit(taskID, prepared: prepared, summary: summary, in: workspace, context: context)
        }
    }

    private func performCommit(_ taskID: UUID, prepared: PreparedCommandCommit, summary: String, in workspace: RoomWorkspace, context: Context) async -> CommandToolReply {
        guard let task = context.room().tasks.first(where: { $0.id == taskID }) else { return stoppedCommit() }
        let path = prepared.path
        let message = CommandCommitMessage.make(summary: summary, path: path, room: context.room().id, task: taskID,
                                                member: services.memberName(task.member))
        do {
            let made = try await services.worktree.commit(prepared, message: message, in: workspace)
            context.updateRoom { $0.head = made }
            if let index = context.room().tasks.firstIndex(where: { $0.id == taskID }) {
                context.updateRoom { $0.tasks[index].commits.append(made) }
            }
            locks?.release(path, for: taskID)
            return CommandToolReply(t("已提交「\(path)」（\(made.prefix(8))），已釋放檔案鎖。", "Committed \(path) (\(made.prefix(8))) and released its lock."))
        } catch { return context.failed(error) }
    }
}
