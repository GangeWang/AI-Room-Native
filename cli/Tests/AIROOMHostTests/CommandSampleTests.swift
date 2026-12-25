@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMGit
import AIROOMIdentity
import Foundation
import XCTest

/// The pictures of the command rooms: one made-up tea shop, in each state the owner can meet.
@MainActor
final class CommandSampleTests: XCTestCase {
    private var bench: CommandBench!
    private let roomID = SampleTestCase.id(1), branch = "command-room/tidy-old-pages"
    private let menu = "8f21c4d09be2a7710c35d86e4f9a1b20c7d6e5f4", old = "c71fe20d3a4b5c6d7e8f90112233445566778899"

    override func tearDown() async throws { bench?.close(); bench = nil }

    private func at(_ minutes: Double) -> Date { SampleTestCase.now.addingTimeInterval(minutes * 60) }

    /// The room while its second task runs. `folder` matters only where something reads it.
    private func room(folder: String = "C:/範例/tea-shop-site") -> CommandRoom {
        let made = CommandTask(id: SampleTestCase.id(11), member: .codex, instruction: "把菜單抽成 menu.json，首頁改成讀這個檔。", status: .done,
                               result: "完成，共 24 道。首頁已改成讀 `menu.json`。", commits: [menu], createdAt: at(2), finishedAt: at(9))
        let clearing = CommandTask(id: SampleTestCase.id(12), member: .claude, instruction: "清掉沒有用到的舊頁面，先列出來再刪。", declaredFiles: ["old/menu-2019.html"],
                                   status: .running, createdAt: at(10))
        func entry(_ number: Int, _ kind: CommandEntryKind, _ author: MemberID?, _ body: String, task: UUID? = nil) -> CommandEntry {
            CommandEntry(id: SampleTestCase.id(100 + number), kind: kind, author: author, body: body, taskID: task, at: at(Double(number)))
        }
        var room = CommandRoom(id: roomID, title: "整理舊頁面", goal: "把官網裡沒人用的舊頁面清掉，菜單改成資料檔，最後交回一個分支。", folder: folder, branch: branch,
                               commander: .claude, members: [.claude, .codex], budget: CommandBudget(limit: 30, used: 9), status: .running, entries: [
            entry(0, .system, nil, CommandLogText.worktreeReady.text("C:/範例/tea-shop-site/.airoom-wip/tidy-old-pages", branch, english: false)),
            entry(1, .owner, nil, "先整理菜單，再處理舊頁面。"),
            entry(2, .commander, .claude, "了解。菜單先交給 Codex，我來找沒有用到的頁面。"),
            entry(3, .dispatch, .codex, made.instruction, task: made.id),
            entry(9, .taskResult, .codex, "完成，共 24 道。首頁已改成讀 `menu.json`。", task: made.id),
            entry(10, .dispatch, .claude, clearing.instruction, task: clearing.id)
        ], tasks: [made, clearing], createdAt: at(-1), updatedAt: at(12))
        room.head = old
        return room
    }
    private func icons() -> CommandRoom {
        CommandRoom(id: SampleTestCase.id(2), title: "換掉舊圖示", goal: "把圖示換成同一套。", folder: "C:/範例/icons", branch: "command-room/icons", commander: .claude,
                    members: [.codex], budget: CommandBudget(limit: 20, used: 4), status: .paused, createdAt: at(-90), updatedAt: at(-60))
    }
    private func deletion(_ number: Int, _ path: String, _ message: String, change: ChangeKind = .deleted, fraction: Double = 1, reason: CommandRiskReason = .deletesFile) -> CommandApproval {
        CommandApproval(id: SampleTestCase.id(200 + number), action: .commit(path: path, change: change, removedFraction: fraction), reason: reason,
                        taskID: SampleTestCase.id(12), requestedAt: at(12), message: message)
    }

    /// Opens the rooms after the launch, which would have paused a running one.
    private func show(_ rooms: [CommandRoom], isWorking: Bool = false, language: InterfaceLanguage = .zhTW, delivery: CommandRoomDelivery? = nil) async throws {
        var state = SampleTestCase.empty()
        state.settings.language = language
        bench = try await CommandBench(state, delivery: delivery)
        for executor in Set(bench.host.archive.members.map(\.executor)) { bench.host.cliAccounts.check(executor, settings: bench.host.archive.settings) }
        try await bench.wait("accounts") { bench.host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        bench.host.state.archive.commandRooms.rooms = rooms
        // Any call about a room opens it; this one changes nothing.
        if isWorking, let first = rooms.first { try await bench.call("commandRooms.setBudget", ["room": first.id.uuidString, "limit": first.budget.limit]) }
        if let first = rooms.first { try await bench.open(first.id) }
    }

    func testEmptyAndTheForm() async throws {
        try await show([])
        try await bench.sample("command-empty")
        bench.close()
        try await show([room(), icons()], isWorking: true)
        XCTAssertEqual(bench.list("rooms", in: "command-rooms").count, 2)
        try await bench.sample("command-form", key: "new")
    }

    func testRunning() async throws {
        var room = room()
        room.tasks.append(CommandTask(id: SampleTestCase.id(13), member: .codex, instruction: "幫剩下的頁面補上標題與描述。每一頁都要看過內容再寫，不要用同一句話；寫完列出每一頁的標題給我看，超過 30 個字的要縮短，圖片沒有替代文字的也一起補上，最後確認首頁的連結都還能點。",
                                      declaredFiles: ["about.html", "contact.html"], status: .waitingQuota, createdAt: at(11)))
        room.tasks.append(CommandTask(id: SampleTestCase.id(14), member: .codex, instruction: "把圖片壓小。", status: .failed, result: "Codex 沒有回應。",
                                      unclaimedChanges: ["img/tea.png", "img/cup.png"], createdAt: at(1), finishedAt: at(4)))
        var asked = deletion(1, "old/menu-2018.html", "更舊的菜單。")
        (asked.decision, asked.decidedAt) = (.approved, at(6))
        room.approvals = [asked]
        try await show([room, icons()], isWorking: true)
        XCTAssertEqual(bench.object("controls")["canPause"] as? Bool, true)
        XCTAssertEqual(bench.list("tasks").map { $0["status"] as? String }, ["running", "waitingQuota", "done", "failed"])
        try await bench.sample("command-running", room: roomID)
    }

    func testApprovals() async throws {
        var room = room()
        room.approvals = [deletion(1, "old/menu-2019.html", "刪掉沒有任何頁面連到的舊菜單。")]
        try await show([room, icons()], isWorking: true)
        XCTAssertEqual(bench.list("approvals").first?["title"] as? String, "刪除並提交 old/menu-2019.html")
        try await bench.sample("command-approve-commit", room: roomID)
        bench.close()

        room.approvals += [deletion(2, "styles/site.css", "拿掉沒有頁面用到的樣式。", change: .modified, fraction: 0.63, reason: .largeRemoval),
                           deletion(3, ".github/workflows/deploy.yml", "部署時不要再複製 old 資料夾。", change: .modified, fraction: 0.1, reason: .sensitivePath)]
        try await show([room, icons()], isWorking: true, language: .english)
        XCTAssertEqual(bench.list("approvals").last?["reason"] as? String, "This is a sensitive file (CI, git settings or agent instructions).")
        try await bench.sample("command-approve-many", room: roomID)
        bench.close()

        room.budget = CommandBudget(limit: 30, used: 30)
        room.status = .paused
        room.approvals = [CommandApproval(id: SampleTestCase.id(210), action: .spend(calls: 1), reason: .budgetExhausted, requestedAt: at(12))]
        try await show([room, icons()])
        XCTAssertEqual(bench.object("controls")["canStart"] as? Bool, true)
        try await bench.sample("command-approve-budget", room: roomID)
    }

    func testDelivery() async throws {
        let git = ToldGit(room: roomID, commits: [(old, "刪除 2019 年的舊菜單頁", "Claude Code"), (menu, "把菜單抽成 menu.json", "Codex")])
        try await show([], delivery: CommandRoomDelivery(worktree: CommandWorktree(git: git), git: git, pullRequests: NoPullRequests()))
        var room = room(folder: bench.project.path)
        room.status = .paused
        room.tasks[1].status = .done
        room.tasks[1].commits = [old]
        room.tasks[1].finishedAt = at(14)
        room.approvals = [CommandApproval(id: SampleTestCase.id(220), action: .openPullRequest(branch: branch), reason: .remote, requestedAt: at(15))]
        let workspace = try XCTUnwrap(RoomWorkspace(room: room, dataFolder: bench.data.appendingPathComponent("command-rooms", isDirectory: true)))
        try FileManager.default.createDirectory(at: workspace.gitDirectory, withIntermediateDirectories: true)
        try bench.write("gitdir: \(workspace.gitDirectory.path)\n", ".git", in: workspace.work)
        bench.host.state.archive.commandRooms.rooms = [room, icons()]
        try await bench.open(roomID)
        try await bench.call("commandRooms.review", ["room": roomID.uuidString])
        try await bench.wait("plan") { bench.object("review")["plan"] is [String: Any] }
        let plan = try XCTUnwrap(bench.object("review")["plan"] as? [String: Any])
        XCTAssertEqual(plan["files"] as? [String], ["index.html", "menu.json", "old/menu-2019.html"])
        XCTAssertEqual(plan["uncommitted"] as? [String], ["notes.txt"])
        XCTAssertEqual(plan["canOpenPullRequest"] as? Bool, true)
        try await bench.sample("command-delivery", room: roomID)
        try await bench.call("commandRooms.closeReview", ["room": roomID.uuidString])
    }

    func testDelivered() async throws {
        var room = room()
        room.status = .finished
        room.budget = CommandBudget(limit: 30, used: 14)
        room.tasks[1].status = .done
        room.tasks[1].result = "完成，刪掉一個沒人用的頁面。"
        room.tasks[1].commits = [old]
        room.tasks[1].finishedAt = at(14)
        room.entries.append(CommandEntry(id: SampleTestCase.id(114), kind: .taskResult, author: .claude, body: room.tasks[1].result, taskID: room.tasks[1].id, at: at(14)))
        room.delivery = CommandDeliveryOutcome(branch: branch, head: old, pushed: true, pullRequestURL: "https://github.com/sample/tea-shop-site/pull/12",
                                               retired: true, at: at(20), pushRequested: true, pullRequestRequested: true)
        try await show([room, icons()])
        XCTAssertEqual(bench.object("delivery")["head"] as? String, "c71fe20d")
        XCTAssertEqual(bench.object("room")["hasEnded"] as? Bool, true)
        try await bench.sample("command-delivered", key: roomID.uuidString, room: roomID)
    }
}

/// Git that tells one made-up history, so that a sample does not change from run to run.
private struct ToldGit: GitRunning {
    let room: UUID, commits: [(hash: String, subject: String, member: String)]

    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
        func said(_ text: String, status: Int32 = 0) -> GitResult { GitResult(status: status, stdout: Data(text.utf8), stderr: "") }
        if arguments.contains("log") {
            let made = commits.map { "\($0.hash)\u{1f}\($0.subject)\u{1f}\($0.subject)\n\nAIROOM-Room: \(room.uuidString)\nAIROOM-Member: \($0.member)\n\u{1e}\n" }
            return said(made.joined() + String(repeating: "a", count: 40) + "\u{1f}第一版\u{1f}第一版\n\u{1e}\n")
        }
        if arguments.contains("diff") { return said("index.html\nmenu.json\nold/menu-2019.html\n") }
        if arguments.contains("remote") { return said("git@github.com:sample/tea-shop-site.git\n") }
        if arguments.contains("status") { return said("?? notes.txt\0") }
        if arguments.contains("rev-parse") { return said("", status: 1) }
        return said("")
    }
}
