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

    private func lounge(_ state: InMemoryState) -> LoungeSession {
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
        let state = InMemoryState(SavedState(rooms: [other]))
        let session = lounge(state)
        let projects = ProjectSession(state: state, runner: runner, workspace: root, activity: activity,
                                      quotas: AccountQuotas(state: state, reader: CountingQuotaReader()),
                                      lounge: session, report: { _ in }, progress: { _ in }, notify: { _, _ in })
        let members: [MemberID] = [.claude, .codex]
        let draft = try XCTUnwrap(projects.prepareUpgrade(title: "Conversion", folder: root.path, members: members))
        XCTAssertEqual(draft.flow.roomID, draft.room.id)
        XCTAssertEqual(draft.room.projectID, draft.flow.id)
        XCTAssertEqual(draft.flow.reviewLevel, .standard)
        XCTAssertTrue(state.archive.projectFlows.isEmpty)
        XCTAssertEqual(state.archive.rooms.map(\.id), [other.id])
        XCTAssertEqual(state.saves, 0)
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
