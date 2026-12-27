#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// A third state besides suspended or memory-only: a writable session whose
/// very next save fails. No member may receive a message rejected here.
@MainActor
final class WindowsManualSendTests: XCTestCase {
    private let text = "確認下週菜單 🍵"

    private func lounge() async throws -> RoomBench {
        var sample = SampleTestCase.empty()
        let entry = RoomEntry(speaker: .assistant, agent: .claude, displayName: "Claude Code", body: "要改菜單嗎？")
        var room = TeamRoom(title: "試用", entries: [entry], participants: [.claude], lounge: LoungeState(style: .chat))
        room.lounge.questions = [LoungeQuestion(from: .claude, text: entry.body, entryID: entry.id)]
        sample.rooms = [room]
        return try await RoomBench("lounge", state: sample)
    }

    /// Leave the real fixture in place for the retry, without changing eligibility.
    private func refuseWrite(_ b: RoomBench, call: String, input: [String: Any], code: String) async throws {
        let rooms = b.host.archive.rooms, calls = b.runner.calls.count, reservations = b.runner.reservations
        let running = b.host.roomRunning
        let file = b.data.appendingPathComponent("state.aesgcm")
        let held = b.root.appendingPathComponent("held-state")
        let obstacle = b.root.appendingPathComponent("obstacle")
        try FileManager.default.moveItem(at: file, to: held)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try await b.refused(call, input, code: code)
        // A regressed implementation schedules the call for the next actor turn.
        // Keep the file obstructed until the fake actually receives that turn.
        if !running && b.host.roomRunning {
            try await b.wait("unexpected dispatch") { !b.host.roomRunning || b.runner.calls.count > calls }
        }
        XCTAssertTrue(b.host.state.storageAvailable)
        XCTAssertTrue(b.host.state.lastSaveFailed)
        XCTAssertTrue(b.host.archive.rooms == rooms, "The rejected message changed the conversation.")
        XCTAssertEqual(b.host.roomRunning, running)
        XCTAssertEqual(b.runner.reservations, reservations)
        XCTAssertEqual(b.runner.calls.count, calls)
        if !running && b.host.roomRunning {
            b.host.loungeSession.stop()
            try await b.wait("unexpected turn stopped") { !b.host.roomRunning }
        }
        try FileManager.default.moveItem(at: file, to: obstacle)
        try FileManager.default.moveItem(at: held, to: file)
        // A later save cannot silently accept or deliver the rejected text.
        try b.host.state.saveArchive()
        let saved = try XCTUnwrap(b.host.state.persistence).load()
        XCTAssertTrue(saved.rooms == rooms, "A later save wrote an unaccepted message.")
        XCTAssertEqual(b.runner.calls.count, calls)
    }

    private func retry(_ b: RoomBench, call: String, input: [String: Any], expected: String) async throws {
        guard !b.host.roomRunning, b.runner.calls.isEmpty else { return XCTFail("The refused message already started a member.") }
        try await b.call(call, input)
        let request = try await b.asked(1)
        XCTAssertTrue(request.prompt.contains(expected))
        XCTAssertEqual(b.runner.reservations, 1)
        let saved = try XCTUnwrap(b.host.state.persistence).load()
        XCTAssertEqual(saved.rooms.flatMap(\.entries).filter { $0.speaker == .user && $0.body == expected }.count, 1)
        try await b.call(call == "lounge.send" ? "lounge.stop" : "roundtable.stopTalking")
        try await b.wait("stopped") { !b.host.roomRunning }
        XCTAssertEqual(b.runner.calls.count, 1)
    }

    func testLoungeKeepsTheDraftResponderAndPendingQuestionUntilExplicitRetry() async throws {
        let b = try await lounge()
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        let room = b.host.archive.rooms[0]
        let question = try XCTUnwrap(room.lounge.pendingQuestions.first).id.uuidString
        let id = room.id.uuidString, agent = MemberID.claude.rawValue
        try await b.call("lounge.draft", ["room": id, "text": text, "edit": 3])
        try await b.call("lounge.setTarget", ["room": id, "agent": agent])
        try await b.call("lounge.answerQuestion", ["room": id, "question": question])
        try await b.wait("answer") { b.object("draft")["answering"] as? String == question }
        let original = try XCTUnwrap(b.object("draft")["text"] as? String)
        XCTAssertTrue(original.contains(text))
        try await refuseWrite(b, call: "lounge.send", input: ["room": id], code: "notSent")
        XCTAssertEqual(b.object("draft")["text"] as? String, original)
        XCTAssertEqual(b.object("draft")["answering"] as? String, question)
        XCTAssertEqual(b.object("draft")["target"] as? String, agent)
        XCTAssertEqual(b.object("draft")["edit"] as? Int, 3)
        try await retry(b, call: "lounge.send", input: ["room": id], expected: original)
        try await b.wait("accepted") { b.object("draft")["text"] as? String == "" }
        XCTAssertTrue(b.host.archive.rooms[0].lounge.pendingQuestions.isEmpty)
    }

    func testAnUnsavedInterjectionStaysOutOfTheRunningConversation() async throws {
        let b = try await lounge()
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        let id = b.host.archive.rooms[0].id.uuidString
        try await b.call("lounge.draft", ["room": id, "text": "這週先做什麼？", "edit": 1])
        try await b.call("lounge.send", ["room": id])
        _ = try await b.asked(1)
        try await b.call("lounge.draft", ["room": id, "text": text, "edit": 2])
        try await b.wait("interjection") { b.object("draft")["text"] as? String == self.text }
        try await refuseWrite(b, call: "lounge.send", input: ["room": id], code: "notSent")
        XCTAssertTrue(b.host.roomRunning)
        try await b.call("lounge.stop")
        try await b.wait("stopped") { !b.host.roomRunning }
        XCTAssertEqual(b.object("draft")["text"] as? String, text)
        XCTAssertFalse(b.host.archive.rooms[0].entries.contains { $0.body == text })
        XCTAssertEqual(b.runner.calls.count, 1)
    }

    func testRoundtableRejectsTheMessageAndStartsOneMemberOnlyOnRetry() async throws {
        let topic = RoundSamples.revealed(.discussing)
        let b = try await RoomBench("roundtable", state: RoundSamples.state(topic, room: RoundSamples.room))
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        let input = ["topic": topic.id.uuidString, "text": "  \(text)  "]
        try await refuseWrite(b, call: "roundtable.say", input: input, code: "notNow")
        // The roundtable editor keeps its own draft and offers it again only on request.
        try await retry(b, call: "roundtable.say", input: input, expected: text)
    }

    func testMemoryOnlyEditingKeepsTheLoungeDraftWithoutSendingIt() async throws {
        let b = try await lounge()
        defer { b.close() }
        b.host.state.storageAvailable = false
        b.host.state.memoryOnly = true
        let id = b.host.archive.rooms[0].id.uuidString
        try await b.call("lounge.draft", ["room": id, "text": text, "edit": 4])
        try await b.wait("local draft") { b.object("draft")["text"] as? String == self.text }
        try await b.refused("lounge.send", ["room": id], code: "notSaved")
        XCTAssertEqual(b.object("draft")["text"] as? String, text)
        XCTAssertFalse(b.host.roomRunning)
        XCTAssertEqual(b.runner.reservations, 0)
    }

    func testNoStoreCannotAcknowledgeAMessageEvenWithAStaleWritableFlag() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let runner = DeskRunner()
        var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: home, environment: [:])
        services.accountProbe = { _, _ in .notLoggedIn }
        services.quotaReader = NoQuotas()
        let host = WorkstationHost(store: nil, runner: runner, services: services, startsBackgroundWork: false)
        let limit = ContinuousClock.now + .seconds(15)
        while !host.isLoaded && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(host.isLoaded)
        XCTAssertEqual(host.storage, .unavailable)
        let topic = RoundSamples.revealed(.discussing)
        let room = TeamRoom(title: "無存檔", participants: [.claude])
        var sample = RoundSamples.state(topic, room: RoundSamples.room)
        sample.rooms.append(room)
        // A stale acknowledgement from a caller must not substitute for a successful write.
        host.state.acceptLoadedState(sample)
        XCTAssertTrue(host.state.storageAvailable)
        XCTAssertNil(host.state.persistence)
        defer { host.loungeSession.stop() }
        XCTAssertFalse(host.roundtable.sendToDeliberation(topic.id, text: text))
        XCTAssertFalse(host.lounge.send(text, to: room.id, target: .claude, answering: nil))
        XCTAssertFalse(host.roomRunning)
        XCTAssertTrue(host.archive.rooms == sample.rooms)
        XCTAssertEqual(runner.reservations, 0)
    }
}
#endif
