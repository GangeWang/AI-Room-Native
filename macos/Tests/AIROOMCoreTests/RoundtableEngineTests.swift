import Foundation
import XCTest
@testable import AIROOMCore

/// Saved state kept in memory, standing in for the app's archive store.
@MainActor
final class InMemoryState: SavedStateHolding {
    var archive: SavedState
    var storageAvailable = true
    /// True when the owner keeps working but the state can only be held in memory.
    var memoryOnly = false
    /// Whether the archive may be changed, even when nothing can be written.
    var canEdit: Bool { storageAvailable || memoryOnly }
    var persistence: LocalStateStore? { nil }
    private(set) var saves = 0

    init(_ archive: SavedState = SavedState(members: MemberCard.defaults)) { self.archive = archive }
    func persist() { saves += 1 }
}

/// A meeting room that records what the roundtable sends it.
@MainActor
final class RecordingDeliberation: RoundtableDeliberation {
    private(set) var posts: [(roomID: UUID, question: String, displayName: String)] = []
    private(set) var minutes: [(agent: MemberID, roomID: UUID?)] = []

    func post(roomID: UUID, question: String, displayName: String) -> Bool {
        posts.append((roomID, question, displayName))
        return true
    }
    func writeMinutes(by agent: MemberID, in roomID: UUID?) { minutes.append((agent, roomID)) }
}

@MainActor
final class RoundtableEngineTests: XCTestCase {
    private lazy var activity = ActivityState()
    private var running: Bool {
        get { activity.roundtableRunning }
        set { activity.roundtableRunning = newValue }
    }
    private var roomRunning: Bool {
        get { activity.roomRunning }
        set { activity.roomRunning = newValue }
    }
    private var reports: [RoomReport] = []
    private var notices: [(RoomNotice, String)] = []

    private func makeEngine(_ state: InMemoryState, runner: ScriptedRunner,
                            deliberation: RecordingDeliberation? = nil) -> RoundtableEngine {
        RoundtableEngine(state: state, deliberation: deliberation ?? RecordingDeliberation(), services: RoundtableServices(
            runner: runner, workspace: FileManager.default.temporaryDirectory,
            activity: activity,
            report: { [unowned self] in reports.append($0) },
            notify: { [unowned self] in notices.append(($0, $1)) }))
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    func testSuspensionBlocksRoundtableEditsAndDoesNotCallDeliberation() {
        let flow = ProjectFlow(title: "Flow", folder: "Test", members: [.claude, .codex])
        var topic = RoundtableTopic(title: "Test", kind: .candidates, material: "Tea",
                                    members: flow.members, lead: .claude)
        topic.roomID = UUID()
        topic.submissions = [RoundtableSubmission(agent: .claude, text: "Tea")]
        topic.status = .conclusion
        topic.conclusion = "Chosen"
        var confirmed = topic
        confirmed.status = .confirmed
        let state = InMemoryState(SavedState(roundtableTopics: [topic], projectFlows: [flow]))
        let discussion = RecordingDeliberation()
        let engine = makeEngine(state, runner: ScriptedRunner(), deliberation: discussion)
        state.storageAvailable = false
        engine.adoptCandidate(topic.id, agent: .claude)
        engine.confirmConclusion(topic.id)
        XCTAssertEqual(state.archive.roundtableTopics, [topic])
        state.archive.roundtableTopics = [confirmed]
        engine.handoff(topic.id, toFlow: flow.id)
        XCTAssertTrue(state.archive.projectFlows[0].materials.isEmpty)
        XCTAssertFalse(engine.delete(topic.id))
        XCTAssertEqual(state.archive.roundtableTopics, [confirmed])
        state.archive.roundtableTopics = [topic]
        for memory in [false, true] {
            state.memoryOnly = memory
            XCTAssertFalse(engine.sendToDeliberation(topic.id, text: "Question"))
            engine.conclude(topic.id, by: .claude)
            XCTAssertTrue(discussion.posts.isEmpty)
            XCTAssertTrue(discussion.minutes.isEmpty)
            XCTAssertEqual(state.saves, 0)
        }
        engine.adoptCandidate(topic.id, agent: .claude)
        engine.confirmConclusion(topic.id)
        XCTAssertEqual(state.archive.roundtableTopics.first?.adopted, .claude)
        XCTAssertEqual(state.archive.roundtableTopics.first?.status, .confirmed)
        engine.handoff(topic.id, toFlow: flow.id)
        XCTAssertEqual(state.archive.projectFlows[0].materials.count, 1)
        XCTAssertTrue(engine.delete(topic.id))
    }

    func testPreparationThenRevealOpensDeliberationWithTheLeadsIssueList() async throws {
        let state = InMemoryState()
        let runner = ScriptedRunner()
        runner.script = { request in
            request.prompt.contains("去重的問題清單") ? "FIXTURE-FINDINGS" : "FIXTURE-DRAFT-\(request.agent.rawValue)"
        }
        let deliberation = RecordingDeliberation()
        let engine = makeEngine(state, runner: runner, deliberation: deliberation)

        let id = try XCTUnwrap(engine.open(title: "Fixture", kind: .review, material: "Synthetic material.", attachments: [],
                                           members: [.claude, .codex], lead: .codex, peerReview: false))
        XCTAssertTrue(running)
        try await waitUntil { !running }
        var topic = try XCTUnwrap(state.archive.roundtableTopics.first)
        XCTAssertEqual(topic.id, id)
        XCTAssertEqual(topic.status, .prepared)
        XCTAssertEqual(Set(topic.submissions.map(\.agent)), [.claude, .codex])
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(runner.requests.allSatisfy { $0.access == .readOnly && !$0.prompt.contains("FIXTURE-DRAFT") })
        XCTAssertEqual(notices.map(\.0), [.roundtableReady])
        XCTAssertEqual(notices.map(\.1), ["Fixture"])

        engine.reveal(id)
        try await waitUntil { !running }
        topic = try XCTUnwrap(state.archive.roundtableTopics.first)
        XCTAssertEqual(topic.status, .discussing)
        XCTAssertEqual(topic.findings, "FIXTURE-FINDINGS")
        XCTAssertEqual(topic.calls, 3)
        XCTAssertEqual(runner.requests.last?.agent, .codex)
        let roomID = try XCTUnwrap(topic.roomID)
        XCTAssertEqual(state.archive.rooms.first { $0.id == roomID }?.roundtableID, id)
        XCTAssertEqual(state.archive.rooms.first { $0.id == roomID }?.title, "圓桌：Fixture")
        XCTAssertEqual(deliberation.posts.map(\.roomID), [roomID])

        XCTAssertTrue(engine.sendToDeliberation(id, text: "  Owner follow-up.  "))
        engine.conclude(id, by: .claude)
        XCTAssertEqual(deliberation.posts.last?.question, "Owner follow-up.")
        XCTAssertEqual(deliberation.minutes.map(\.agent), [.claude])
        XCTAssertEqual(deliberation.minutes.first?.roomID, roomID)
        XCTAssertGreaterThan(state.saves, 0)
    }

    func testOpeningIsRefusedWithoutSavedStateOrEnoughMembers() throws {
        let state = InMemoryState()
        let runner = ScriptedRunner()
        let engine = makeEngine(state, runner: runner)

        XCTAssertNil(engine.open(title: "", kind: .review, material: "Text", attachments: [],
                                 members: [.claude], lead: .claude, peerReview: false))
        XCTAssertEqual(reports.count, 1)
        guard case .rejected(.tooFewMembers)? = reports.first else { return XCTFail("Expected tooFewMembers") }

        state.storageAvailable = false
        XCTAssertNil(engine.open(title: "", kind: .review, material: "Text", attachments: [],
                                 members: [.claude, .codex], lead: .claude, peerReview: false))
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(state.archive.roundtableTopics.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testRoundtableRefusalsPreserveLimitAndTypedPathInBothLanguages() {
        let state = InMemoryState()
        let runner = ScriptedRunner()
        let engine = makeEngine(state, runner: runner)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        for language in [InterfaceLanguage.english, .zhTW] {
            state.archive.settings.language = language
            reports = []
            for text in ["", String(repeating: "茶", count: 20_001), "Read"] {
                XCTAssertNil(engine.open(title: "Review", kind: .review, material: text, attachments: [],
                                         folder: "  \(path)  ", members: [.claude, .codex], lead: .claude, peerReview: false))
            }
            XCTAssertEqual(reports.map { report -> RoomRejection? in
                guard case .rejected(let reason) = report else { return nil }
                return reason
            }, [.missingMaterial, .materialTooLong(limit: 20_000), .missingFolder(path: path)])
        }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(state.archive.roundtableTopics.isEmpty)
    }

    func testStopCancelsRunningPreparations() async throws {
        let state = InMemoryState()
        let runner = ScriptedRunner()
        runner.script = { [unowned runner] request in
            await runner.untilCancelled(request.id)
            throw CancellationError()
        }
        let engine = makeEngine(state, runner: runner)
        let id = try XCTUnwrap(engine.open(title: "Stop", kind: .review, material: "Material", attachments: [],
                                           members: [.claude, .codex], lead: .claude, peerReview: false))
        try await waitUntil { runner.requests.count == 2 }
        engine.stop()
        try await waitUntil { !running }
        XCTAssertEqual(runner.cancellations, Set(runner.requests.map(\.id)))
        let topic = try XCTUnwrap(state.archive.roundtableTopics.first { $0.id == id })
        let stopped = "已停止"
        XCTAssertEqual(topic.submissions.map(\.error), [stopped, stopped])
        XCTAssertEqual(topic.status, .preparing)
    }

    func testDeleteWaitsForTheDeliberationRoom() throws {
        var topic = RoundtableTopic(title: "Delete", kind: .review, material: "M", members: [.claude, .codex], lead: .claude)
        let room = TeamRoom(title: "Room", participants: [.claude, .codex], roundtableID: topic.id)
        topic.roomID = room.id
        let state = InMemoryState(SavedState(members: MemberCard.defaults, rooms: [room], roundtableTopics: [topic]))
        let engine = makeEngine(state, runner: ScriptedRunner())

        roomRunning = true
        XCTAssertFalse(engine.delete(topic.id))
        XCTAssertEqual(state.archive.rooms.count, 1)
        roomRunning = false
        XCTAssertTrue(engine.delete(topic.id))
        XCTAssertTrue(state.archive.rooms.isEmpty)
        XCTAssertTrue(state.archive.roundtableTopics.isEmpty)
        XCTAssertFalse(engine.delete(topic.id))
    }
}
