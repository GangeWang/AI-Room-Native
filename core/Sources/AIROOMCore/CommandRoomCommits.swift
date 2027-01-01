import Foundation

/// Owns file locks and the serial queue for reviewing and applying Git commits.
@MainActor
final class CommandRoomCommits {
    enum Event {
        case queueChanged
        case locksChanged
        case committed(String, task: UUID)
        case requestedApproval(CommandApproval)
        case decidedApproval(UUID, CommandApprovalDecision, at: Date)
        case schedule
        case log(CommandEntryKind, String, author: MemberID? = nil, taskID: UUID? = nil)
        case deliver(String)
        case notice(CommandNotice)
        case gitFailed(Error)
    }

    private var locks: FileLockTable?
    var deciding: Set<UUID> = []
    private let services: CommandRoomServices
    private let emit: (Event) -> Void
    private let queue: CommandCommitQueue
    private let makeLocks: (URL) -> FileLockTable

    init(services: CommandRoomServices, makeLocks: @escaping (URL) -> FileLockTable = { FileLockTable(root: $0) },
         emit: @escaping (Event) -> Void) {
        self.services = services
        self.makeLocks = makeLocks
        self.emit = emit
        self.queue = CommandCommitQueue { emit(.queueChanged) }
    }

    // MARK: File locks

    var hasLockTable: Bool { locks != nil }

    /// Publish only the final, changed lock set. An observer may immediately
    /// read heldFiles, so finish mutating the value before notifying it.
    @discardableResult
    private func updateLocks<Result>(_ edit: (inout FileLockTable) -> Result) -> Result? {
        guard var updated = locks else { return nil }
        let result = edit(&updated)
        if updated != locks {
            locks = updated
            emit(.locksChanged)
        }
        return result
    }

    /// Restore claims for pending snapshots before the room starts again.
    func prepareFileLocks(in workspace: RoomWorkspace, pendingApprovals: [CommandApproval]) {
        prepareLockTable(in: workspace)
        updateLocks { table in
            for approval in pendingApprovals where approval.snapshot != nil {
                if case .commit(let path, _, _) = approval.action, let task = approval.taskID {
                    table.restore(path, for: task)
                }
            }
        }
    }

    func claimFiles(_ paths: [String], for task: UUID) -> FileLockTable.ClaimResult? {
        updateLocks { $0.claim(paths, for: task) }
    }

    func heldFiles(of task: UUID) -> [String] { locks?.paths(heldBy: task) ?? [] }

    func holders(of path: String) -> Set<UUID> { locks?.holders(of: path) ?? [] }

    private func ownership(of path: String) -> FileLockTable.Ownership? { locks?.ownership(of: path) }

    func releaseFile(_ path: String, for task: UUID) { updateLocks { $0.release(path, for: task) } }

    func releaseFiles(for task: UUID) { updateLocks { $0.releaseAll(for: task) } }

    func clearFileLocks() { updateLocks { $0.clear() } }

    /// Keeps claims for edits that still need the owner's approval.
    func releaseAfterRun(_ task: UUID, keeping approvalKeys: Set<String>) {
        updateLocks { table in
            for path in table.paths(heldBy: task) where !approvalKeys.contains(WorktreePath.lockKey(path)) {
                table.release(path, for: task)
            }
        }
    }

    private func prepareLockTable(in workspace: RoomWorkspace) {
        if locks == nil { locks = makeLocks(workspace.work) }
    }

    private func reserveApprovalPath(_ path: String, task: UUID, workspace: RoomWorkspace) -> FileLockTable.ClaimResult? {
        prepareLockTable(in: workspace)
        return claimFiles([path], for: task)
    }

    // MARK: Commit queue

    var isPending: Bool { queue.isPending }
    func stop() { queue.stop() }
    func drain() async { await queue.drain() }

    func submitFile(_ task: UUID, path: String, summary: String, readRoom: @escaping () -> CommandRoom) async -> CommandToolReply {
        await queue.submit({ await self.commitFile(task, path: path, summary: summary, generation: $0, readRoom: readRoom) },
                           cancelled: stoppedCommit())
    }

    func submitApproval(_ approval: CommandApproval, task: UUID, path: String, readRoom: @escaping () -> CommandRoom) async -> CommandToolReply {
        await queue.submit({ await self.approveCommit(approval, task: task, path: path, generation: $0, readRoom: readRoom) },
                           cancelled: stoppedCommit())
    }

    private var english: Bool { services.settings().language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private func line(_ text: CommandLogText, _ details: String...) -> String { text.text(details, english: english) }
    private var replies: CommandRoomReplies { CommandRoomReplies(english: english, name: services.memberName) }
    private func error(_ text: String) -> CommandToolReply { CommandToolReply(text, isError: true) }

    private func stoppedCommit() -> CommandToolReply {
        error(line(.commitStopped))
    }

    private func failed(_ cause: Error) -> CommandToolReply {
        emit(.gitFailed(cause))
        return error(cause.localizedDescription)
    }

    private func expire(_ approval: CommandApproval, path: String, readRoom: () -> CommandRoom) -> CommandToolReply {
        emit(.decidedApproval(approval.id, .expired, at: services.now()))
        if let task = approval.taskID { releaseIfIdle(path, task: task, room: readRoom()) }
        let text = line(.approvalExpired, path)
        emit(.log(.approval, text, taskID: approval.taskID))
        emit(.deliver(text))
        return error(text)
    }

    /// Nobody can say now who holds the file, so the approval stays open and keeps its claim.
    private func unclear(_ path: String, task: UUID) -> CommandToolReply {
        let text = line(.commitUnclear, path)
        emit(.log(.approval, text, taskID: task))
        return error(text)
    }

    private func releaseIfIdle(_ path: String, task: UUID, room: CommandRoom) {
        guard !room.isTaskRunning(task) else { return }
        releaseFile(path, for: task)
        emit(.schedule)
    }

    private func approveCommit(_ approval: CommandApproval, task: UUID, path: String, generation: Int, readRoom: () -> CommandRoom) async -> CommandToolReply {
        let room = readRoom()
        guard let workspace = RoomWorkspace(room: room, dataFolder: services.dataFolder), let head = room.head else { return stoppedCommit() }
        guard let snapshot = approval.snapshot else { return expire(approval, path: path, readRoom: readRoom) }
        switch reserveApprovalPath(path, task: task, workspace: workspace) {
        case .granted?: break
        case .undetermined?: return unclear(path, task: task)
        case .busy?, .invalid?, nil: return expire(approval, path: path, readRoom: readRoom)
        }
        do {
            let prepared = try await services.worktree.prepareCommit(path: path, in: workspace, expectedHead: head)
            guard generation == queue.generation else { return stoppedCommit() }
            let owners = ownership(of: path)
            guard owners?.isCertain != false else { return unclear(path, task: task) }
            guard prepared.path == path, prepared.snapshot == snapshot, owners?.holders == [task] else {
                return expire(approval, path: path, readRoom: readRoom)
            }
            let reply = await performCommit(task, prepared: prepared, summary: approval.message ?? "Update \(path)", in: workspace, room: readRoom())
            if !reply.isError {
                emit(.decidedApproval(approval.id, .approved, at: services.now()))
                emit(.schedule)
            } else if generation == queue.generation {
                releaseIfIdle(path, task: task, room: readRoom())
            }
            emit(.log(.approval, reply.text, taskID: task))
            emit(.deliver(t("[AI Room] 擁有者核准了 \(path) 的提交：", "[AI Room] The owner approved the commit of \(path): ") + reply.text))
            return reply
        } catch CommandWorktreeError.nothingToCommit(_), CommandWorktreeError.outsideWorktree(_) {
            return generation == queue.generation ? expire(approval, path: path, readRoom: readRoom) : stoppedCommit()
        } catch {
            let reply = failed(error)
            if generation == queue.generation { releaseIfIdle(path, task: task, room: readRoom()) }
            return reply
        }
    }

    private func commitFile(_ taskID: UUID, path: String, summary: String, generation: Int, readRoom: () -> CommandRoom) async -> CommandToolReply {
        let room = readRoom()
        guard let workspace = RoomWorkspace(room: room, dataFolder: services.dataFolder), let head = room.head,
              room.isTaskRunning(taskID) else { return stoppedCommit() }
        let owners = ownership(of: path)
        guard owners?.isCertain != false else { return error(line(.commitUnclear, path)) }
        guard owners?.holders == [taskID] else {
            return error(owners?.holders.isEmpty != false ? t("先用 claim_files 申請「\(path)」再提交。", "Claim \(path) with claim_files before you commit it.")
                                         : t("「\(path)」由別的任務持有。", "Another task holds \(path)."))
        }
        let prepared: PreparedCommandCommit
        do { prepared = try await services.worktree.prepareCommit(path: path, in: workspace, expectedHead: head) }
        catch { return failed(error) }
        let current = readRoom()
        guard generation == queue.generation, current.isTaskRunning(taskID) else { return stoppedCommit() }
        let selected = prepared.path
        let holders = ownership(of: selected)
        guard holders?.isCertain != false else { return error(line(.commitUnclear, selected)) }
        guard holders?.holders == [taskID] else { return stoppedCommit() }
        switch services.policy.verdict(for: prepared.action, budget: current.budget) {
        case .deny(let reason):
            return error(t("不能提交「\(selected)」：\(replies.reason(reason))。", "You cannot commit \(selected): \(replies.reason(reason))."))
        case .ask(let reason):
            let approval = CommandApproval(action: prepared.action, reason: reason, taskID: taskID, requestedAt: services.now(),
                                           message: String(summary.prefix(CommandTools.maxText)), snapshot: prepared.snapshot)
            emit(.requestedApproval(approval))
            emit(.log(.approval, line(.needsApproval, selected, replies.reason(reason)),
                      author: readRoom().tasks.first { $0.id == taskID }?.member, taskID: taskID))
            emit(.notice(CommandNotice(kind: .approvalRequired(path: selected), language: services.settings().language)))
            return CommandToolReply(t("這個提交要等擁有者核准。在那之前不要再改這個檔案。",
                                      "This commit needs the owner's approval. Leave this file alone until then."))
        case .allow:
            return await performCommit(taskID, prepared: prepared, summary: summary, in: workspace, room: readRoom())
        }
    }

    private func performCommit(_ taskID: UUID, prepared: PreparedCommandCommit, summary: String, in workspace: RoomWorkspace, room: CommandRoom) async -> CommandToolReply {
        guard let task = room.tasks.first(where: { $0.id == taskID }) else { return stoppedCommit() }
        let path = prepared.path
        let message = CommandCommitMessage.make(summary: summary, path: path, room: room.id, task: taskID,
                                                member: services.memberName(task.member))
        do {
            let made = try await services.worktree.commit(prepared, message: message, in: workspace)
            emit(.committed(made, task: taskID))
            releaseFile(path, for: taskID)
            return CommandToolReply(line(.committed, path, String(made.prefix(8))))
        } catch { return failed(error) }
    }
}
