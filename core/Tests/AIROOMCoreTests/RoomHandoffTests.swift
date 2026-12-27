import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class RoomHandoffTests: XCTestCase {
    private let activity = ActivityState()
    private let runner = ScriptedRunner()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-\(UUID())")

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: root)
    }

    private func lounge(_ state: any SavedStateHolding) -> LoungeSession {
        LoungeSession(state: state, services: LoungeRoomServices(
            runner: runner, workspace: root, activity: activity))
    }

    private func waitForIdle() async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while activity.roomRunning, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(activity.roomRunning)
    }

    func testBusyScheduleRetriesOnceInOriginalRoomAfterSelectionChanges() async throws {
        let first = TeamRoom(title: "First", participants: [.claude], lounge: LoungeState(style: .meeting))
        let other = TeamRoom(title: "Second", participants: [.codex])
        let state = InMemoryState(SavedState(rooms: [first, other]))
        let session = lounge(state)
        let reader = CountingQuotaReader()
        var selected = first.id
        let scheduler = session.makeAutomation(activeRoomID: { selected }, enqueueLive: { _, _ in
            XCTFail("An ordinary room message must not enter the live queue")
            return false
        }, quotas: AccountQuotas(state: state, reader: reader))
        let due = Date().addingTimeInterval(60)
        runner.script = { _ in #"{"action":"speak","body":"reply"}"# }
        scheduler.saveSchedule(name: "Once", text: "One delivery", kind: .once, hour: 0, minute: 0,
                               onceAt: due, action: .roomMessage, target: .claude)
        XCTAssertEqual(state.archive.schedules.first?.roomID, first.id)
        selected = other.id
        activity.roomRunning = true
        scheduler.tick(now: due)
        XCTAssertTrue(state.archive.scheduleRuns.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
        activity.roomRunning = false
        scheduler.tick(now: due.addingTimeInterval(1))
        try await waitForIdle()
        scheduler.tick(now: due.addingTimeInterval(2))
        XCTAssertEqual(state.archive.scheduleRuns.map(\.outcome), [.done])
        XCTAssertEqual(state.archive.schedules.first?.enabled, false)
        XCTAssertEqual(state.archive.rooms.first?.entries.filter { $0.speaker == .user }.map(\.body), ["One delivery"])
        XCTAssertTrue(try XCTUnwrap(state.archive.rooms.last).entries.isEmpty)
        XCTAssertEqual(runner.requests.map(\.agent), [.claude])
        XCTAssertEqual(reader.queries, 0)
    }

    func testLiveQueueRefusalDoesNotCountAsDeliveryOrStartAChat() {
        let room = TeamRoom(title: "Live", isLiveRoom: true)
        let due = Date()
        let event = ScheduledActivity(name: "Live turn", action: .roomMessage, text: "queue me",
                                      hour: 0, minute: 0, roomID: room.id, kind: .once, onceAt: due)
        let state = InMemoryState(SavedState(rooms: [room], schedules: [event]))
        var attempts: [UUID] = []
        let scheduler = lounge(state).makeAutomation(activeRoomID: { nil }, enqueueLive: { id, text in
            XCTAssertEqual(text, "queue me")
            attempts.append(id)
            return attempts.count == 2
        }, quotas: AccountQuotas(state: state, reader: CountingQuotaReader()))
        activity.liveActive = true
        scheduler.tick(now: due)
        XCTAssertEqual(attempts, [room.id])
        XCTAssertTrue(state.archive.scheduleRuns.isEmpty)
        scheduler.tick(now: due.addingTimeInterval(1))
        scheduler.tick(now: due.addingTimeInterval(2))
        XCTAssertEqual(attempts, [room.id, room.id])
        XCTAssertEqual(state.archive.scheduleRuns.map(\.outcome), [.done])
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testProjectPreparationPublishesNothingAndDiscussionUsesItsOwnMeeting() async throws {
        let other = TeamRoom(title: "Not the project")
        let state = try FailingState(root: root.appendingPathComponent("archive"))
        state.archive = SavedState(rooms: [other])
        let session = lounge(state)
        let projects = ProjectSession(state: state, runner: runner, workspace: root, activity: activity,
                                      quotas: AccountQuotas(state: state, reader: CountingQuotaReader()),
                                      lounge: session, report: { _ in }, progress: { _ in }, notify: { _ in })
        let members: [MemberID] = [.claude, .codex]
        let draft = try XCTUnwrap(projects.prepareUpgrade(title: "Conversion", folder: root.path, members: members))
        XCTAssertEqual(draft.flow.roomID, draft.room.id)
        XCTAssertEqual(draft.room.projectID, draft.flow.id)
        XCTAssertEqual(draft.flow.reviewLevel, .standard)
        XCTAssertTrue(state.archive.projectFlows.isEmpty)
        XCTAssertEqual(state.archive.rooms.map(\.id), [other.id])
        XCTAssertEqual(state.saves.count, 0)
        state.storageAvailable = false
        XCTAssertNil(projects.prepareUpgrade(title: "Blocked", folder: root.path, members: members))
        state.storageAvailable = true

        runner.script = { _ in #"{"action":"pass"}"# }
        let id = try XCTUnwrap(projects.coordinator.create(title: "Independent", folder: root.path,
                                                         members: members, reviewLevel: .standard))
        projects.coordinator.say(id, text: "Discuss")
        try await waitForIdle()
        let meeting = try XCTUnwrap(state.archive.rooms.first { $0.projectID == id })
        XCTAssertEqual(meeting.entries.filter { $0.speaker == .user }.map(\.body), ["Discuss"])
        XCTAssertTrue(try XCTUnwrap(state.archive.rooms.first { $0.id == other.id }).entries.isEmpty)
        XCTAssertFalse(runner.requests.isEmpty)
    }

    func testDiscussionDraftIsAcceptedOnlyIfTheProjectOrRoundtableActuallyPostsIt() async throws {
        let room = TeamRoom(title: "Meeting", participants: [], lounge: LoungeState(style: .meeting))
        var topic = RoundtableTopic(title: "Review", kind: .review, material: "Test",
                                    members: [.claude, .codex], lead: .claude)
        topic.roomID = room.id
        topic.status = .discussing
        var project = ProjectFlow(title: "Project", folder: root.path, members: topic.members)
        project.roomID = room.id
        let state = try FailingState(root: root.appendingPathComponent("archive"))
        state.archive = SavedState(rooms: [room], roundtableTopics: [topic], projectFlows: [project])
        let session = lounge(state)
        let table = session.makeRoundtable()
        let flow = ProjectSession(state: state, runner: runner, workspace: root, activity: activity,
                                  quotas: AccountQuotas(state: state, reader: CountingQuotaReader()),
                                  lounge: session, report: { _ in }, progress: { _ in }, notify: { _ in })
        func rejected(_ text: String) {
            XCTAssertFalse(table.sendToDeliberation(topic.id, text: text))
            XCTAssertFalse(flow.coordinator.say(project.id, text: text))
        }
        rejected("Nobody here")
        state.archive.rooms[0].participants = [.claude]
        activity.roomRunning = true
        rejected("Busy")
        activity.roomRunning = false
        rejected("  ")
        rejected(String(repeating: "茶", count: 8_001))
        XCTAssertTrue(state.archive.rooms[0].entries.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
        runner.script = { _ in #"{"action":"pass"}"# }
        XCTAssertTrue(table.sendToDeliberation(topic.id, text: "  Review  "))
        try await waitForIdle()
        XCTAssertTrue(flow.coordinator.say(project.id, text: "  Plan  "))
        try await waitForIdle()
        XCTAssertEqual(state.archive.rooms[0].entries.filter { $0.speaker == .user }.map(\.body), ["Review", "Plan"])
    }

    #if os(Windows)
    func testUnconfirmedProjectPostKeepsTheDraftAndStartsNoDiscussion() async throws {
        let room = TeamRoom(title: "Meeting", participants: [.claude], lounge: LoungeState(style: .meeting))
        var project = ProjectFlow(title: "Project", folder: root.path, members: [.claude, .codex])
        project.roomID = room.id
        let initial = SavedState(rooms: [room], projectFlows: [project])
        let state = UnconfirmedState(initial, persistence: nil)
        let session = lounge(state)
        let flow = ProjectSession(state: state, runner: runner, workspace: root, activity: activity,
                                  quotas: AccountQuotas(state: state, reader: CountingQuotaReader()),
                                  lounge: session, report: { _ in }, progress: { _ in }, notify: { _ in })
        // Like the editor, discard the draft only after the meeting accepted it.
        var draft = "  Plan  "
        let posted = flow.coordinator.say(project.id, text: draft)
        if posted { draft = "" }
        XCTAssertFalse(posted)
        XCTAssertEqual(draft, "  Plan  ")
        XCTAssertEqual(state.attempts, 1)
        XCTAssertTrue(state.archive == initial)
        XCTAssertFalse(activity.roomRunning)
        XCTAssertTrue(runner.requests.isEmpty)
    }
    #endif

    func testSuspensionBlocksLoungeEditsAndRequiresStorageForAutomaticChat() async throws {
        let question = LoungeQuestion(from: .claude, text: "Question", entryID: UUID())
        var room = TeamRoom(title: "Team", participants: [.claude, .codex])
        room.lounge.questions = [question]
        let state = InMemoryState(SavedState(rooms: [room]))
        let session = lounge(state)
        let engine = session.rooms
        let original = state.archive
        state.storageAvailable = false
        engine.setStyle(.meeting, in: room.id)
        engine.dismissQuestion(question.id, in: room.id)
        XCTAssertFalse(engine.setParticipant(.codex, included: false, in: room.id))
        XCTAssertFalse(engine.clear(room.id))
        XCTAssertTrue(state.archive == original)
        XCTAssertEqual(state.saves, 0)
        runner.script = { _ in "Hello" }
        for memory in [false, true] {
            state.memoryOnly = memory
            await engine.runMemberChat(roomID: room.id)
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertEqual(state.saves, 0)
        }
        engine.setStyle(.meeting, in: room.id)
        engine.dismissQuestion(question.id, in: room.id)
        XCTAssertEqual(state.archive.rooms[0].lounge.style, .meeting)
        XCTAssertEqual(state.archive.rooms[0].lounge.questions.first?.answered, true)
        XCTAssertTrue(engine.clear(room.id))
        XCTAssertTrue(engine.setParticipant(.codex, included: false, in: room.id))
        XCTAssertEqual(state.archive.rooms[0].participants, [.claude])
        state.storageAvailable = true
        state.archive = original
        await engine.runMemberChat(roomID: room.id)
        XCTAssertEqual(runner.requests.count, 2)
    }

    func testRoundtableConclusionUsesOnlyTheStoredMeeting() async throws {
        var topic = RoundtableTopic(title: "Review", kind: .review, material: "Test",
                                    members: [.claude, .codex], lead: .claude)
        let other = TeamRoom(title: "Other", participants: [.claude])
        let meeting = TeamRoom(title: "Meeting", participants: topic.members, roundtableID: topic.id)
        topic.roomID = meeting.id
        topic.status = .discussing
        var saved = SavedState(rooms: [other, meeting])
        saved.roundtableTopics = [topic]
        let state = InMemoryState(saved)
        let session = lounge(state)
        let table = session.makeRoundtable()
        table.conclude(topic.id, by: .claude)
        try await waitForIdle()
        XCTAssertEqual(runner.requests.map(\.agent), [.claude])
        XCTAssertTrue(try XCTUnwrap(state.archive.rooms.first).entries.isEmpty)
        XCTAssertEqual(state.archive.rooms.last?.entries.filter(\.isMinutes).count, 1)

        state.archive.rooms.removeAll { $0.id == meeting.id }
        table.conclude(topic.id, by: .claude)
        session.writeMinutes(by: .claude, in: nil)
        XCTAssertFalse(activity.roomRunning)
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(try XCTUnwrap(state.archive.rooms.first).entries.isEmpty)
    }
}
