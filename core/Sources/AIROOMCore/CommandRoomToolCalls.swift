import Foundation

/// Validates command-room tool calls and formats their replies.
/// Applies typed requests through the engine, which owns the room and task lifecycle.
@MainActor
final class CommandRoomToolCalls {
    enum Action {
        case enqueue(CommandTask)
        case pauseForBudget
        case cancelPending(UUID)
        case cancelRunning(UUID)
        case askOwner(String)
        case report(String, done: Bool)
    }

    private let services: CommandRoomServices
    private let commits: CommandRoomCommits
    private let waits = CommandTaskWaits()

    init(services: CommandRoomServices, commits: CommandRoomCommits) {
        self.services = services
        self.commits = commits
    }

    private var english: Bool { services.settings().language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private var replies: CommandRoomReplies { CommandRoomReplies(english: english, name: services.memberName) }

    func handle(_ caller: CommandCaller, _ call: CommandToolCall, readRoom: @escaping () -> CommandRoom,
                linkOpen: () -> Bool, apply: (Action) -> Void) async -> CommandToolReply {
        guard caller.room == readRoom().id else { return error(t("這不是你的指揮室。", "This is not your room.")) }
        switch (caller, call) {
        case (.commander, .listMembers): return listMembers(readRoom: readRoom)
        case (.commander, .dispatch(let member, let instruction, let files)): return dispatch(member, instruction, files, readRoom: readRoom, apply: apply)
        case (.commander, .wait(let ids, let seconds)): return await wait(ids, seconds: seconds, readRoom: readRoom, linkOpen: linkOpen)
        case (.commander, .taskStatus(let id)): return taskStatus(id, in: readRoom())
        case (.commander, .cancel(let id)): return cancel(id, in: readRoom(), apply: apply)
        case (.commander, .askOwner(let question)):
            apply(.askOwner(question))
            return CommandToolReply(t("已轉給擁有者。請結束這一輪，答覆會以訊息送回。", "Sent to the owner. End your turn; the answer comes as a message."))
        case (.commander, .report(let summary, let done)):
            apply(.report(summary, done: done))
            return CommandToolReply(t("已轉達擁有者。", "Passed on to the owner."))
        case (.worker(_, let task), .claimFiles(let paths)): return claim(paths, for: task, readRoom: readRoom)
        case (.worker(_, let task), .commit(let path, let message)):
            guard readRoom().isTaskRunning(task) else { return error(t("這個任務已經結束，不能再提交。", "This task has ended; it cannot commit any more.")) }
            return await commits.submitFile(task, path: path, summary: message, readRoom: readRoom)
        default: return error(t("這個工具不是給你用的。", "This tool is not yours to call."))
        }
    }

    private func error(_ text: String) -> CommandToolReply { CommandToolReply(text, isError: true) }

    private func listMembers(readRoom: () -> CommandRoom) -> CommandToolReply {
        let states = readRoom().members.map { member in
            let executor = services.executor(member)
            return CommandRoomReplies.MemberState(
                member: member, executor: executor, usesTools: CommandWorkerRun.loadsTools(executor),
                running: readRoom().tasks.filter { $0.member == member && $0.status == .running }.count,
                queued: readRoom().tasks.filter { $0.member == member && $0.status == .queued }.count,
                unavailable: services.unavailable(member))
        }
        return CommandToolReply(replies.members(states))
    }

    private func member(named raw: String, in room: CommandRoom) -> MemberID? {
        let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
        return room.members.first { $0.rawValue.lowercased() == key }
            ?? room.members.first { services.memberName($0).lowercased() == key }
    }

    private func dispatch(_ raw: String, _ instruction: String, _ rawFiles: [String],
                          readRoom: () -> CommandRoom, apply: (Action) -> Void) -> CommandToolReply {
        guard readRoom().status == .running else { return error(t("房間暫停中，現在不能派工。", "The room is paused; nothing can be dispatched now.")) }
        guard let member = member(named: raw, in: readRoom()) else {
            return error(t("沒有這位成員：\(raw)。可以派工的有：", "No such member: \(raw). You can dispatch to: ")
                         + replies.list(readRoom().members.map(services.memberName)))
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
        guard readRoom().budget.allows(1) else {
            apply(.pauseForBudget)
            return error(t("預算用完了，房間已暫停，等擁有者決定。", "The budget is used up; the room is paused until the owner decides."))
        }
        let task = CommandTask(member: member, instruction: instruction, declaredFiles: files, createdAt: services.now())
        apply(.enqueue(task))
        let state = readRoom().tasks.first { $0.id == task.id }?.status ?? .queued
        return CommandToolReply(t("已派給 \(services.memberName(member))，任務 ID：\(task.id.uuidString.lowercased())（\(replies.status(state))）。用 wait 等它結束。",
                                  "Dispatched to \(services.memberName(member)); task ID \(task.id.uuidString.lowercased()) (\(replies.status(state))). Use wait to wait for it."))
    }

    private func wait(_ raw: [String], seconds: Int, readRoom: () -> CommandRoom,
                      linkOpen: () -> Bool) async -> CommandToolReply {
        switch await waits.wait(for: raw, seconds: seconds, tasks: { readRoom().tasks }, linkOpen: linkOpen) {
        case .unknown(let id): return error(t("沒有這個任務：\(id)", "No such task: \(id)"))
        case .ready(let tasks): return CommandToolReply(tasks.map { replies.detail($0) }.joined(separator: "\n\n"))
        case .idle: return CommandToolReply(t("沒有執行中或排隊中的任務。", "No task is running or queued."))
        case .stillGoing(let open):
            return CommandToolReply(t("還沒結束：", "Still going: ") + "\n" + open.map(replies.line).joined(separator: "\n"))
        }
    }

    func wakeWaiters() { waits.wakeAll() }

    private func taskStatus(_ raw: String, in room: CommandRoom) -> CommandToolReply {
        guard let index = CommandTaskWaits.index(of: raw, in: room.tasks) else { return error(t("沒有這個任務：\(raw)", "No such task: \(raw)")) }
        let task = room.tasks[index]
        waits.noteSeen(task)
        let held = commits.heldFiles(of: task.id)
        var text = replies.detail(task)
        if !held.isEmpty { text += "\n" + t("持有的檔案：", "Holds: ") + replies.list(held) }
        return CommandToolReply(text)
    }

    private func cancel(_ raw: String, in room: CommandRoom, apply: (Action) -> Void) -> CommandToolReply {
        guard let index = CommandTaskWaits.index(of: raw, in: room.tasks) else { return error(t("沒有這個任務：\(raw)", "No such task: \(raw)")) }
        let task = room.tasks[index]
        switch task.status {
        case .queued, .waitingQuota:
            apply(.cancelPending(task.id))
            return CommandToolReply(t("已中止，它還沒開始。", "Cancelled before it started."))
        case .running:
            apply(.cancelRunning(task.id))
            return CommandToolReply(t("正在中止。它沒提交的改動會留在 WIP 區；結束時會以訊息通知你。",
                                      "Stopping it. Its uncommitted changes stay in the worktree; you get a message when it has ended."))
        case .done, .failed, .cancelled, .interrupted:
            return CommandToolReply(t("這個任務已經結束了。", "This task has already ended."))
        }
    }

    private func claim(_ paths: [String], for taskID: UUID, readRoom: () -> CommandRoom) -> CommandToolReply {
        func taskEnded() -> CommandToolReply {
            error(t("這個任務已經結束，不能再申請檔案。", "This task has ended; it cannot claim files."))
        }
        guard readRoom().isTaskRunning(taskID), commits.hasLockTable else { return taskEnded() }
        for path in paths {
            if case .deny = services.policy.verdict(for: .touch(path: path), budget: readRoom().budget) {
                return error(t("「\(path)」不在 WIP 區裡，不能申請。", "\(path) is outside the worktree and cannot be claimed."))
            }
        }
        switch commits.claimFiles(paths, for: taskID) {
        case .granted(let held)?:
            return CommandToolReply(t("已申請：", "Claimed: ") + replies.list(held))
        case .busy(let holders)?:
            let lines = holders.sorted { $0.key < $1.key }.map { path, holder in
                let member = readRoom().tasks.first { $0.id == holder }.map { services.memberName($0.member) } ?? "?"
                return "\(path) ← \(member) (\(CommandRoomReplies.shortID(holder)))"
            }
            return error(t("這些檔案有別的任務持有，一個都沒申請到：", "Other tasks hold these files, so nothing was claimed: ")
                         + "\n" + lines.joined(separator: "\n"))
        case .invalid(let bad)?:
            return error(CommandLogText.pathsRefused.text(replies.list(bad), english: english))
        case .undetermined(let unclear)?:
            return error(CommandLogText.pathsUnclear.text(replies.list(unclear), english: english))
        case nil:
            return taskEnded()
        }
    }
}
