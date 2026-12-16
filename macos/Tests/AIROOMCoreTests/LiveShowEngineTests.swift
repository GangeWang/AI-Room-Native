import Foundation
import XCTest
@testable import AIROOMCore

/// A stage that plays every line at once and records what it was asked.
@MainActor
final class SilentStage: LiveStagePerforming {
    private(set) var performed = 0
    private(set) var stopped = false
    func drivesRig(_ agent: MemberID) -> Bool { false }
    func handOver(_ agent: MemberID) {}
    func takeBack(_ agent: MemberID) {}
    func stop() { stopped = true }
    func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async { performed += 1 }
    func resetAvatars() async {}
}

/// A broadcast that only records what went on air.
@MainActor
final class RecordingBroadcast: LiveBroadcasting {
    private(set) var showInProgress = false
    private(set) var captions: [String] = []
    private(set) var notes: [String] = []
    var onStart: (() -> Void)?
    private(set) var ends = 0
    func showStarted(_ settings: OBSSettings, topic: String) {
        onStart?()
        showInProgress = true
    }
    func showEnded() {
        ends += 1
        showInProgress = false
    }
    func caption(speaker: String, line: String) async { captions.append(line) }
    func note(_ who: String, _ text: String) async { notes.append(text) }
}

/// A hub that only remembers who holds the floor.
@MainActor
final class FakeBodyHub: LiveBodyLink {
    let path = "/fixture/hub.sock"
    let secret = "fixture"
    private(set) var floor: MemberID?
    private(set) var stopped = false
    var onSpeech: ((MemberID, String, Bool) -> Void)?
    var onToken: ((MemberID, String) -> Void)?
    var onStatus: ((MemberID, String) -> Void)?
    func setFloor(_ member: MemberID?) { floor = member }
    func stop() { stopped = true }
}

/// A member's agent that says one line through its body on each turn.
@MainActor
final class FakeBodySession: LiveAgentSession {
    let agent: MemberID
    let hub: FakeBodyHub
    private(set) var sent: [String] = []
    private(set) var stopped = false
    var onExit: (@Sendable (String) -> Void)?
    var onNote: (@Sendable (String) -> Void)?

    init(agent: MemberID, hub: FakeBodyHub) {
        self.agent = agent
        self.hub = hub
    }

    func start() async throws {}
    func send(_ text: String) { sent.append(text) }
    func sendAndWait(_ text: String, timeout: TimeInterval) async -> Bool {
        sent.append(text)
        hub.onStatus?(agent, "Speaking")
        hub.onSpeech?(agent, "Body line from \(agent.rawValue)", false)
        return true
    }
    func stop() { stopped = true }
}

@MainActor
final class LiveShowEngineTests: XCTestCase {
    private lazy var activity = ActivityState()
    private var active: Bool {
        get { activity.liveActive }
        set { activity.liveActive = newValue }
    }
    private var reports: [String] = []
    private var exhausted: Set<MemberID> = []
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-live-engine-\(UUID())", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEngine(runner: ScriptedRunner, hosts: [MemberID] = [.claude, .codex],
                            broadcast: RecordingBroadcast, stage: SilentStage) throws -> (LiveShowEngine, SealedState) {
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: hosts, isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 2),
            liveStage: LiveStageSettings(agentBodies: false)), root: root)
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: runner, workspace: root, stage: { stage }, broadcast: broadcast,
            executor: { _ in .claude }, quotaExhausted: { [unowned self] in exhausted.contains($0) },
            activity: activity, bodyExecutable: { nil },
            makeHub: { _ in throw NativeCLIError.processFailed("No bodies in this test.") },
            makeSession: { _, _, _, _, _ in throw NativeCLIError.processFailed("No bodies in this test.") },
            report: { [unowned self] in reports.append($0) }))
        return (engine, state)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    func testSuspendedLiveRoomKeepsItsParticipantsAndRejectsScheduledMessages() throws {
        let (engine, state) = try makeEngine(runner: ScriptedRunner(), broadcast: RecordingBroadcast(), stage: SilentStage())
        let room = try XCTUnwrap(state.archive.rooms.first)
        state.archive.liveShow.roomID = room.id
        state.storageAvailable = false
        engine.setParticipant(.claude, included: false)
        XCTAssertFalse(engine.enqueueScheduledMessage(roomID: room.id, text: "Later"))
        XCTAssertEqual(state.archive.rooms, [room])
        XCTAssertEqual(state.saves, 0)
        state.storageAvailable = true
        engine.setParticipant(.claude, included: false)
        XCTAssertTrue(engine.enqueueScheduledMessage(roomID: room.id, text: "Now"))
        XCTAssertEqual(state.archive.rooms[0].participants, [.codex])
        XCTAssertEqual(state.archive.rooms[0].entries.map(\.body), ["Now"])
    }

    func testCoHostsTakeTurnsUntilTheLimitAndTheShowCloses() async throws {
        let runner = ScriptedRunner()
        runner.script = { "Line from \($0.agent.rawValue)" }
        let broadcast = RecordingBroadcast()
        let (engine, state) = try makeEngine(runner: runner, broadcast: broadcast, stage: SilentStage())

        engine.start()
        XCTAssertTrue(active)
        XCTAssertTrue(broadcast.showInProgress)
        XCTAssertNotNil(engine.startedAt)
        try await waitUntil { !active }

        XCTAssertEqual(engine.turns, 2)
        XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex])
        XCTAssertTrue(runner.requests.allSatisfy { $0.access == .readOnly })
        XCTAssertEqual(engine.lastSpeaker, .codex)
        XCTAssertEqual(engine.subtitle, "Line from \(MemberID.codex.rawValue)")
        XCTAssertNil(engine.startedAt)
        XCTAssertFalse(broadcast.showInProgress)
        let room = try XCTUnwrap(state.archive.rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(room.entries.filter { $0.speaker == .assistant }.map(\.delivery), [.completed, .completed])
        XCTAssertTrue(room.entries.last?.body.contains("直播結束") == true)
        XCTAssertEqual(state.archive.liveShow.roomID, room.id)
    }

    func testViewerAndHostLinesNeedARunningShowAndStayWithinLimits() async throws {
        let runner = ScriptedRunner()
        runner.script = { [unowned runner] request in await runner.untilCancelled(request.id); throw CancellationError() }
        let broadcast = RecordingBroadcast()
        let stage = SilentStage()
        let (engine, state) = try makeEngine(runner: runner, broadcast: broadcast, stage: stage)
        XCTAssertFalse(engine.enqueueAudience("Too early", name: ""))

        engine.start()
        try await waitUntil { !runner.requests.isEmpty }
        XCTAssertFalse(engine.enqueueAudience(String(repeating: "x", count: 501), name: ""))
        XCTAssertTrue(engine.enqueueAudience("  A viewer question ", name: " "))
        XCTAssertFalse(engine.interject("   "))
        XCTAssertTrue(engine.interject("A host prompt"))
        XCTAssertEqual(reports.last, "已插話，下一位發言的 AI 會先處理。")

        engine.stop()
        try await waitUntil { !active }
        XCTAssertTrue(stage.stopped)
        XCTAssertEqual(runner.cancellations, [runner.requests[0].id])
        let room = try XCTUnwrap(state.archive.rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(room.entries.filter { $0.speaker == .user }.map(\.displayName), ["觀眾 · 匿名", LiveShowPolicy.hostDisplayName(userName: state.archive.settings.userName)])
        XCTAssertEqual(room.entries.first { $0.speaker == .assistant }?.delivery, .interrupted)
    }

    func testStopDuringBroadcastSetupClosesOnceEvenIfStartFinishesLate() async throws {
        let runner = ScriptedRunner()
        let broadcast = RecordingBroadcast()
        let (engine, _) = try makeEngine(runner: runner, broadcast: broadcast, stage: SilentStage())
        broadcast.onStart = { [weak engine] in
            engine?.stop()
            engine?.stop()
        }

        engine.start()
        try await waitUntil { !active }
        XCTAssertFalse(broadcast.showInProgress)
        XCTAssertEqual(broadcast.ends, 1)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testAnExhaustedQuotaEndsTheShowBeforeAnyRequest() async throws {
        let runner = ScriptedRunner()
        exhausted = [.claude]
        let (engine, _) = try makeEngine(runner: runner, hosts: [.claude], broadcast: RecordingBroadcast(), stage: SilentStage())

        engine.start()
        try await waitUntil { !active }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(engine.turns, 0)
        XCTAssertTrue(reports.contains { $0.contains("官方額度已用盡") })
    }

    func testBodiesTakeTheFloorInTurnAndHearEachOther() async throws {
        let hub = FakeBodyHub()
        var sessions: [MemberID: FakeBodySession] = [:]
        let broadcast = RecordingBroadcast()
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: [.claude, .codex], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 2),
            liveStage: LiveStageSettings(agentBodies: true)), root: root)
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: ScriptedRunner(), workspace: root, stage: { SilentStage() }, broadcast: broadcast,
            executor: { _ in .claude }, quotaExhausted: { _ in false },
            activity: activity, bodyExecutable: { URL(fileURLWithPath: "/bin/sh") },
            makeHub: { _ in hub },
            makeSession: { agent, _, _, _, _ in
                let session = FakeBodySession(agent: agent, hub: hub)
                sessions[agent] = session
                return session
            },
            report: { [unowned self] in reports.append($0) }))
        var changes = 0
        engine.onChange = { changes += 1 }

        engine.start()
        try await waitUntil { !active }

        XCTAssertEqual(engine.turns, 2)
        XCTAssertEqual(engine.lastSpeaker, .codex)
        XCTAssertEqual(engine.subtitle, "Body line from \(MemberID.codex.rawValue)")
        XCTAssertEqual(engine.bodyNotes[.codex], "Speaking")
        XCTAssertGreaterThan(changes, 0)
        XCTAssertEqual(broadcast.captions.count, 2)
        XCTAssertTrue(hub.stopped)
        XCTAssertNil(hub.floor)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertTrue(sessions.values.allSatisfy(\.stopped))
        // Each agent hears the other's line, never its own.
        let claudeLine = "Body line from \(MemberID.claude.rawValue)"
        XCTAssertTrue(sessions[.codex]?.sent.contains { $0.contains(claudeLine) } == true)
        XCTAssertFalse(sessions[.claude]?.sent.contains { $0.contains(claudeLine) } == true)
        let room = try XCTUnwrap(state.archive.rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(room.entries.filter { $0.speaker == .assistant }.map(\.agent), [.claude, .codex])
        XCTAssertTrue(room.entries.last?.body.contains("直播結束") == true)
        XCTAssertTrue(reports.isEmpty, "\(reports)")
    }
}
