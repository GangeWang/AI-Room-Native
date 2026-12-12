import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class LoungeRoomEngineTests: XCTestCase {
    private lazy var activity = ActivityState()
    private var running: Bool {
        get { activity.roomRunning }
        set { activity.roomRunning = newValue }
    }
    private var liveActive: Bool {
        get { activity.liveActive }
        set { activity.liveActive = newValue }
    }
    private var reports: [String] = []
    private var notices: [(String, String)] = []

    private func makeEngine(_ state: InMemoryState, runner: ScriptedRunner) -> LoungeRoomEngine {
        LoungeRoomEngine(state: state, services: LoungeRoomServices(
            runner: runner, workspace: FileManager.default.temporaryDirectory,
            activity: activity,
            report: { [unowned self] in reports.append($0) },
            notify: { [unowned self] in notices.append(($0, $1)) }))
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    private func room(_ state: InMemoryState, _ id: UUID) throws -> TeamRoom {
        try XCTUnwrap(state.archive.rooms.first { $0.id == id })
    }

    func testChatRunsUntilEveryonePassesAndRefusesAnEmptyMessage() async throws {
        let chat = TeamRoom(title: "Chat", participants: [.claude, .codex], lounge: LoungeState(style: .chat))
        let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [chat]))
        let runner = ScriptedRunner()
        runner.script = { _ in #"{"action":"pass"}"# }
        let engine = makeEngine(state, runner: runner)

        XCTAssertFalse(engine.send("   ", to: chat.id, target: nil, answering: nil))
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(runner.requests.isEmpty)

        XCTAssertTrue(engine.send("  Fixture hello  ", to: chat.id, target: nil, answering: nil))
        XCTAssertTrue(running)
        try await waitUntil { !running }
        let settled = try room(state, chat.id)
        XCTAssertEqual(settled.entries.filter { $0.speaker == .user }.map(\.body), ["Fixture hello"])
        XCTAssertFalse(settled.entries.contains { $0.delivery == .inProgress })
        XCTAssertNotEqual(settled.lounge.phase, .talking)
        XCTAssertEqual(Set(runner.requests.map(\.agent)), [.claude, .codex])
        XCTAssertTrue(runner.requests.allSatisfy { $0.access == .readOnly })
    }

    func testARoomWithNobodyToAnswerTurnsTheMessageAwayAndPostsNothing() throws {
        var members = MemberCard.defaults
        for index in members.indices { members[index].enabled = false }
        let chat = TeamRoom(title: "Chat", participants: [.claude], lounge: LoungeState(style: .chat))
        let state = InMemoryState(SavedState(members: members, rooms: [chat]))
        let runner = ScriptedRunner()
        let engine = makeEngine(state, runner: runner)

        XCTAssertFalse(engine.send("Fixture hello", to: chat.id, target: nil, answering: nil))
        XCTAssertFalse(engine.dispatch(roomID: chat.id, question: "Fixture schedule", target: nil, displayName: "Owner"))
        XCTAssertEqual(reports.count, 2)
        XCTAssertFalse(running)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(try room(state, chat.id).entries.isEmpty)
    }

    func testStopSettlesTheThinkingBubbleAndPausesTheRoom() async throws {
        let chat = TeamRoom(title: "Chat", participants: [.claude, .codex], lounge: LoungeState(style: .chat))
        let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [chat]))
        let runner = ScriptedRunner()
        runner.script = { [unowned runner] request in
            await runner.untilCancelled(request.id)
            throw CancellationError()
        }
        let engine = makeEngine(state, runner: runner)
        engine.dispatch(roomID: chat.id, question: "Fixture question", target: .claude, displayName: "Owner")
        try await waitUntil { runner.requests.count == 1 }
        engine.stop()
        let bubble = try XCTUnwrap(try room(state, chat.id).entries.last)
        XCTAssertEqual(bubble.delivery, .interrupted)
        try await waitUntil { !running }
        let stopped = try room(state, chat.id)
        XCTAssertEqual(stopped.lounge.phase, .paused)
        XCTAssertEqual(stopped.lounge.reason, LocalizedUI.text("你已停止討論。", language: state.archive.settings.language))
        XCTAssertEqual(runner.cancellations, [try XCTUnwrap(runner.requests.first?.id)])
    }

    func testMinutesOfARoundtableRoomBecomeItsConclusion() async throws {
        let topic = RoundtableTopic(title: "Topic", kind: .review, material: "M", members: [.claude, .codex], lead: .claude)
        var meeting = TeamRoom(title: "Meeting", participants: [.claude, .codex], lounge: LoungeState(style: .meeting),
                               roundtableID: topic.id)
        meeting.entries = [RoomEntry(speaker: .user, displayName: "Owner", body: "Opening")]
        let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [meeting], roundtableTopics: [topic]))
        let runner = ScriptedRunner()
        runner.script = { _ in "FIXTURE-MINUTES" }
        let engine = makeEngine(state, runner: runner)

        engine.writeMinutes(by: .codex, in: meeting.id)
        XCTAssertEqual(try room(state, meeting.id).lounge.phase, .summarizing)
        try await waitUntil { !running }
        let done = try room(state, meeting.id)
        XCTAssertEqual(done.lounge.phase, .idle)
        XCTAssertEqual(done.entries.last?.body, "FIXTURE-MINUTES")
        XCTAssertEqual(done.entries.last?.isMinutes, true)
        let concluded = try XCTUnwrap(state.archive.roundtableTopics.first)
        XCTAssertEqual(concluded.conclusion, "FIXTURE-MINUTES")
        XCTAssertEqual(concluded.status, .conclusion)
        XCTAssertEqual(runner.requests.map(\.agent), [.codex])
        XCTAssertEqual(notices.map(\.1), ["FIXTURE-MINUTES"])
    }
}
