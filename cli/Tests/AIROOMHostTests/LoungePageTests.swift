import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// What the lounge sends, and what every call on it does or refuses.
@MainActor
final class LoungePageTests: XCTestCase {
    private var bench: RoomBench!
    override func tearDown() async throws { bench?.close() }
    /// The members by the ids the client knows them by.
    private let claude: String = MemberID.claude.rawValue, codex: String = MemberID.codex.rawValue

    private static let room = SampleTestCase.id(1), other = SampleTestCase.id(2)
    private var here: [String: Any] { ["room": Self.room.uuidString] }
    private var phase: String? { bench.object("room")["phase"] as? String }
    private var text: String? { bench.object("draft")["text"] as? String }

    /// Two topics; the first is in front.
    private func open(_ change: @escaping (inout TeamRoom) -> Void = { _ in }, state edit: @escaping (inout SavedState) -> Void = { _ in }) async throws {
        var state = SampleTestCase.empty(), room = TeamRoom(id: Self.room, title: "早上的茶歇", participants: [.claude, .codex])
        change(&room)
        state.rooms = [room, TeamRoom(id: Self.other, title: "菜單", participants: [.claude])]
        edit(&state)
        bench = try await RoomBench("lounge", state: state)
    }
    private func type(_ text: String, edit: Int = 1) async throws { try await bench.call("lounge.draft", here.merging(["text": text, "edit": edit]) { $1 }) }
    private func with(_ more: [String: Any]) -> [String: Any] { here.merging(more) { $1 } }
    private func answer(_ text: String, images: [GeneratedImagePayload] = []) { bench.runner.answer(.success(CLIRunResult(text: text, images: images))) }
    /// Stops the round that is going on. The page also said "not running" before the round began,
    /// so without its start having been seen, that would pass for the end.
    private func stop() async throws {
        try await bench.wait("started") { bench.value("isRunning") as? Bool == true }
        try await bench.call("lounge.stop")
    }
    private static func said(_ number: Int, _ agent: MemberID?, _ body: String, _ change: (inout RoomEntry) -> Void = { _ in }) -> RoomEntry {
        var entry = RoomEntry(id: SampleTestCase.id(number), speaker: agent == nil ? .user : .assistant, agent: agent,
                              displayName: agent == nil ? "你" : agent == .claude ? "Claude Code" : "Codex", body: body, createdAt: SampleTestCase.now)
        change(&entry)
        return entry
    }

    // MARK: What it shows

    func testEntriesReactionsQuestionsAndHands() async throws {
        try await open { room in
            room.entries = [
                Self.said(10, .codex, "👋") { $0.isReaction = true }, Self.said(11, nil, "今天要先做哪一件？"),
                RoomEntry(id: SampleTestCase.id(12), speaker: .system, displayName: "AIROOM", body: "成員們決定先聊到這裡。"),
                Self.said(13, .codex, "👍") { $0.isReaction = true }, Self.said(14, .claude, "先把驗收跑完") { $0.isMinutes = true },
                Self.said(15, .codex, "回覆到一半") { $0.delivery = .failed }
            ]
            room.lounge.style = .meeting
            room.lounge.phase = .awaitingHost
            room.lounge.hostPick = true
            room.lounge.meetingStartEntryID = SampleTestCase.id(11)
            room.lounge.reason = "有人舉手了，請點名誰補充。"
            room.lounge.hands = [self.codex: HandVote(want: 0, why: "沒有回答"), self.claude: HandVote(want: 2, why: "安裝測試要用哪台")]
            room.lounge.questions = (0..<5).map { LoungeQuestion(id: SampleTestCase.id(20 + $0), from: .claude, text: "問題 \($0)", entryID: SampleTestCase.id(14)) }
        } state: { $0.settings.language = .english }
        let entries = bench.list("entries")
        XCTAssertEqual(entries.map { $0["kind"] as? String }, ["reaction", "owner", "note", "member", "member"])
        XCTAssertEqual(entries[1]["name"] as? String, "You")
        XCTAssertEqual((entries[1]["reactions"] as? [[String: Any]])?.map { $0["emoji"] as? String }, ["👍"], "Past the app's own line, to the message.")
        XCTAssertEqual(entries[3]["isMinutes"] as? Bool, true)
        XCTAssertEqual(entries[4]["state"] as? String, "failed")
        let room = bench.object("room")
        XCTAssertEqual(room["phase"] as? String, "awaitingHost")
        XCTAssertEqual(room["hasMeeting"] as? Bool, true)
        XCTAssertNotEqual(room["reason"] as? String, "有人舉手了，請點名誰補充。", "The core's note in the owner's language.")
        XCTAssertEqual(bench.list("questions").map { $0["text"] as? String }, ["問題 1", "問題 2", "問題 3", "問題 4"])
        XCTAssertEqual(bench.list("hands").map { $0["agent"] as? String }, [claude, codex])
        XCTAssertEqual(bench.list("hands").map { $0["canAdd"] as? Bool }, [true, false])
        XCTAssertEqual(bench.list("hands")[0]["why"] as? String, "安裝測試要用哪台")
        XCTAssertEqual(bench.object("shared")["included"] as? Int, 4, "What failed and the app's own lines are not passed on.")
        XCTAssertEqual(bench.object("shared")["total"] as? Int, 6)
        XCTAssertEqual(bench.list("topics").count, 2)
        XCTAssertEqual(bench.list("members").filter { $0["isPresent"] as? Bool == true }.count, 2)
    }

    // MARK: Talking

    func testTalkingInterjectingStoppingAndGoingOn() async throws {
        try await open { $0.participants = [.claude] }
        try await type("  今天先做哪一件？ ", edit: 3)
        try await bench.wait("draft") { text == "  今天先做哪一件？ " }
        try await bench.call("lounge.send", here)
        let first = try await bench.asked(1)
        XCTAssertTrue(first.prompt.contains("今天先做哪一件？"))
        try await bench.wait("sent") { bench.value("isRunning") as? Bool == true && text == "" && bench.list("entries").count == 2 }
        XCTAssertEqual(bench.object("draft")["edit"] as? Int, 3, "The same count with another text: cleared here, not an echo.")
        XCTAssertEqual(bench.object("draft")["after"] as? String, bench.list("entries")[0]["id"] as? String)
        XCTAssertEqual(bench.list("entries")[1]["state"] as? String, "replying")
        let blocked: [(String, [String: Any])] = [
            ("open", ["room": Self.other.uuidString]), ("newTopic", ["carryOver": false]), ("clear", [:]), ("compress", [:]), ("resume", [:]),
            ("setStyle", ["style": "meeting"]), ("setPresent", ["agent": codex, "isPresent": true]), ("writeMinutes", ["agent": claude])
        ]
        for (name, more) in blocked { try await bench.refused("lounge." + name, with(more), code: "running") }
        // A chat takes another message while members talk.
        try await type("順便看一下封面", edit: 4)
        try await bench.call("lounge.send", here)
        try await bench.wait("interjected") { bench.list("entries").count == 3 }
        answer("先把驗收跑完")
        _ = try await bench.asked(2)
        try await bench.wait("answered") { bench.list("entries").contains { $0["body"] as? String == "先把驗收跑完" } }
        try await bench.call("lounge.stop")
        try await bench.wait("stopped") { bench.value("isRunning") as? Bool == false && phase == "paused" }
        XCTAssertEqual(bench.list("entries").last?["state"] as? String, "interrupted")
        try await bench.refused("lounge.stop", code: "notRunning")
        try await bench.call("lounge.resume", here)
        _ = try await bench.asked(3)
        answer(#"{"action":"pass"}"#)
        try await bench.wait("ended") { phase == "idle" && bench.value("isRunning") as? Bool == false }
        try await bench.refused("lounge.resume", here, code: "notPaused")
    }

    func testWhatCannotBeSentStaysInTheEditor() async throws {
        try await open()
        try await bench.refused("lounge.send", here, code: "nothingToSend")
        try await type(String(repeating: "字", count: 8_001))
        let words = try await bench.refused("lounge.send", here, code: "failed")
        XCTAssertTrue(words.contains("8,000"), words)
        try await bench.wait("kept") { text?.count == 8_001 }
        try await type("你好", edit: 2)
        bench.host.activity.liveActive = true
        try await bench.refused("lounge.send", here, code: "live")
        bench.host.activity.liveActive = false
        for agent in [claude, codex] { try await bench.call("lounge.setPresent", with(["agent": agent, "isPresent": false])) }
        try await bench.refused("lounge.send", here, code: "failed")  // The core says that nobody is there.
        try await bench.wait("still there") { text == "你好" }
        try await bench.refused("lounge.send", ["room": SampleTestCase.id(99).uuidString], code: "noSuchRoom")
        XCTAssertTrue(bench.runner.calls.isEmpty)
        bench.host.state.storageAvailable = false
        try await bench.refused("lounge.send", here, code: "closed")
        try await bench.refused("lounge.setStyle", with(["style": "meeting"]), code: "closed")
    }

    func testSuspendedAndMemoryOnlyLoungeRefuseWritingFiles() async throws {
        try await open()
        let file = bench.root.appendingPathComponent("test.md")
        try Data("original".utf8).write(to: file)
        bench.host.state.storageAvailable = false
        for memoryOnly in [false, true] {
            bench.host.state.memoryOnly = memoryOnly
            let expected = memoryOnly ? "notSaved" : "closed"
            try await bench.refused("lounge.setTarget", with(["agent": codex]), code: expected)
            try await bench.refused("lounge.export", with(["path": file.path]), code: expected)
            try await bench.refused("lounge.savePicture", ["picture": SampleTestCase.id(99).uuidString, "path": file.path], code: expected)
            XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
        }
    }

    func testAMessageForOneMember() async throws {
        try await open()
        try await type("你先說")
        try await bench.call("lounge.setTarget", with(["agent": codex]))
        try await bench.wait("chosen") { bench.object("draft")["target"] as? String == codex }
        try await bench.refused("lounge.setTarget", with(["agent": "glm"]), code: "noSuchMember")
        try await bench.call("lounge.send", here)
        let first = try await bench.asked(1)
        XCTAssertEqual(first.agent, .codex)
        try await stop()
        try await bench.wait("stopped") { bench.value("isRunning") as? Bool == false }
        XCTAssertEqual(bench.object("draft")["target"] as? String, codex, "The choice stays for the next message, as on the Mac.")
        try await bench.call("lounge.setPresent", with(["agent": codex, "isPresent": false]))
        try await bench.wait("gone") { bench.object("draft")["target"] is NSNull || bench.object("draft")["target"] == nil }
    }

    func testWhoIsPresentCanChangeOnlyOnceTheStoppedMemberHasQuit() async throws {
        try await open()
        bench.runner.quitsAtOnce = false
        defer { bench.runner.quit() }
        try await type("你先說")
        try await bench.call("lounge.send", here)
        _ = try await bench.asked(1)
        try await stop()
        try await bench.refused("lounge.setPresent", with(["agent": codex, "isPresent": false]), code: "running")
        XCTAssertEqual(bench.value("isRunning") as? Bool, true)
        bench.runner.quit()
        try await bench.wait("stopped") { bench.value("isRunning") as? Bool == false }
        try await bench.call("lounge.setPresent", with(["agent": codex, "isPresent": false]))
        try await bench.wait("gone") { bench.list("members").filter { $0["isPresent"] as? Bool == true }.count == 1 }
    }

    func testAnsweringAndSkippingAQuestion() async throws {
        try await open { room in
            room.participants = [.claude]
            room.entries = [Self.said(11, .claude, "封面要換嗎？")]
            room.lounge.questions = [LoungeQuestion(id: SampleTestCase.id(20), from: .claude, text: "封面要換嗎？", entryID: SampleTestCase.id(11)),
                                     LoungeQuestion(id: SampleTestCase.id(21), from: .claude, text: "菜單呢？", entryID: SampleTestCase.id(11))]
        }
        try await type("換")
        try await bench.call("lounge.answerQuestion", with(["question": SampleTestCase.id(20).uuidString]))
        try await bench.wait("answering") { bench.object("draft")["answering"] as? String == SampleTestCase.id(20).uuidString }
        XCTAssertEqual(text, "@Claude Code 換")
        try await bench.call("lounge.answerQuestion", with(["question": SampleTestCase.id(21).uuidString]))
        try await bench.wait("the other") { bench.object("draft")["answering"] as? String == SampleTestCase.id(21).uuidString }
        XCTAssertEqual(text, "@Claude Code 換", "Named once.")
        try await bench.call("lounge.skipQuestion", with(["question": SampleTestCase.id(21).uuidString]))
        try await bench.wait("skipped") { bench.list("questions").count == 1 && bench.object("draft")["answering"] as? String == nil }
        try await bench.refused("lounge.skipQuestion", with(["question": SampleTestCase.id(21).uuidString]), code: "answered")
        try await bench.refused("lounge.answerQuestion", with(["question": SampleTestCase.id(21).uuidString]), code: "answered")
        try await bench.call("lounge.answerQuestion", with(["question": SampleTestCase.id(20).uuidString]))
        try await bench.call("lounge.send", here)
        try await bench.wait("answered") { bench.list("questions").isEmpty && bench.list("entries").count == 3 }
        try await stop()
        try await bench.wait("stopped") { bench.value("isRunning") as? Bool == false }
    }

    // MARK: Topics

    func testTwoLoungeTopicsKeepSeparateUnsentTextAndRespondersUntilTheSessionEnds() async throws {
        try await open()
        try await type("舊話題 321", edit: 1)
        try await bench.call("lounge.setTarget", with(["agent": codex]))
        let other = ["room": Self.other.uuidString]
        try await bench.call("lounge.open", other)
        try await bench.wait("second") { bench.object("room")["id"] as? String == Self.other.uuidString }
        XCTAssertEqual(text, "")
        try await bench.call("lounge.draft", ["room": Self.other.uuidString, "text": "新話題 654", "edit": 2])
        try await bench.call("lounge.setTarget", ["room": Self.other.uuidString, "agent": claude])
        try await bench.wait("second words") { text == "新話題 654" }
        try await bench.call("lounge.open", here)
        try await bench.wait("first") { bench.object("room")["id"] as? String == Self.room.uuidString }
        XCTAssertEqual(text, "舊話題 321")
        XCTAssertEqual(bench.object("draft")["target"] as? String, codex)
        XCTAssertEqual(bench.object("draft")["edit"] as? Int, 2, "The client counts edits across topics.")
        try await type("第三次", edit: 3)
        try await bench.call("lounge.open", other)
        try await bench.wait("back") { bench.object("room")["id"] as? String == Self.other.uuidString }
        XCTAssertEqual(text, "新話題 654")
        XCTAssertEqual(bench.object("draft")["target"] as? String, claude)
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }

    func testTopicsAndTheSummaryBetweenThem() async throws {
        try await open { $0.entries = [Self.said(11, nil, "今天先做哪一件？"), Self.said(12, .claude, "驗收")] }
        try await type("還沒送出")
        try await bench.call("lounge.open", ["room": Self.room.uuidString])
        try await bench.wait("still in front") { text == "還沒送出" }
        try await bench.call("lounge.open", ["room": Self.other.uuidString])
        try await bench.wait("opened") { bench.object("room")["id"] as? String == Self.other.uuidString && text == "" }
        try await bench.refused("lounge.open", ["room": SampleTestCase.id(99).uuidString], code: "noSuchRoom")
        try await bench.call("lounge.open", here)
        try await bench.wait("back") { bench.object("room")["id"] as? String == Self.room.uuidString }
        // The previous topic is summed up for the new one.
        try await bench.call("lounge.newTopic", ["carryOver": true])
        _ = try await bench.asked(1)
        try await bench.wait("summing up") { (bench.value("activity") as? String)?.isEmpty == false && bench.list("topics").count == 3 }
        answer("摘要：先做驗收")
        try await bench.wait("carried") { bench.list("entries").map { $0["kind"] as? String } == ["note"] && bench.value("activity") == nil }
        XCTAssertEqual(bench.host.activeRoom?.carriedSummary, "摘要：先做驗收")
        try await bench.call("lounge.newTopic", ["carryOver": false])
        try await bench.wait("a blank one") { bench.list("topics").count == 4 && bench.list("entries").isEmpty }
        XCTAssertEqual(bench.runner.calls.count, 1)
    }

    func testCompressingClearingAndExporting() async throws {
        try await open { $0.entries = [Self.said(11, nil, "今天先做哪一件？"), Self.said(12, .claude, "驗收")] }
        try await bench.call("lounge.compress", here)
        _ = try await bench.asked(1)
        bench.runner.answer(.failure(NativeCLIError.cancelled))
        try await bench.wait("told") { bench.value("isRunning") as? Bool == false && !bench.notices.isEmpty }
        try await bench.call("lounge.compress", here)
        _ = try await bench.asked(2)
        answer("摘要")
        try await bench.wait("compressed") { bench.list("entries").last?["kind"] as? String == "note" && bench.value("isRunning") as? Bool == false }
        let file = bench.root.appendingPathComponent("聊天室.md")
        try await bench.call("lounge.export", with(["path": file.path]))
        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(written.hasPrefix("# 早上的茶歇") && written.contains("驗收") && written.contains("**你**"), written)
        try await bench.refused("lounge.export", with(["path": bench.root.appendingPathComponent("沒有/聊天室.md").path]), code: "failed")
        try await bench.call("lounge.clear", here)
        try await bench.wait("cleared") { bench.list("entries").isEmpty }
        try await bench.refused("lounge.compress", here, code: "nothingToSummarize")
    }

    // MARK: Meetings

    func testAMeetingWithHandsAndMinutes() async throws {
        try await open()
        try await bench.call("lounge.setStyle", with(["style": "meeting"]))
        try await bench.call("lounge.setOptions", with(["hostPick": true]))
        try await bench.wait("meeting") { bench.object("room")["style"] as? String == "meeting" && bench.object("room")["hostPick"] as? Bool == true }
        try await bench.refused("lounge.pickHand", with(["agent": NSNull()]), code: "notChoosing")
        try await type("發版前還缺什麼？")
        try await bench.call("lounge.send", here)
        _ = try await bench.asked(1)
        try await type("等一下", edit: 2)
        try await bench.refused("lounge.send", here, code: "failed")  // A meeting finishes its round first.
        answer("缺一次安裝測試")
        _ = try await bench.asked(2)
        answer("版本號還沒改")
        _ = try await bench.asked(3)
        try await bench.wait("raising") { phase == "raising" }
        answer(#"{"want":2,"why":"想補充用哪台機器"}"#)
        _ = try await bench.asked(4)
        answer(#"{"want":0,"why":""}"#)
        try await bench.wait("hands") { phase == "awaitingHost" && bench.value("isRunning") as? Bool == false && bench.list("hands").count == 2 }
        let raised = try XCTUnwrap(bench.list("hands").first { $0["canAdd"] as? Bool == true }?["agent"] as? String)
        try await bench.refused("lounge.pickHand", with(["agent": raised == claude ? codex : claude]), code: "notChoosing")
        try await bench.call("lounge.pickHand", with(["agent": raised]))
        let call1 = try await bench.asked(5)
        XCTAssertEqual(call1.agent.rawValue, raised)
        answer("用新電腦")
        // Whoever has not added anything yet is asked again.
        _ = try await bench.asked(6)
        answer(#"{"want":1,"why":"版本號"}"#)
        // The page may still show the choice before this one: wait until the other member can add something.
        try await bench.wait("again") {
            phase == "awaitingHost" && bench.value("isRunning") as? Bool == false
                && bench.list("hands").contains { $0["canAdd"] as? Bool == true && $0["agent"] as? String != raised }
        }
        try await bench.call("lounge.pickHand", with(["agent": NSNull()]))
        try await bench.wait("nobody") { phase == "waitingUser" && bench.list("hands").isEmpty }
        try await bench.refused("lounge.writeMinutes", with(["agent": "glm"]), code: "noMembers")
        try await bench.call("lounge.writeMinutes", with(["agent": claude]))
        let call2 = try await bench.asked(7)
        XCTAssertEqual(call2.agent, .claude)
        try await bench.wait("writing") { phase == "summarizing" }
        answer("**決定**\n- 補安裝測試")
        try await bench.wait("written") { bench.list("entries").last?["isMinutes"] as? Bool == true && bench.object("room")["hasMeeting"] as? Bool == false }
    }

    // MARK: Pictures

    func testDrawingWithReferences() async throws {
        try await open { $0.participants = [.codex] }
        try await type("一張夜裡的茶館")
        try await bench.wait("can") { bench.value("canDraw") as? Bool == true }
        let file = bench.root.appendingPathComponent("封面.png"), words = bench.root.appendingPathComponent("字.txt")
        try TestPicture.png().write(to: file)
        try Data("字".utf8).write(to: words)
        try await bench.refused("lounge.pickReference", ["file": words.path], code: "failed")
        try await bench.refused("lounge.pickReference", ["file": bench.root.appendingPathComponent("沒有.png").path], code: "failed")
        let pick = try await bench.call("lounge.pickReference", ["file": file.path])
        XCTAssertEqual(pick["bytes"] as? String, TestPicture.png().base64EncodedString())
        let reference = try XCTUnwrap((pick["picture"] as? [String: Any])?["id"] as? String)
        try await bench.refused("lounge.draw", with(["text": " ", "references": [reference]]), code: "badRequest")
        try await bench.refused("lounge.draw", with(["text": "字", "references": [SampleTestCase.id(99).uuidString]]), code: "noSuchPicture")
        try await bench.refused("lounge.draw", with(["text": "字", "references": Array(repeating: reference, count: 5)]), code: "tooManyReferences")
        try await bench.call("lounge.draw", with(["text": "一張夜裡的茶館，櫃檯亮著暖燈", "references": [reference]]))
        let drawing = try await bench.asked(1)
        XCTAssertTrue(drawing.options.imageGeneration)
        XCTAssertEqual(drawing.options.attachments.count, 1)
        try await bench.wait("drawing") { text == "" && bench.value("canDraw") as? Bool == false && bench.list("entries").count == 2 }
        XCTAssertEqual((bench.list("entries")[0]["pictures"] as? [[String: Any]])?.first?["id"] as? String, reference)
        try await bench.refused("lounge.draw", with(["text": "再一張", "references": [String]()]), code: "cannotDraw")
        answer("畫好了", images: [GeneratedImagePayload(itemID: "1", base64: TestPicture.png(24).base64EncodedString(), revisedPrompt: "a tea house at night")])
        try await bench.wait("drawn") { bench.value("isRunning") as? Bool == false }
        let drawn = try XCTUnwrap((bench.list("entries").last?["pictures"] as? [[String: Any]])?.first)
        XCTAssertEqual(drawn["prompt"] as? String, "a tea house at night")
        let copy = bench.root.appendingPathComponent("另存.png")
        try await bench.call("lounge.savePicture", ["picture": drawn["id"]!, "path": copy.path])
        XCTAssertEqual(try Data(contentsOf: copy), TestPicture.png(24))
        try await bench.refused("lounge.savePicture", ["picture": SampleTestCase.id(99).uuidString, "path": copy.path], code: "noSuchPicture")
        // Drawing again from a picture that is in the room already.
        try await bench.call("lounge.draw", with(["text": "再暗一點", "references": [drawn["id"]!]]))
        let call3 = try await bench.asked(2)
        XCTAssertEqual(call3.options.attachments.count, 1)
        try await bench.call("lounge.stop")
        try await bench.wait("stopped") { bench.value("isRunning") as? Bool == false && bench.list("entries").last?["state"] as? String == "interrupted" }
    }

    func testAPickedReferenceIsDropped() async throws {
        try await open()
        let file = bench.root.appendingPathComponent("封面.png")
        try TestPicture.png().write(to: file)
        var ids: [String] = []
        for _ in 0..<4 {
            let pick = try await bench.call("lounge.pickReference", ["file": file.path])
            ids.append(try XCTUnwrap((pick["picture"] as? [String: Any])?["id"] as? String))
        }
        try await bench.refused("lounge.pickReference", ["file": file.path], code: "tooManyReferences")
        try await bench.call("lounge.dropReference", ["picture": ids[0]])
        try await bench.refused("lounge.dropReference", ["picture": ids[0]], code: "noSuchPicture")
        try await bench.call("lounge.dropReferences")
        try await bench.refused("lounge.draw", with(["text": "字", "references": [ids[1]]]), code: "noSuchPicture")
    }

    func testTheWindowOpenedGreetsOncePerDay() async throws {
        try await open { $0.participants = [.claude] } state: {
            $0.dailyOpening = DailyOpeningSettings(enabled: true, roomID: Self.room, lastDay: "2026-12-01")
        }
        try await bench.call("lounge.windowOpened")
        let call4 = try await bench.asked(1)
        XCTAssertEqual(call4.agent, .claude)
        answer("早安")
        try await bench.wait("greeted") { bench.list("entries").contains { ($0["body"] as? String)?.contains("早安") == true } && bench.value("isRunning") as? Bool == false }
        try await bench.call("lounge.windowOpened")
        XCTAssertEqual(bench.runner.calls.count, 1)
    }
}
