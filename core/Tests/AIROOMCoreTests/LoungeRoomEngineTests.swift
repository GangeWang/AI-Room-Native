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
    private var reports: [RoomReport] = []
    private var notices: [(RoomNotice, String)] = []
    private var progress: [RoomProgress?] = []

    private func makeEngine(_ state: InMemoryState, runner: ScriptedRunner) -> LoungeRoomEngine {
        LoungeRoomEngine(state: state, services: LoungeRoomServices(
            runner: runner, workspace: FileManager.default.temporaryDirectory,
            activity: activity,
            report: { [unowned self] in reports.append($0) },
            progress: { [unowned self] in progress.append($0) },
            notify: { [unowned self] in notices.append(($0, $1)) }))
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    private func room(_ state: InMemoryState, _ id: UUID) throws -> TeamRoom {
        try XCTUnwrap(state.archive.rooms.first { $0.id == id })
    }

    func testChangingLanguageKeepsPreviousOwnerLabelsAndLiteralMessages() async throws {
        let chat = TeamRoom(title: "Chat", participants: [.claude], lounge: LoungeState(style: .chat))
        let state = InMemoryState(SavedState(rooms: [chat]))
        let runner = ScriptedRunner()
        runner.script = { _ in #"{"action":"pass"}"# }
        let engine = makeEngine(state, runner: runner)
        for language in [InterfaceLanguage.zhTW, .english] {
            state.archive.settings.language = language
            XCTAssertTrue(engine.send("茶歇室", to: chat.id, target: nil, answering: nil))
            try await waitUntil { !running }
        }
        let saved = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state.archive))
        let entries = try XCTUnwrap(saved.rooms.first?.entries.filter { $0.speaker == .user })
        XCTAssertEqual(entries.map(\.displayName), ["你", "You"])
        XCTAssertEqual(entries.map(\.body), ["茶歇室", "茶歇室"])
    }

    func testAMeetingReplyWithNothingToAddIsSavedInTheInterfaceLanguage() async throws {
        for (language, saved) in [(InterfaceLanguage.zhTW, "（沒有補充）"), (.english, "(Nothing to add)")] {
            let meeting = TeamRoom(title: "Meeting", participants: [.claude], lounge: LoungeState(style: .meeting))
            let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [meeting]))
            state.archive.settings.language = language
            let runner = ScriptedRunner()
            runner.script = { _ in #"{"action":"pass"}"# }
            let engine = makeEngine(state, runner: runner)
            XCTAssertTrue(engine.send("Opening", to: meeting.id, target: nil, answering: nil))
            try await waitUntil { !running }
            XCTAssertEqual(try room(state, meeting.id).entries.filter { $0.speaker == .assistant }.map(\.body), [saved])
        }
    }

    func testChatRunsUntilEveryonePassesAndRefusesAnEmptyMessage() async throws {
        let chat = TeamRoom(title: "Chat", participants: [.claude, .codex], lounge: LoungeState(style: .chat))
        let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [chat]))
        let runner = ScriptedRunner()
        runner.script = { _ in #"{"action":"pass"}"# }
        let engine = makeEngine(state, runner: runner)

        XCTAssertFalse(engine.send("   ", to: chat.id, target: nil, answering: nil))
        XCTAssertEqual(reports.count, 1)
        guard case .rejected(.invalidRoomMessage)? = reports.first else { return XCTFail("Expected invalidRoomMessage") }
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
        for report in reports {
            guard case .rejected(.noEnabledMember) = report else { return XCTFail("Expected noEnabledMember") }
        }
        XCTAssertFalse(running)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(try room(state, chat.id).entries.isEmpty)
    }

    func testSummaryProgressAndFailureStayOutOfRoomHistory() async throws {
        var room = TeamRoom(title: "Tea", participants: [.claude])
        room.entries = [RoomEntry(speaker: .user, displayName: "Owner", body: "First")]
        let state = InMemoryState(SavedState(rooms: [room]))
        let runner = ScriptedRunner()
        struct TestFailure: Error {}
        runner.script = { _ in throw TestFailure() }
        let engine = makeEngine(state, runner: runner)
        engine.compress(room.id)
        try await waitUntil { !running }
        XCTAssertEqual(progress, [.compressingContext, nil])
        XCTAssertEqual(reports.count, 1)
        guard case .summaryFailed(let failure)? = reports.first else { return XCTFail("Expected summary failure") }
        XCTAssertTrue(failure is TestFailure)
        XCTAssertTrue(state.archive.rooms.first == room)

        runner.script = { _ in "FIXTURE-SUMMARY" }
        let next = try XCTUnwrap(engine.createRoom(after: room.id, carryOver: true))
        try await waitUntil { !running }
        XCTAssertEqual(progress, [.compressingContext, nil, .summarizingPreviousTopic, nil])
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(try self.room(state, room.id).summary, "FIXTURE-SUMMARY")
        XCTAssertEqual(try self.room(state, room.id).summaryThroughEntryID, room.entries[0].id)
        XCTAssertEqual(try self.room(state, next).entries.first?.body, "已帶入上一個話題的摘要，成員不用從頭了解。")
        XCTAssertEqual(runner.requests.count, 2)
    }

    func testASummaryThatArrivesAfterStopIsNotSaved() async throws {
        var tea = TeamRoom(title: "Tea", participants: [.claude])
        tea.entries = [RoomEntry(speaker: .user, displayName: "Owner", body: "First")]
        let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [tea]))
        let runner = ScriptedRunner()
        runner.script = { [unowned runner] request in
            await runner.untilCancelled(request.id)
            return "FIXTURE-LATE-SUMMARY"
        }
        let engine = makeEngine(state, runner: runner)
        engine.compress(tea.id)
        try await waitUntil { runner.requests.count == 1 }
        engine.stop()
        try await waitUntil { !running }
        XCTAssertEqual(state.archive.rooms, [tea])
        XCTAssertEqual(progress, [.compressingContext, nil])
    }

    /// The day still counts as opened, and the member whose turn it was keeps it for tomorrow.
    func testNobodyGreetsWhileTheRoomIsBusy() async throws {
        let chat = TeamRoom(title: "Chat", participants: [.claude, .codex], lounge: LoungeState(style: .chat))
        let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [chat],
                                             dailyOpening: DailyOpeningSettings(enabled: true, roomID: chat.id)))
        let runner = ScriptedRunner()
        let engine = makeEngine(state, runner: runner)
        let now = Date()
        running = true
        engine.windowOpened(now: now)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(state.archive.dailyOpening.lastDay, LocalAutomation.dayKey(now))
        XCTAssertNil(state.archive.dailyOpening.lastAgent)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    /// Speaking while a member is on a line of its own is answered as soon as that line ends.
    func testAMessageDuringADailyLineIsAnsweredRightAfterIt() async throws {
        for greeting in [true, false] {
            let chat = TeamRoom(title: "Chat", participants: [.claude, .codex], lounge: LoungeState(style: .chat))
            let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [chat],
                                                 dailyOpening: DailyOpeningSettings(enabled: true, roomID: chat.id)))
            let runner = ScriptedRunner()
            let engine = makeEngine(state, runner: runner)
            var sent: [Bool] = []
            runner.script = { @MainActor _ in
                if sent.isEmpty { sent.append(engine.send("Fixture question", to: chat.id, target: nil, answering: nil)) }
                return #"{"action":"pass"}"#
            }
            if greeting { engine.windowOpened(now: .now) } else { await engine.runMemberChat(roomID: chat.id) }
            try await waitUntil { sent == [true] && !running && state.archive.rooms[0].lounge.phase != .talking }
            let own = greeting ? 1 : 2
            let answer = try XCTUnwrap(runner.requests.dropFirst(own).first, "the members were asked about the message")
            XCTAssertTrue(answer.prompt.contains("Fixture question"))
        }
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
        XCTAssertEqual(stopped.lounge.reason, "你已停止討論。")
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
        engine.writeMinutes(by: .claude, in: meeting.id) // One at a time: ignored.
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
        XCTAssertEqual(notices.map(\.0), [.minutesReady])
        XCTAssertEqual(notices.map(\.1), ["FIXTURE-MINUTES"])
    }
}
