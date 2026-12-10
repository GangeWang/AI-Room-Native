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
    func showStarted(_ settings: OBSSettings, topic: String) { showInProgress = true }
    func showEnded() { showInProgress = false }
    func caption(speaker: String, line: String) async { captions.append(line) }
    func note(_ who: String, _ text: String) async { notes.append(text) }
}

@MainActor
final class LiveShowEngineTests: XCTestCase {
    private var active = false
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
            isActive: { [unowned self] in active }, setActive: { [unowned self] in active = $0 },
            roomRunning: { false }, bodyExecutable: { nil },
            makeHub: { _ in throw NativeCLIError.processFailed("No bodies in this test.") },
            makeSession: { _, _, _, _, _ in throw NativeCLIError.processFailed("No bodies in this test.") },
            report: { [unowned self] in reports.append($0) }))
        return (engine, state)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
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
}
