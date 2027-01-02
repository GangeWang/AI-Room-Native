@testable import AIROOMCore
import AIROOMCommandWire
@testable import AIROOMHostKit
import AIROOMGit
import AIROOMIdentity
import Foundation
import XCTest
#if os(Windows)
import AIROOMFiles
#endif

/// What the command rooms send, and what each call does or refuses. Git is real, nobody else is.
@MainActor
final class CommandRoomsPageTests: XCTestCase {
    private var bench: CommandBench!

    override func tearDown() async throws { bench?.close(); bench = nil }

    // MARK: Making a room

    func testTheListOffersWhoCanTakePartAndStartsEmpty() async throws {
        bench = try await CommandBench(SampleTestCase.empty())
        let offer = bench.object("offer", in: "command-rooms")
        XCTAssertEqual((offer["commanders"] as? [[String: Any]])?.map { $0["title"] as? String }, ["Claude Code · Claude", "Codex"])
        XCTAssertEqual((offer["members"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(offer["suggestedCommander"] as? String, "Claude Code")
        XCTAssertEqual(offer["suggestedMembers"] as? [String], ["Claude Code", "Codex"])
        XCTAssertTrue(bench.list("rooms", in: "command-rooms").isEmpty)
        XCTAssertNil(bench.value("pending", in: "command-rooms"))
        try await bench.open(UUID())
        XCTAssertEqual(bench.client.views("command-room").last?["gone"] as? Bool, true)
    }

    func testANewRoomIsRefusedUntilItCouldWork() async throws {
        bench = try await CommandBench()
        try bench.write("a\n", "a.txt")
        let whole: [String: Any] = ["title": "", "goal": "g", "folder": bench.project.path, "commander": "Claude Code", "members": ["Codex"], "budget": 5]
        func without(_ part: String, _ value: Any) -> [String: Any] { whole.merging([part: value]) { _, new in new } }
        try await bench.refused("create", without("folder", "  "), code: "noFolder")
        try await bench.refused("create", without("folder", bench.project.path + "/nowhere"), code: "noSuchFolder")
        try await bench.refused("create", without("folder", bench.project.path + "/a.txt"), code: "noSuchFolder")
        try await bench.refused("create", without("folder", "tea-shop-site"), code: "noSuchFolder")
        try await bench.refused("create", without("goal", " \n"), code: "noGoal")
        try await bench.refused("create", without("members", []), code: "noMembers")
        try await bench.refused("create", without("members", ["Codex", "someone"]), code: "noMembers")
        try await bench.refused("create", without("commander", "someone"), code: "cannotCommand")
        XCTAssertTrue(bench.host.commands.rooms.isEmpty)

        let made = try await bench.call("commandRooms.create", whole)
        XCTAssertEqual(made["room"] as? String, bench.host.commands.rooms.first?.id.uuidString)
        XCTAssertEqual(bench.host.commands.rooms.first?.budget.limit, 5)
        try await bench.wait("row") { bench.list("rooms", in: "command-rooms").first?["title"] as? String == "指揮室" }
        XCTAssertEqual(bench.list("rooms", in: "command-rooms").first?["folder"] as? String, "tea-shop-site")
    }

    func testAFolderWithoutARepositoryWaitsForTheOwnersWord() async throws {
        bench = try await CommandBench()
        try bench.write("a\n", "a.txt")
        let made = try await bench.call("commandRooms.create", ["title": "t", "goal": "g", "folder": bench.project.path, "commander": "Claude Code", "members": ["Codex"], "budget": 5])
        let room = made["room"] as? String ?? "", which = ["room": room]
        try await bench.refused("initialize", ["room": room, "folder": bench.project.path], code: "noQuestion")
        try await bench.refused("leaveUninitialized", which, code: "noQuestion")
        try await bench.call("commandRooms.start", which)
        try await bench.wait("question") { bench.object("pending", in: "command-rooms")["folder"] as? String == bench.project.path }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.project.appendingPathComponent(".git").path), "nothing before the owner agrees")

        try await bench.call("commandRooms.leaveUninitialized", which)
        try await bench.wait("no question") { bench.value("pending", in: "command-rooms") == nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.project.appendingPathComponent(".git").path))

        try await bench.call("commandRooms.start", which)
        try await bench.refused("initialize", ["room": room, "folder": "C:/somewhere/else"], code: "noQuestion")
        try await bench.call("commandRooms.initialize", ["room": room, "folder": bench.project.path])
        XCTAssertEqual(bench.host.commands.rooms.first?.status, .running)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bench.project.appendingPathComponent(".git").path))
    }

    func testMemoryOnlyCannotStartOrMutateACommandRoomEvenFromAStalePage() async throws {
        bench = try await CommandBench()
        try bench.write("test", "file.txt")
        let input: [String: Any] = ["title": "t", "goal": "g", "folder": bench.project.path,
                                    "commander": "Claude Code", "members": ["Codex"], "budget": 5]
        let result = try await bench.call("commandRooms.create", input)
        let room = try XCTUnwrap(result["room"] as? String)
        try await bench.open(XCTUnwrap(UUID(uuidString: room)))
        let which = ["room": room]
        try await bench.call("commandRooms.start", which)
        try await bench.wait("question") { bench.value("pending", in: "command-rooms") != nil }
        bench.host.state.storageAvailable = false
        bench.host.state.memoryOnly = true
        try await bench.wait("work disabled") {
            bench.value("canEdit", in: "command-rooms") as? Bool == false &&
            bench.value("canEdit") as? Bool == false && bench.value("pending", in: "command-rooms") == nil
        }

        try await bench.refused("create", input, code: "notSaving")
        for call in ["start", "review", "upgrade", "end"] {
            try await bench.refused(call, which, code: "notSaving")
        }
        try await bench.refused("initialize", ["room": room, "folder": bench.project.path], code: "notSaving")
        try await bench.refused("setBudget", ["room": room, "limit": 30], code: "notSaving")
        try await bench.refused("send", ["room": room, "text": "test"], code: "notSaving")
        try await bench.refused("decide", ["room": room, "approval": UUID().uuidString,
                                           "content": "test", "approve": true], code: "notSaving")
        try await bench.refused("deliver", ["room": room, "number": 1, "push": false, "openPullRequest": false,
                                            "title": "", "body": ""], code: "notSaving")
        try await bench.call("commandRooms.leaveUninitialized", which)
        try await bench.refused("stop", which, code: "nothingToStop")
        XCTAssertEqual(bench.host.commands.rooms.count, 1)
        XCTAssertEqual(bench.host.commands.rooms.first?.budget.limit, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.project.appendingPathComponent(".git").path))
    }

    // MARK: Working

    func testARoomRunsPausesStopsAndEnds() async throws {
        bench = try await CommandBench()
        try await bench.makeProject()
        let id = try await bench.startRoom(), which = ["room": id.uuidString]
        try await bench.wait("running") { bench.object("controls")["canPause"] as? Bool == true && bench.object("controls")["isStarting"] as? Bool == false }
        let room = bench.object("room")
        XCTAssertEqual(room["status"] as? String, "running")
        XCTAssertEqual(room["used"] as? Int, 1)
        XCTAssertTrue((room["branch"] as? String ?? "").hasPrefix("command-room/"))
        XCTAssertEqual(bench.object("controls")["canStop"] as? Bool, true)
        XCTAssertEqual(bench.object("controls")["canStart"] as? Bool, false)
        XCTAssertEqual((bench.value("people") as? [[String: Any]])?.map { $0["id"] as? String }, ["Claude Code", "Codex"])
        XCTAssertEqual(bench.list("log").first?["kind"] as? String, "system")

        try await bench.refused("start", which, code: "alreadyRunning")
        try await bench.refused("send", ["room": id.uuidString, "text": " \n "], code: "nothingToSay")
        try await bench.call("commandRooms.send", ["room": id.uuidString, "text": "先整理菜單。"])
        try await bench.wait("own words") { bench.list("log").contains { $0["kind"] as? String == "owner" && $0["body"] as? String == "先整理菜單。" } }
        bench.commanders[0].endTurn("了解。")
        try await bench.wait("answer") { bench.list("log").contains { $0["kind"] as? String == "commander" && $0["author"] as? String == "Claude Code" } }

        try await bench.call("commandRooms.setBudget", ["room": id.uuidString, "limit": 40])
        try await bench.wait("budget") { bench.object("room")["limit"] as? Int == 40 }
        try await bench.refused("setBudget", ["room": id.uuidString, "limit": -3], code: "notChanged")

        try await bench.call("commandRooms.pause", which)
        try await bench.wait("paused") { bench.object("room")["status"] as? String == "paused" }
        try await bench.refused("pause", which, code: "notRunning")
        try await bench.call("commandRooms.start", which)
        XCTAssertEqual(bench.host.commands.room(id)?.status, .running)
        XCTAssertEqual(bench.commanders.count, 1, "the conversation was still there")

        try await bench.call("commandRooms.stop", which)
        try await bench.wait("stopped") { bench.object("controls")["canStop"] as? Bool == false && bench.object("controls")["canStart"] as? Bool == true }
        try await bench.refused("stop", which, code: "nothingToStop")

        try await bench.call("commandRooms.end", which)
        try await bench.wait("ended") { bench.object("room")["hasEnded"] as? Bool == true }
        for (name, with) in [("start", which), ("pause", which), ("end", which), ("send", ["room": id.uuidString, "text": "還在嗎"])] {
            try await bench.refused(name, with, code: "ended")
        }
        try await bench.refused("setBudget", ["room": id.uuidString, "limit": 50], code: "ended")
        try await bench.refused("start", ["room": UUID().uuidString], code: "noSuchRoom")
    }

    func testAStartThatFailsSaysWhyAndTheRoomKeepsTheReasonUntilItIsDismissed() async throws {
        bench = try await CommandBench(tool: { nil })
        try await bench.makeProject()
        let made = try await bench.call("commandRooms.create", ["title": "t", "goal": "g", "folder": bench.project.path, "commander": "Claude Code", "members": ["Codex"], "budget": 5])
        let id = try XCTUnwrap(UUID(uuidString: made["room"] as? String ?? ""))
        try await bench.open(id)
        let why = try await bench.refused("start", ["room": id.uuidString], code: "shownInRoom")
        XCTAssertTrue(why.contains("airoom-command"), why)
        try await bench.wait("reason") { bench.value("error") as? String == why }
        try await bench.call("commandRooms.clearError")
        try await bench.wait("dismissed") { bench.value("error") == nil }
    }

    func testAUsedUpBudgetIsAnsweredOnlyWithMoreOfIt() async throws {
        bench = try await CommandBench()
        try await bench.makeProject()
        let id = try await bench.startRoom(budget: 1)
        bench.commanders[0].endTurn("好。")
        try await bench.wait("answer") { bench.list("log").contains { $0["kind"] as? String == "commander" } }
        try await bench.call("commandRooms.send", ["room": id.uuidString, "text": "再來"])
        try await bench.wait("card") { bench.list("approvals").first?["kind"] as? String == "budget" }
        let card = bench.list("approvals")[0]
        XCTAssertEqual(card["title"] as? String, "預算用完了")
        try await bench.wait("counted") { bench.list("rooms", in: "command-rooms").first?["approvals"] as? Int == 1 }
        func answer(_ more: [String: Any]) -> [String: Any] {
            ["room": id.uuidString, "approval": card["id"]!, "content": card["content"]!, "approve": true].merging(more) { _, new in new }
        }
        try await bench.refused("decide", answer([:]), code: "budgetTooLow")
        try await bench.refused("decide", answer(["budgetLimit": 1]), code: "budgetTooLow")
        try await bench.refused("decide", answer(["budgetLimit": 21, "content": "{}"]), code: "approvalChanged")
        try await bench.refused("decide", answer(["budgetLimit": 21, "approval": UUID().uuidString]), code: "alreadyDecided")
        XCTAssertEqual(bench.host.commands.room(id)?.budget.limit, 1)
        try await bench.call("commandRooms.decide", answer(["budgetLimit": 21]))
        XCTAssertEqual(bench.host.commands.room(id)?.budget.limit, 21)
        try await bench.wait("goes on") { bench.object("room")["status"] as? String == "running" && bench.list("approvals").isEmpty }
        XCTAssertEqual(bench.list("decided").first?["decision"] as? String, "approved")
        try await bench.refused("decide", answer(["budgetLimit": 21]), code: "alreadyDecided")
    }

    func testTheLogFollowsTheLanguageAndTheTask() async throws {
        bench = try await CommandBench()
        var room = CommandRoom(title: "指揮室", goal: "g", folder: "C:/x", branch: "command-room/a", commander: .claude, members: [.codex], status: .paused)
        let task = CommandTask(member: .codex, instruction: "i", status: .failed, result: "r")
        room.tasks = [task]
        room.entries = [CommandEntry(kind: .system, body: CommandLogText.paused.text(english: false)), CommandEntry(kind: .owner, body: "已暫停"),
                        CommandEntry(kind: .taskResult, author: .codex, body: "b", taskID: task.id)]
        bench.host.state.archive.commandRooms.rooms = [room]
        try await bench.open(room.id)
        XCTAssertEqual(bench.list("log").map { $0["body"] as? String }, [CommandLogText.paused.text(english: false), "已暫停", "b"])
        XCTAssertEqual(bench.list("log").last?["taskStatus"] as? String, "failed")
        bench.host.state.archive.settings.language = .english
        try await bench.wait("english") { bench.list("log").first?["body"] as? String == CommandLogText.paused.text(english: true) }
        XCTAssertEqual(bench.list("log")[1]["body"] as? String, "已暫停", "what someone wrote stays")
        XCTAssertEqual(bench.object("room")["title"] as? String, "Command room")
        bench.host.state.archive.commandRooms.rooms[0].tasks[0].status = .done
        try await bench.wait("status") { bench.list("log").last?["taskStatus"] as? String == "done" }
    }

    #if os(Windows)
    func testClaimAloneUpdatesHeldFilesWithoutSavingOrChangingTheTranscript() async throws {
        bench = try await CommandBench()
        try await bench.makeProject()
        let id = try await bench.startRoom()
        let commander = try bench.commanders[0].toolServer()
        let reply = try await bench.tool("dispatch", ["member": "Codex", "instruction": "核對首頁", "files": ["index.html"]],
                                         of: commander, as: .command)
        XCTAssertFalse(reply.hasPrefix("ERROR"), reply)
        try await bench.wait("worker started") {
            !bench.runner.calls.isEmpty && bench.list("tasks").first?["status"] as? String == "running"
        }
        let tools = try XCTUnwrap(bench.runner.calls.last?.options.worker?.tools)
        let hub = bench.host.commands
        let before = try XCTUnwrap(hub.room(id)), task = try XCTUnwrap(before.tasks.first)
        XCTAssertEqual(hub.heldFiles(id, task: task.id), [])
        var reports = 0
        let listen = hub.onChange
        hub.onChange = { reports += 1; listen?() }
        defer { hub.onChange = listen }
        for _ in 0..<2 {
            let claim = try await bench.tool("claim_files", ["paths": ["index.html"]], of: tools, as: .worktree)
            XCTAssertFalse(claim.hasPrefix("ERROR"), claim)
            XCTAssertEqual(hub.heldFiles(id, task: task.id), ["index.html"])
            XCTAssertEqual(hub.room(id), before)
            XCTAssertEqual(reports, 1, "One notification when the hold changes. Repeated claims are silent.")
        }
        if reports != 0 {
            try await bench.wait("claim without an unrelated command") {
                bench.list("tasks").first?["held"] as? [String] == ["index.html"]
            }
        }
        XCTAssertEqual(bench.list("tasks").first?["held"] as? [String], ["index.html"])
    }
    #endif

    // MARK: Risky commits

    /// A member that has deleted a file and asked to commit that. Returns the member's tools.
    private func askToDelete(in id: UUID) async throws -> (MCPServerLaunch, URL) {
        let command = try bench.commanders[0].toolServer(), before = bench.runner.calls.count
        let reply = try await bench.tool("dispatch", ["member": "Codex", "instruction": "清掉舊頁面", "files": ["old/menu-2019.html"]], of: command, as: .command)
        XCTAssertFalse(reply.hasPrefix("ERROR"), reply)
        try await bench.wait("member") { bench.runner.calls.count > before }
        let tools = try XCTUnwrap(bench.runner.calls.last?.options.worker?.tools)
        let work = try XCTUnwrap(bench.host.commands.room(id).flatMap { RoomWorkspace(room: $0, dataFolder: bench.data) }?.work)
        let claimed = try await bench.tool("claim_files", ["paths": ["old/menu-2019.html"]], of: tools, as: .worktree)
        XCTAssertFalse(claimed.hasPrefix("ERROR"), claimed)
        #if !os(Windows)
        // Clients without live claim notifications refresh on the next event.
        try await bench.call("commandRooms.clearError")
        #endif
        try await bench.wait("lock") { bench.list("tasks").first?["held"] as? [String] == ["old/menu-2019.html"] }
        try FileManager.default.removeItem(at: work.appendingPathComponent("old/menu-2019.html"))
        _ = try await bench.tool("commit", ["path": "old/menu-2019.html", "message": "刪掉沒有任何頁面連到的舊菜單。"], of: tools, as: .worktree)
        try await bench.wait("card") { bench.list("approvals").first?["kind"] as? String == "commit" }
        return (tools, work)
    }

    func testADeletionWaitsForTheOwnerAndAnAnswerToSomethingElseIsRefused() async throws {
        bench = try await CommandBench()
        try await bench.makeProject()
        let id = try await bench.startRoom()
        let (_, work) = try await askToDelete(in: id)
        let card = bench.list("approvals")[0]
        XCTAssertEqual(card["title"] as? String, "刪除並提交 old/menu-2019.html")
        XCTAssertEqual(card["reason"] as? String, "這筆改動會刪除檔案。")
        XCTAssertEqual(card["message"] as? String, "刪掉沒有任何頁面連到的舊菜單。")
        XCTAssertEqual(card["member"] as? String, "Codex")
        XCTAssertEqual(bench.list("tasks").first?["status"] as? String, "running")
        let answer: [String: Any] = ["room": id.uuidString, "approval": card["id"]!, "content": card["content"]!, "approve": true]
        let head = bench.host.commands.room(id)?.head
        try await bench.refused("decide", answer.merging(["content": (card["content"] as! String).replacingOccurrences(of: "2019", with: "2020")]) { _, new in new }, code: "approvalChanged")

        // The file came back after the card was made: the core compares, nothing is committed.
        try bench.write("又寫回來了\n", "old/menu-2019.html", in: work)
        let why = try await bench.refused("decide", answer, code: "notDecided")
        XCTAssertTrue(why.contains("失效"), why)
        XCTAssertEqual(bench.host.commands.room(id)?.head, head)
        try await bench.wait("history") { bench.list("decided").first?["decision"] as? String == "expired" }
    }

    func testRepliesAreMatchedByIDAndBufferedBeforeTheWait() async throws {
        let client = HostClientDouble()
        let first = client.observeReply(16)
        let second = client.observeReply(17)
        let missing = client.observeReply(18)
        try client.take(Data(#"{"id":17,"ok":{}}"#.utf8))
        let between = ContinuousClock.now
        try client.take(Data(#"{"view":"command-room"}"#.utf8))
        try client.take(Data(#"{"id":16,"ok":{}}"#.utf8))
        // End every stream before reading it, even if the reply was lost.
        for id in 16...18 { client.finishObservingReply(id) }
        var a = first.makeAsyncIterator(), b = second.makeAsyncIterator(), c = missing.makeAsyncIterator()
        let rejected = await a.next(), approved = await b.next(), absent = await c.next()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(rejected), between)
        XCTAssertLessThanOrEqual(try XCTUnwrap(approved), between)
        XCTAssertNil(absent)

        // Even if both timestamps share a clock tick, a reply cannot wake a different caller.
        let single = HostClientDouble()
        var waiting = single.observeReply(16).makeAsyncIterator()
        var matched = single.observeReply(17).makeAsyncIterator()
        try single.take(Data(#"{"id":17,"ok":{}}"#.utf8))
        single.finishObservingReply(16)
        single.finishObservingReply(17)
        let unexpected = await waiting.next(), expected = await matched.next()
        XCTAssertNil(unexpected)
        XCTAssertNotNil(expected)
    }

    func testAnApprovedDeletionIsCommittedAndARejectedOneStays() async throws {
        bench = try await CommandBench()
        try await bench.makeProject()
        let id = try await bench.startRoom()
        let (tools, _) = try await askToDelete(in: id)
        let room = try XCTUnwrap(bench.host.commands.room(id))
        let storage = bench.data.appendingPathComponent("command-rooms", isDirectory: true)
        let workspace = try XCTUnwrap(RoomWorkspace(room: room, dataFolder: storage))
        let tree = CommandWorktree()
        let original = try await tree.head(of: workspace)
        var card = bench.list("approvals")[0]
        try await bench.call("commandRooms.decide", ["room": id.uuidString, "approval": card["id"]!, "content": card["content"]!, "approve": false])
        try await bench.wait("rejected") { bench.list("decided").first?["decision"] as? String == "rejected" }
        XCTAssertEqual(bench.host.commands.room(id)?.tasks.first?.commits, [])
        let rejected = try await tree.head(of: workspace)
        let remaining = try await tree.changes(in: workspace)
        XCTAssertEqual(rejected, original)
        XCTAssertEqual(remaining.map(\.path), ["old/menu-2019.html"])

        let claim = try await bench.tool("claim_files", ["paths": ["old/menu-2019.html"]], of: tools, as: .worktree)
        XCTAssertFalse(claim.hasPrefix("ERROR"), claim)
        _ = try await bench.tool("commit", ["path": "old/menu-2019.html", "message": "真的沒人用。"], of: tools, as: .worktree)
        try await bench.wait("second card") { bench.list("approvals").first?["message"] as? String == "真的沒人用。" }
        card = bench.list("approvals")[0]
        try await bench.call("commandRooms.decide", ["room": id.uuidString, "approval": card["id"]!, "content": card["content"]!, "approve": true])
        try await bench.wait("commit") { (bench.list("tasks").first?["commits"] as? [String])?.first?.count == 7 }
        XCTAssertEqual(bench.list("decided").map { $0["decision"] as? String }, ["approved", "rejected"])
        let committed = try await tree.head(of: workspace)
        XCTAssertNotEqual(committed, original)
        XCTAssertEqual(bench.host.commands.room(id)?.head, committed)
        let changes = try await tree.changes(in: workspace)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.work.appendingPathComponent("old/menu-2019.html").path))
        XCTAssertEqual(try String(contentsOf: bench.project.appendingPathComponent("old/menu-2019.html"), encoding: .utf8), "舊菜單\n")
        bench.runner.answer(.success(CLIRunResult(text: "清好了。")))
        try await bench.wait("report") { bench.list("log").contains { $0["taskStatus"] as? String == "done" } }
        XCTAssertEqual(bench.list("tasks").first?["result"] as? String, "清好了。")
    }

    // MARK: Handing back

    /// A room with one commit whose commander reports the goal reached.
    private func finishedRoom() async throws -> UUID {
        try await bench.makeProject()
        let id = try await bench.startRoom()
        _ = try await askToDelete(in: id)
        let card = bench.list("approvals")[0]
        try await bench.call("commandRooms.decide", ["room": id.uuidString, "approval": card["id"]!, "content": card["content"]!, "approve": true])
        bench.runner.answer(.success(CLIRunResult(text: "清好了。")))
        try await bench.wait("done") { bench.list("tasks").first?["status"] as? String == "done" }
        _ = try await bench.tool("report", ["summary": "都清好了。", "done": true], of: bench.commanders[0].toolServer(), as: .command)
        try await bench.wait("hand-back card") { bench.list("approvals").first?["kind"] as? String == "handBack" }
        return id
    }

    func testABranchGoesBackOnlyAsItWasSeen() async throws {
        bench = try await CommandBench()
        let id = try await finishedRoom(), which = ["room": id.uuidString]
        let card = bench.list("approvals")[0]
        try await bench.refused("decide", ["room": id.uuidString, "approval": card["id"]!, "content": card["content"]!, "approve": true], code: "needsReview")
        func answer(_ number: Int, _ more: [String: Any] = [:]) -> [String: Any] {
            ["room": id.uuidString, "number": number, "push": false, "openPullRequest": false, "title": "t", "body": "b"].merging(more) { _, new in new }
        }
        try await bench.refused("deliver", answer(1), code: "reviewChanged")
        try await bench.refused("closeReview", which, code: "reviewChanged")
        try await bench.call("commandRooms.review", which)
        try await bench.wait("plan") { bench.object("review")["plan"] is [String: Any] }
        let review = bench.object("review"), plan = try XCTUnwrap(review["plan"] as? [String: Any]), first = try XCTUnwrap(review["number"] as? Int)
        XCTAssertEqual(plan["files"] as? [String], ["old/menu-2019.html"])
        XCTAssertEqual((plan["commits"] as? [[String: Any]])?.first?["member"] as? String, "Codex")
        XCTAssertEqual(plan["canPush"] as? Bool, false)
        XCTAssertEqual(review["title"] as? String, "整理舊頁面")
        XCTAssertTrue((review["body"] as? String ?? "").contains("把沒人用的舊頁面清掉。"))
        try await bench.refused("deliver", answer(first, ["push": true]), code: "noRemote")
        try await bench.refused("deliver", answer(first, ["openPullRequest": true]), code: "noPullRequest")

        // Something appears in the worktree after the owner looked.
        let work = try XCTUnwrap(bench.host.commands.room(id).flatMap { RoomWorkspace(room: $0, dataFolder: bench.data) }?.work)
        try bench.write("忘了提交\n", "notes.txt", in: work)
        let answered = try await bench.call("commandRooms.deliver", answer(first))
        XCTAssertEqual(answered["isDelivered"] as? Bool, false)
        XCTAssertNil(bench.host.commands.room(id)?.delivery, "nothing went out")
        try await bench.wait("changes") { (bench.object("review")["changes"] as? String)?.contains("WIP 區的本機檔案狀態已變更。") == true }
        try await bench.refused("deliver", answer(first), code: "reviewChanged")
        let second = try XCTUnwrap(bench.object("review")["number"] as? Int)
        XCTAssertGreaterThan(second, first)

        let done = try await bench.call("commandRooms.deliver", answer(second))
        XCTAssertEqual(done["isDelivered"] as? Bool, true)
        try await bench.wait("delivered") { bench.object("delivery")["branch"] is String && bench.value("review") == nil }
        XCTAssertEqual(bench.object("room")["status"] as? String, "finished")
        XCTAssertEqual(bench.object("delivery")["isRetired"] as? Bool, false, "the uncommitted file keeps the worktree")
        XCTAssertTrue(try bench.git("branch", "--list", "command-room/*").contains("command-room/"))
        XCTAssertEqual(bench.list("decided").first?["decision"] as? String, "approved")
    }

    #if os(Windows)
    func testProductionRetirementWithALongTrackedFileDoesNotOfferGitOnlyCleanup() async throws {
        // No injected moveAside. On Windows the production destination is
        // app-managed, so both private roots stay inside the test fixture.
        bench = try await CommandBench(useSystemTrash: true)
        let name = String(repeating: "k", count: 244 - bench.project.path.utf16.count)
        try bench.write("Keep my work", name)
        let id = try await finishedRoom()
        let room = try XCTUnwrap(bench.host.commands.room(id))
        let data = bench.data.appendingPathComponent("command-rooms", isDirectory: true)
        let workspace = try XCTUnwrap(RoomWorkspace(room: room, dataFolder: data))
        XCTAssertGreaterThanOrEqual(workspace.work.appendingPathComponent(name).path.utf16.count, 260)
        try await bench.call("commandRooms.review", ["room": id.uuidString])
        try await bench.wait("review ready") { bench.object("review")["plan"] is [String: Any] }
        let number = try XCTUnwrap(bench.object("review")["number"] as? Int)
        try await bench.call("commandRooms.deliver", ["room": id.uuidString, "number": number,
                                                       "push": false, "openPullRequest": false, "title": "", "body": ""])
        try await bench.wait("both private folders retired") { bench.object("delivery")["isRetired"] as? Bool == true }
        XCTAssertEqual(bench.object("controls")["cleanupOnly"] as? Bool, false)
        XCTAssertEqual(bench.object("delivery")["isPushed"] as? Bool, false)
        let bin = WorkspaceRecycleCatalog(root: bench.data)
        let items = try bin.contents()
        XCTAssertEqual(Set(items.map(\.original.path)), Set([workspace.work.path, workspace.gitDirectory.path]))
        for item in items {
            XCTAssertFalse(FileManager.default.fileExists(atPath: item.original.path))
            try bin.restore(item.id)
        }
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(workspace.work.appendingPathComponent(name)).data, Data("Keep my work".utf8))
        XCTAssertEqual(try String(contentsOf: bench.project.appendingPathComponent(name), encoding: .utf8), "Keep my work")
        XCTAssertTrue(try bin.contents().isEmpty)
    }

    func testGitOnlyReviewAfterManualMoveRequiresANewExplicitAnswer() async throws {
        bench = try await CommandBench()
        // CommandBench's default moveAside injects the #487 shell check.
        // Reproduce its refusal to verify explicit consent on that old path.
        let name = String(repeating: "k", count: 244 - bench.project.path.utf16.count)
        try bench.write("Keep my work", name)
        let id = try await finishedRoom(), which = ["room": id.uuidString]
        let room = try XCTUnwrap(bench.host.commands.room(id))
        let work = try XCTUnwrap(RoomWorkspace(room: room, dataFolder: bench.data)).work
        XCTAssertGreaterThanOrEqual(work.appendingPathComponent(name).path.utf16.count, 260)
        func review(_ gitOnly: Bool) async throws -> [String: Any] {
            try await bench.call("commandRooms.review", which)
            try await bench.wait("review ready") { (bench.object("review")["plan"] as? [String: Any])?["gitDataOnly"] as? Bool == gitOnly }
            return ["room": id.uuidString, "number": try XCTUnwrap(bench.object("review")["number"] as? Int),
                    "push": false, "openPullRequest": false, "title": "", "body": ""]
        }
        let first = try await review(false)
        try await bench.call("commandRooms.deliver", first)
        try await bench.wait("handed back locally") { bench.object("controls")["cleanupOnly"] as? Bool == true }
        let kept = bench.root.appendingPathComponent("kept", isDirectory: true)
        try FileManager.default.moveItem(at: work, to: kept)
        var answer = try await review(true)
        let plan = try XCTUnwrap(bench.object("review")["plan"] as? [String: Any])
        XCTAssertEqual(plan["cleanupOnly"] as? Bool, true)
        XCTAssertEqual(plan["canPush"] as? Bool, false)
        try await bench.refused("deliver", first, code: "reviewChanged")
        try await bench.refused("deliver", answer, code: "reviewChanged")
        answer["gitDataOnly"] = true
        let done = try await bench.call("commandRooms.deliver", answer)
        XCTAssertEqual(done["isDelivered"] as? Bool, true)
        try await bench.wait("finished cleanup") { bench.object("delivery")["isRetired"] as? Bool == true }
        XCTAssertEqual(bench.object("delivery")["isPushed"] as? Bool, false)
        XCTAssertEqual(try String(contentsOf: kept.appendingPathComponent(name), encoding: .utf8), "Keep my work")
    }

    func testRecycleRetryFromTheRoomCannotPushOrOpenAnotherPR() async throws {
        bench = try await CommandBench(useSystemTrash: true)
        let id = try await finishedRoom(), which = ["room": id.uuidString]
        let room = try XCTUnwrap(bench.host.commands.room(id))
        let work = try XCTUnwrap(RoomWorkspace(room: room, dataFolder: bench.data)).work
        // This checkout and its local bare remote are the test's. Lock the
        // existing .git link for deletion, leaving Git able to read it.
        let close = try WindowsRecyclePageTests.hold(work.appendingPathComponent(".git"))
        defer { close() }
        try bench.git("init", "--bare", "-q", bench.root.appendingPathComponent("origin.git").path)
        try bench.git("remote", "add", "origin", bench.root.appendingPathComponent("origin.git").path)
        func answer(_ push: Bool, pr: Bool = false) throws -> [String: Any] {
            ["room": id.uuidString, "number": try XCTUnwrap(bench.object("review")["number"] as? Int),
             "push": push, "openPullRequest": pr, "title": "", "body": ""]
        }
        try await bench.call("commandRooms.review", which)
        try await bench.wait("can push") { (bench.object("review")["plan"] as? [String: Any])?["canPush"] as? Bool == true }
        try await bench.call("commandRooms.deliver", answer(true))
        try await bench.wait("cleanup available") { bench.object("controls")["cleanupOnly"] as? Bool == true }
        XCTAssertEqual(bench.object("controls")["canDeliver"] as? Bool, true)
        XCTAssertEqual(bench.object("delivery")["isPushed"] as? Bool, true)
        XCTAssertEqual(bench.object("delivery")["isRetired"] as? Bool, false)
        let reason = try XCTUnwrap((bench.object("delivery")["problems"] as? [String])?.last)
        XCTAssertTrue(reason.contains(work.path.replacingOccurrences(of: "/", with: "\\")), reason)
        XCTAssertTrue(reason.contains("重試"), reason)
        try await bench.call("commandRooms.review", which)
        try await bench.wait("local only") { (bench.object("review")["plan"] as? [String: Any])?["cleanupOnly"] as? Bool == true }
        let plan = try XCTUnwrap(bench.object("review")["plan"] as? [String: Any])
        XCTAssertEqual(plan["canPush"] as? Bool, false)
        XCTAssertEqual(plan["canOpenPullRequest"] as? Bool, false)
        try await bench.refused("deliver", answer(true), code: "noRemote")
        try await bench.refused("deliver", answer(false, pr: true), code: "noPullRequest")
        XCTAssertTrue(FileManager.default.fileExists(atPath: work.path))
    }
    #endif

    /// A delivery that has come to its push, where `gate` holds it.
    private func deliver(through gate: GatedPush) async throws -> (room: UUID, call: CommandBench.Request) {
        bench = try await CommandBench(delivery: CommandRoomDelivery(worktree: CommandWorktree(git: gate), git: gate,
                                                                     pullRequests: NoPullRequests(isAvailable: false)))
        let id = try await finishedRoom()
        try bench.git("init", "--bare", "-q", bench.root.appendingPathComponent("origin.git").path)
        try bench.git("remote", "add", "origin", bench.root.appendingPathComponent("origin.git").path)
        try await bench.call("commandRooms.review", ["room": id.uuidString])
        try await bench.wait("plan") { (bench.object("review")["plan"] as? [String: Any])?["canPush"] as? Bool == true }
        let call = try bench.ask("commandRooms.deliver", ["room": id.uuidString, "number": bench.object("review")["number"]!, "push": true,
                                                          "openPullRequest": false, "title": "", "body": ""])
        // Git has several steps to take before it pushes. Each may use the whole wait.
        while !gate.isWaiting {
            let steps = gate.steps
            try await bench.wait("push, or any step after git \(steps.last ?? [])") { gate.isWaiting || gate.steps.count > steps.count }
        }
        return (id, call)
    }

    func testStoppingADeliveryIsPossibleAndClosingItIsNot() async throws {
        let gate = GatedPush()
        defer {
            if let failure = gate.failure { XCTFail(failure) }
            gate.open()
        }
        let (id, call) = try await deliver(through: gate), which = ["room": id.uuidString]
        try await bench.wait("delivering") { bench.object("review")["isDelivering"] as? Bool == true }
        XCTAssertEqual(bench.object("controls")["canStop"] as? Bool, true)
        try await bench.refused("closeReview", which, code: "busy")
        try await bench.refused("review", which, code: "busy")
        try await bench.refused("send", ["room": id.uuidString, "text": "等等"], code: "busy")
        try await bench.refused("end", which, code: "busy")
        try await bench.call("commandRooms.stop", which)
        gate.open()
        _ = try await bench.answer(call, since: .now)
        try await bench.wait("outcome") { bench.object("delivery")["problems"] is [String] }
        XCTAssertEqual(bench.object("delivery")["isPushed"] as? Bool, true)
        XCTAssertEqual(bench.object("delivery")["problems"] as? [String], [CommandLogText.deliveryStopped.text(english: false)])
    }

    /// The gate of the test above holds a thread. Left alone, it has to give up, and must not let the push through.
    func testAGateThatNobodyOpensGivesUpWithoutPushing() async throws {
        let gate = GatedPush(limit: 0.2)
        let (_, call) = try await deliver(through: gate)
        _ = try await bench.answer(call, since: .now)
        try await bench.wait("outcome") { bench.object("delivery")["problems"] is [String] }
        XCTAssertEqual(bench.object("delivery")["isPushed"] as? Bool, false)
        XCTAssertEqual(try GitProcessRunner().run(["ls-remote", "origin"], in: bench.project, input: nil).output, "")
        let failure = try XCTUnwrap(gate.failure)
        XCTAssertTrue(failure.contains("\"push\", \"origin\""), failure)
        XCTAssertThrowsError(try gate.run(["status"], in: bench.project, input: nil, environment: [:]), "Nothing runs after that.")
    }

    func testARoomWithNothingToHandBackSaysSo() async throws {
        bench = try await CommandBench()
        try await bench.makeProject()
        let id = try await bench.startRoom(), which = ["room": id.uuidString]
        try await bench.call("commandRooms.review", which)
        try await bench.wait("plan") { bench.object("review")["plan"] is [String: Any] }
        try await bench.refused("deliver", ["room": id.uuidString, "number": bench.object("review")["number"]!, "push": false, "openPullRequest": false, "title": "", "body": ""], code: "nothingToDeliver")
        try await bench.call("commandRooms.closeReview", which)
        try await bench.wait("closed") { bench.value("review") == nil }

        // "Not now": the room goes on and nothing was handed back.
        _ = try await bench.tool("report", ["summary": "好了。", "done": true], of: bench.commanders[0].toolServer(), as: .command)
        try await bench.wait("card") { bench.list("approvals").first?["kind"] as? String == "handBack" }
        let card = bench.list("approvals")[0]
        try await bench.call("commandRooms.decide", ["room": id.uuidString, "approval": card["id"]!, "content": card["content"]!, "approve": false])
        try await bench.wait("not now") { bench.list("approvals").isEmpty && bench.list("decided").first?["decision"] as? String == "rejected" }
        XCTAssertEqual(bench.object("room")["status"] as? String, "running")
        XCTAssertNil(bench.host.commands.room(id)?.delivery)
    }

    func testARoomBecomesAProjectOnce() async throws {
        bench = try await CommandBench()
        try await bench.makeProject()
        let id = try await bench.startRoom(), which = ["room": id.uuidString]
        try await bench.wait("offered") { bench.object("controls")["canUpgrade"] as? Bool == true }
        let project = try await bench.call("commandRooms.upgrade", which)["project"] as? String
        XCTAssertEqual(project, bench.host.archive.projectFlows.first?.id.uuidString)
        try await bench.wait("record") { bench.object("room")["isUpgraded"] as? Bool == true }
        try await bench.refused("upgrade", which, code: "cannotUpgrade")
        try await bench.refused("review", which, code: "nothingToDeliver")
    }
}

/// Git that waits before it pushes, until the test opens it. The page has to be looked at meanwhile, so a thread is held.
/// The runner's own limit does not cover that, hence one here, as long as the runner's. After it no Git command runs
/// any more: the test has failed, and a push nobody let go must not happen.
private final class GatedPush: GitRunning, @unchecked Sendable {
    struct NeverOpened: LocalizedError { let errorDescription: String? }
    private let lock = NSLock(), gate = DispatchSemaphore(value: 0), limit: TimeInterval
    private var waits = false, taken: [[String]] = [], expired: String?

    init(limit: TimeInterval = 120) { self.limit = limit }

    var isWaiting: Bool { lock.withLock { waits } }
    var steps: [[String]] { lock.withLock { taken } }
    var failure: String? { lock.withLock { expired } }
    func open() { gate.signal() }
    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
        lock.withLock { taken.append(arguments) }
        if let failure { throw NeverOpened(errorDescription: failure) }
        if arguments.contains("push"), !arguments.contains("--push") {
            lock.withLock { waits = true }
            guard gate.wait(timeout: .now() + limit) == .success else {
                let failure = "The gate before the push was not opened within \(limit) s, last command: git \(arguments)"
                lock.withLock { expired = failure }
                throw NeverOpened(errorDescription: failure)
            }
            gate.signal()
        }
        return try GitProcessRunner().run(arguments, in: directory, input: input, environment: environment)
    }
}
