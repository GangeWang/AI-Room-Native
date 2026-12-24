import Foundation
import XCTest
@testable import AIROOMCore

/// A stage that plays every line at once and records what it was asked.
@MainActor
final class SilentStage: LiveStagePerforming {
    private(set) var performed = 0
    private(set) var stopped = false
    var onPerform: (() async -> Void)?
    func drivesRig(_ agent: MemberID) -> Bool { false }
    func handOver(_ agent: MemberID) {}
    func takeBack(_ agent: MemberID) {}
    func stop() { stopped = true }
    func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async {
        performed += 1
        await onPerform?()
    }
    func resetAvatars() async {}
}

/// A broadcast that only records what went on air.
@MainActor
final class RecordingBroadcast: LiveBroadcasting {
    private(set) var showInProgress = false
    private(set) var captions: [String] = []
    private(set) var notes: [String] = []
    private(set) var speakers: [String] = []
    var onStart: (() -> Void)?
    var onOpening: (() -> Void)?
    private(set) var ends = 0
    func showStarted(_ settings: OBSSettings, topic: String) {
        onStart?()
        showInProgress = true
    }
    func waitForOpening() async { onOpening?() }
    func showEnded() {
        ends += 1
        showInProgress = false
    }
    func caption(speaker: String, line: String) async { captions.append(line) }
    func note(_ who: String, _ text: String) async { speakers.append(who); notes.append(text) }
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
    enum Behavior { case speak, failStart, timeout, notSent, failed, outOfQuota, noBody, staySilent, waitForStop, exit, exitBeforeTurn }
    struct StartupFailure: Error {}
    var behavior = Behavior.speak
    var onStart: (() -> Void)?
    var onTurn: (() async -> Void)?
    private(set) var starts = 0
    private(set) var pending: CheckedContinuation<AgentTurnOutcome, Never>?
    private(set) var timeouts: [TimeInterval] = []
    private(set) var sent: [String] = []
    private(set) var stopped = false
    private(set) var exitReason: String?
    var onExit: (@Sendable (String) -> Void)?
    var onNote: (@Sendable (String) -> Void)?

    init(agent: MemberID, hub: FakeBodyHub) {
        self.agent = agent
        self.hub = hub
    }

    func start() async throws {
        starts += 1
        onStart?()
        if behavior == .failStart { throw StartupFailure() }
    }
    func send(_ text: String) { sent.append(text) }
    func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
        sent.append(text)
        timeouts.append(timeout)
        await onTurn?()
        switch behavior {
        case .waitForStop:
            return await withCheckedContinuation { pending = $0 }
        case .timeout: return .completionUnconfirmed
        case .notSent: return .notSent
        case .exit, .exitBeforeTurn:
            exitReason = AgentNote.exited.text("3")
            return behavior == .exit ? .completionUnconfirmed : .notSent
        case .failed: return .failed("Fixture failed")
        case .outOfQuota: return .failed("You've hit your usage limit|1900000000")
        case .noBody:
            // Claude Code repeats this before every reply, then finishes the turn normally.
            onNote?(AgentNote.toolNotConnected.text("airoom-body", "failed"))
            await Task.yield()
            return .completed
        case .staySilent: return .completed
        case .speak, .failStart: break
        }
        hub.onStatus?(agent, "Speaking")
        hub.onSpeech?(agent, "Body line from \(agent.rawValue)", false)
        return .completed
    }
    func stop() {
        stopped = true
        let turn = pending
        pending = nil
        turn?.resume(returning: .completionUnconfirmed)
    }
}

@MainActor
final class LiveShowEngineTests: XCTestCase {
    private lazy var activity = ActivityState()
    private var active: Bool {
        get { activity.liveActive }
        set { activity.liveActive = newValue }
    }
    private var reports: [LiveReport] = []
    private var exhausted: Set<MemberID> = []
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-live-engine-\(UUID())", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEngine(runner: any CLITaskRunning, hosts: [MemberID] = [.claude, .codex],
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
        XCTAssertEqual(state.archive.rooms[0].entries.map(\.displayName), ["定時主持"])
        state.archive.rooms = []
        XCTAssertNotNil(engine.ensureLiveRoom())
        XCTAssertEqual(state.archive.rooms.map(\.title), ["直播間"])
    }

    func testAShowCannotStartWhileNothingCanBeSavedEvenWhenItsRoomExists() throws {
        let runner = ScriptedRunner(), broadcast = RecordingBroadcast()
        var started = 0
        broadcast.onStart = { started += 1 }
        let (engine, state) = try makeEngine(runner: runner, broadcast: broadcast, stage: SilentStage())
        let original = state.archive
        state.storageAvailable = false
        engine.start()
        XCTAssertFalse(engine.isRunning)
        XCTAssertEqual(started, 0)
        XCTAssertTrue(state.archive == original)
        XCTAssertTrue(reports.isEmpty)
    }

    func testLiveProgressStartsFreshForEverySpeakerAndClosesEachEntry() async throws {
        let runner = PausedStreamRunner()
        defer { runner.finish() }
        let (engine, state) = try makeEngine(runner: runner, broadcast: RecordingBroadcast(), stage: SilentStage())
        func entries() -> [RoomEntry] {
            state.archive.rooms.first(where: \.isLiveRoom)?.entries.filter { $0.speaker == .assistant } ?? []
        }
        engine.start()
        try await waitUntil { runner.call != nil }
        let first = try XCTUnwrap(runner.call)
        first.update("First long frame")
        try await waitUntil { entries().first?.body == "First long frame" }
        runner.finish("One")
        try await waitUntil { runner.call != nil }
        let second = try XCTUnwrap(runner.call)
        first.update("Late update for the previous speaker")
        second.update("茶")
        await Task { @MainActor in }.value
        XCTAssertEqual(entries().map(\.body), ["One", "茶"])
        runner.finish("Two")
        try await waitUntil { !active }
        XCTAssertEqual(entries().map(\.body), ["One", "Two"])
        XCTAssertEqual(entries().map(\.delivery), [.completed, .completed])
    }

    func testFailingToOpenTheHubLeavesNoTemporaryFolder() async throws {
        let temporary = root.appendingPathComponent("temporary", isDirectory: true)
        func folders() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: temporary.path) }
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: [.claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic"), liveStage: LiveStageSettings(agentBodies: true)), root: root)
        var created: [String] = []
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: ScriptedRunner(), workspace: root, temporaryFolder: temporary, stage: { SilentStage() },
            broadcast: RecordingBroadcast(), executor: { _ in .claude }, quotaExhausted: { _ in false }, activity: activity,
            bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in
                created = try folders()
                throw NativeCLIError.processFailed("Hub failed.")
            },
            makeSession: { _, _, _, _, _ in throw NativeCLIError.processFailed("No session.") },
            report: { [unowned self] in reports.append($0) }))
        engine.start()
        try await waitUntil { !active }
        XCTAssertEqual(created.count, 1)
        XCTAssertEqual(try folders(), [])
        guard case .bodyUnavailable? = reports.last else { return XCTFail("Unexpected report") }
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

    func testRolesOnAirFollowTheInterfaceWhileTheRoomKeepsItsOwn() async throws {
        for (language, onAir) in [(InterfaceLanguage.zhTW, ["觀眾", "觀眾 · Bo", "主持人 · 柑橘"]), (.english, ["Viewer", "Viewer · Bo", "Host · 柑橘"])] {
            let runner = ScriptedRunner()
            runner.script = { [unowned runner] request in await runner.untilCancelled(request.id); throw CancellationError() }
            let broadcast = RecordingBroadcast()
            let (engine, state) = try makeEngine(runner: runner, broadcast: broadcast, stage: SilentStage())
            state.archive.settings.language = language
            state.archive.settings.userName = "柑橘"
            engine.start()
            try await waitUntil { !runner.requests.isEmpty }
            XCTAssertTrue(engine.enqueueAudience("a", name: ""))
            try await waitUntil { broadcast.speakers.count == 1 }
            XCTAssertTrue(engine.enqueueAudience("b", name: "Bo"))
            try await waitUntil { broadcast.speakers.count == 2 }
            XCTAssertTrue(engine.interject("c"))
            try await waitUntil { broadcast.speakers.count == 3 }
            engine.stop()
            try await waitUntil { !active }
            XCTAssertEqual(broadcast.speakers, onAir)
            let room = try XCTUnwrap(state.archive.rooms.first(where: \.isLiveRoom))
            XCTAssertEqual(room.entries.filter { $0.speaker == .user }.map(\.displayName), ["觀眾 · 匿名", "觀眾 · Bo", "主持人 · 柑橘"])
        }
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
        defer { engine.stop() }
        XCTAssertFalse(engine.enqueueAudience(String(repeating: "x", count: 501), name: ""))
        guard case .invalidAudienceMessage(messageLimit: 500, nameLimit: 32)? = reports.last
        else { return XCTFail("Expected both viewer limits") }
        XCTAssertTrue(engine.enqueueAudience("  A viewer question ", name: " "))
        XCTAssertFalse(engine.interject("   "))
        guard case .invalidInterjection(limit: 2_000)? = reports.last else { return XCTFail("Expected the host limit") }
        XCTAssertTrue(engine.interject("A host prompt"))
        guard case .interjectionAccepted? = reports.last else { return XCTFail("Missing host confirmation") }

        engine.stop()
        try await waitUntil { !active }
        XCTAssertTrue(stage.stopped)
        XCTAssertEqual(runner.cancellations, [runner.requests[0].id])
        let room = try XCTUnwrap(state.archive.rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(room.entries.filter { $0.speaker == .user }.map(\.displayName), ["觀眾 · 匿名", LiveShowPolicy.hostDisplayName(userName: state.archive.settings.userName)])
        XCTAssertEqual(room.entries.first { $0.speaker == .assistant }?.delivery, .interrupted)
    }

    func testRejectedInputStaysOutOfNotesTranscriptAndNextPrompt() async throws {
        let runner = ScriptedRunner()
        runner.script = { [unowned runner] request in await runner.untilCancelled(request.id); throw CancellationError() }
        let broadcast = RecordingBroadcast()
        let (engine, state) = try makeEngine(runner: runner, broadcast: broadcast, stage: SilentStage())
        engine.start()
        defer { engine.stop() }
        try await waitUntil { !runner.requests.isEmpty }
        let before = state.archive
        let saves = state.saves
        let sample = "PASSWORD=correcthorse9"
        XCTAssertFalse(engine.enqueueAudience(sample, name: "Viewer"))
        XCTAssertFalse(engine.interject(sample))
        XCTAssertEqual(reports.count, 2)
        for report in reports {
            guard case .inputRejected(PrivacyError.sensitivePrompt) = report else { return XCTFail("Expected original reason") }
        }
        XCTAssertTrue(state.archive == before)
        XCTAssertEqual(state.saves, saves)
        engine.stop()
        try await waitUntil { !active }
        XCTAssertTrue(broadcast.notes.isEmpty)
        XCTAssertTrue(broadcast.captions.isEmpty)
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertFalse(runner.requests.contains { $0.prompt.contains(sample) })
        XCTAssertFalse(state.archive.rooms[0].entries.contains { $0.body.contains(sample) })
    }

    /// The next line is written while one is spoken. Past the time limit that line is still spoken, but a
    /// cut-in that would need a new one ends the show instead.
    func testNoLineIsWrittenAgainPastTheTimeLimit() async throws {
        for cutsIn in [false, true] {
            reports = []
            let runner = ScriptedRunner(), stage = SilentStage(), broadcast = RecordingBroadcast()
            var clock = Date.now
            let state = try SealedState(SavedState(
                rooms: [TeamRoom(title: "Fixture live room", participants: [.claude, .codex], isLiveRoom: true)],
                liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 6, maxDurationMinutes: 10),
                liveStage: LiveStageSettings(speechEnabled: true, agentBodies: false)), root: root)
            var services = LiveShowServices(
                runner: runner, workspace: root, stage: { stage }, broadcast: broadcast,
                executor: { _ in .claude }, quotaExhausted: { _ in false }, activity: activity, bodyExecutable: { nil },
                makeHub: { _ in throw NativeCLIError.processFailed("No bodies in this test.") },
                makeSession: { _, _, _, _, _ in throw NativeCLIError.processFailed("No bodies in this test.") },
                report: { [unowned self] in reports.append($0) })
            services.now = { clock }
            let engine = LiveShowEngine(state: state, services: services)
            stage.onPerform = {
                guard stage.performed == 1 else { return }
                for _ in 0..<500 where runner.requests.count < 2 { try? await Task.sleep(nanoseconds: 10_000_000) }
                clock += 10 * 60
                if cutsIn { XCTAssertTrue(engine.interject("Fixture cut-in")) }
            }
            engine.start()
            try await waitUntil { !active }
            XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex], "Cut in: \(cutsIn)")
            XCTAssertEqual(engine.turns, cutsIn ? 1 : 2)
            XCTAssertEqual(broadcast.ends, 1)
            let entries = state.archive.rooms[0].entries
            XCTAssertEqual(entries.filter { $0.speaker == .assistant }.map(\.delivery), cutsIn ? [.completed] : [.completed, .completed])
            XCTAssertEqual(entries.contains { $0.body == "Fixture cut-in" }, cutsIn, "What the host said stays in the room")
        }
    }

    func testInvalidStartKeepsHostAndTopicRefusalsDistinct() throws {
        let runner = ScriptedRunner()
        let broadcast = RecordingBroadcast()
        let (engine, state) = try makeEngine(runner: runner, hosts: [], broadcast: broadcast, stage: SilentStage())
        engine.start()
        guard case .noHosts? = reports.last else { return XCTFail("Expected no hosts") }
        engine.setParticipant(.claude, included: true)
        engine.updateConfig { $0.topic = " " }
        engine.start()
        guard case .topicRequired? = reports.last else { return XCTFail("Expected a missing topic") }
        XCTAssertEqual(reports.count, 2)
        XCTAssertFalse(engine.isRunning)
        XCTAssertTrue(state.archive.rooms[0].entries.isEmpty)
        XCTAssertFalse(broadcast.showInProgress)
        XCTAssertTrue(runner.requests.isEmpty)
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
        XCTAssertEqual(reports.count, 1)
        guard case .quotaExhausted(.claude)? = reports.first else { return XCTFail("Missing quota owner") }
    }

    // Only the executable check uses this path. The fake session never launches a process.
    private func runBody(_ behavior: FakeBodySession.Behavior, maxTurns: Int = 2) async throws
        -> (LiveShowEngine, FakeBodySession, RecordingBroadcast) {
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture", participants: [.claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: maxTurns),
            liveStage: LiveStageSettings(agentBodies: true)), root: root)
        let index = try XCTUnwrap(state.archive.members.firstIndex { $0.agent == .claude })
        state.archive.members[index].name = "Fixture 乙"
        let hub = FakeBodyHub()
        let body = FakeBodySession(agent: .claude, hub: hub)
        body.behavior = behavior
        let broadcast = RecordingBroadcast()
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: ScriptedRunner(), workspace: root, stage: { SilentStage() }, broadcast: broadcast,
            executor: { _ in .claude }, quotaExhausted: { _ in false },
            activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in hub }, makeSession: { _, _, _, _, _ in body },
            report: { [unowned self] in reports.append($0) }))
        engine.start()
        if behavior == .waitForStop {
            try await waitUntil { body.pending != nil }
            XCTAssertEqual(hub.floor, .claude)
            engine.stop()
        }
        try await waitUntil { !active }
        XCTAssertEqual(broadcast.ends, 1)
        XCTAssertTrue(hub.stopped)
        XCTAssertNil(hub.floor)
        XCTAssertTrue(broadcast.captions.isEmpty)
        XCTAssertTrue(engine.subtitle.isEmpty)
        XCTAssertFalse(state.archive.rooms[0].entries.contains { $0.speaker == .assistant })
        return (engine, body, broadcast)
    }

    func testBodyAgentFailureKeepsDisplayNameAndOriginalError() async throws {
        let (engine, body, _) = try await runBody(.failStart)
        guard case let .agentFailed(name, error)? = reports.first else { return XCTFail("Missing startup failure") }
        XCTAssertTrue(error is FakeBodySession.StartupFailure)
        XCTAssertEqual(name, "Fixture 乙")
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(engine.turns, 0)
        XCTAssertTrue(body.timeouts.isEmpty)
    }

    func testBodyTurnTimeoutMatchesTheSessionDeadlineAndSpeaker() async throws {
        let (engine, body, _) = try await runBody(.timeout)
        guard case let .turnTimedOut(name, seconds)? = reports.first else { return XCTFail("Missing timeout") }
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(name, "Fixture 乙")
        XCTAssertEqual(seconds, 240)
        XCTAssertEqual(body.timeouts, [TimeInterval(seconds)])
        XCTAssertEqual(engine.turns, 0)
        XCTAssertTrue(body.stopped)
    }

    func testStoppingDuringBodyTurnDoesNotReportTimeout() async throws {
        let (engine, body, _) = try await runBody(.waitForStop)
        XCTAssertTrue(body.stopped)
        XCTAssertNil(body.pending)
        XCTAssertEqual(body.timeouts, [240])
        XCTAssertEqual(engine.turns, 0)
        XCTAssertTrue(reports.isEmpty, "Stopping a pending turn must not report a timeout: \(reports)")
    }

    func testUnsentBodyTurnStopsWithTheSameDeadlineAsAnUnconfirmedTurn() async throws {
        let (engine, body, _) = try await runBody(.notSent)
        guard case let .turnTimedOut(name, seconds)? = reports.first else { return XCTFail("Missing timeout") }
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(name, "Fixture 乙")
        XCTAssertEqual(seconds, 240)
        XCTAssertEqual(body.timeouts, [240])
        XCTAssertEqual(engine.turns, 0)
        XCTAssertTrue(body.stopped)
    }

    func testAProgramThatQuitIsNotReportedAsTakingTooLong() async throws {
        for behavior in [FakeBodySession.Behavior.exit, .exitBeforeTurn] {
            reports = []
            let (engine, body, _) = try await runBody(behavior)
            guard case let .agentExited(name, reason)? = reports.first else { return XCTFail("\(behavior): \(reports)") }
            XCTAssertEqual(reports.count, 1)
            XCTAssertEqual(name, "Fixture 乙")
            XCTAssertEqual(reason, "exited (3)")
            XCTAssertEqual(engine.turns, 0)
            XCTAssertTrue(body.stopped)
        }
    }

    func testFailedBodyResponseEndsTheTurnWithoutTimingOut() async throws {
        let (engine, body, _) = try await runBody(.failed)
        XCTAssertEqual(engine.turns, 2)
        XCTAssertEqual(body.timeouts, [240, 240])
        XCTAssertEqual(engine.bodyNotes[.claude], .turnFailed(reason: "Fixture failed"))
        XCTAssertFalse(reports.contains { if case .turnTimedOut = $0 { true } else { false } }, "\(reports)")
        XCTAssertTrue(body.stopped)
    }

    func testAShowNobodyCanSpeakInStopsAndSaysWhy() async throws {
        let noBody = AgentNote.toolNotConnected.text("airoom-body", "failed")
        for (behavior, cause, note) in [(FakeBodySession.Behavior.failed, "Fixture failed", LiveBodyNote.turnFailed(reason: "Fixture failed")),
                                        (.noBody, noBody, .received(noBody))] {
            reports = []
            let (engine, body, _) = try await runBody(behavior, maxTurns: 80)
            guard case let .nobodyCanSpeak(name, reason)? = reports.first else { XCTFail("\(behavior): \(reports)"); continue }
            XCTAssertEqual(reports.count, 1)
            XCTAssertEqual(name, "Fixture 乙")
            XCTAssertEqual(reason, cause)
            XCTAssertEqual(engine.turns, 2, "One lost turn is not enough to end a show")
            XCTAssertEqual(engine.bodyNotes[.claude], note)
            XCTAssertTrue(body.stopped)
        }
    }

    func testAnAgentOutOfQuotaEndsTheShowAtOnce() async throws {
        let (engine, body, _) = try await runBody(.outOfQuota, maxTurns: 80)
        guard case .quotaExhausted(.claude)? = reports.first else { return XCTFail("\(reports)") }
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(body.timeouts.count, 1)
        XCTAssertEqual(engine.turns, 0)
        XCTAssertEqual(engine.bodyNotes[.claude], .turnFailed(reason: "You've hit your usage limit|1900000000"))
        XCTAssertTrue(body.stopped)
    }

    func testChoosingToStayQuietNeverEndsTheShow() async throws {
        let (engine, _, _) = try await runBody(.staySilent, maxTurns: 6)
        XCTAssertEqual(engine.turns, 6)
        XCTAssertEqual(engine.bodyNotes[.claude], .silentTurn)
        XCTAssertTrue(reports.isEmpty, "\(reports)")
    }

    func testSilentBodyTurnStaysOffAirAndSessionNotesRemainDistinct() async throws {
        let (engine, body, _) = try await runBody(.staySilent)
        XCTAssertEqual(engine.turns, 2)
        XCTAssertEqual(engine.bodyNotes[.claude], .silentTurn)
        XCTAssertTrue(reports.isEmpty)
        body.onNote?("Fixture\nnote")
        try await waitUntil { engine.bodyNotes[.claude] == .received("Fixture\nnote") }
        body.onExit?("Finished")
        try await waitUntil { engine.bodyNotes[.claude] == .agentExited(name: "Fixture 乙", reason: "Finished") }
        XCTAssertTrue(engine.subtitle.isEmpty)
    }

    /// The member page still allows switching programs while OBS is opening the show.
    private func runSwitching(from first: Executor, to second: Executor) async throws -> (bodies: Int, lines: Int) {
        var program = first, bodies = 0
        let runner = ScriptedRunner(), broadcast = RecordingBroadcast(), hub = FakeBodyHub()
        broadcast.onOpening = { program = second }
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: [.claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 2),
            liveStage: LiveStageSettings(agentBodies: true)), root: root)
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: runner, workspace: root, stage: { SilentStage() }, broadcast: broadcast,
            executor: { _ in program }, quotaExhausted: { _ in false },
            activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in hub },
            makeSession: { agent, _, _, _, _ in
                bodies += 1
                return FakeBodySession(agent: agent, hub: hub)
            },
            report: { [unowned self] in reports.append($0) }))
        engine.start()
        try await waitUntil { !active }
        XCTAssertEqual(engine.turns, 2)
        XCTAssertTrue(reports.isEmpty, "\(reports)")
        return (bodies, runner.requests.count)
    }

    func testAHostSwitchedDuringTheOpeningIsPlayedByTheProgramItNowRunsOn() async throws {
        let away = try await runSwitching(from: .claude, to: .deepseek)
        XCTAssertEqual(away.bodies, 0, "DeepSeek cannot stay running with a body")
        XCTAssertGreaterThan(away.lines, 0)
        let back = try await runSwitching(from: .deepseek, to: .codex)
        XCTAssertEqual(back.bodies, 1)
        XCTAssertEqual(back.lines, 0)
    }

    /// The member page stays usable during a show, and nobody can be given a body halfway through.
    func testAHostEnabledDuringABodyShowWaitsForTheNextOne() async throws {
        let hub = FakeBodyHub(), broadcast = RecordingBroadcast()
        var saved = SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: [.claude, .codex], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 3),
            liveStage: LiveStageSettings(agentBodies: true))
        let late = try XCTUnwrap(saved.members.firstIndex { $0.agent == .codex })
        saved.members[late].enabled = false
        let state = try SealedState(saved, root: root)
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: ScriptedRunner(), workspace: root, stage: { SilentStage() }, broadcast: broadcast,
            executor: { _ in .claude },
            quotaExhausted: { _ in state.archive.members[late].enabled = true; return false },
            activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in hub }, makeSession: { agent, _, _, _, _ in FakeBodySession(agent: agent, hub: hub) },
            report: { [unowned self] in reports.append($0) }))
        engine.start()
        try await waitUntil { !active }
        XCTAssertTrue(state.archive.members[late].enabled)
        XCTAssertEqual(engine.turns, 3)
        XCTAssertEqual(engine.lastSpeaker, .claude)
        XCTAssertTrue(reports.isEmpty, "\(reports)")
    }

    /// Three hosts; only the ones in `speaking` can be heard. `edit` runs as each turn begins and may switch
    /// members on or off, as the member page allows during a show.
    private func runThree(speaking: Set<MemberID>, maxTurns: Int = 6,
                          edit: @escaping (_ turn: Int, _ enable: (MemberID, Bool) -> Void) -> Void = { _, _ in })
        async throws -> [MemberID] {
        reports = []
        let hosts: [MemberID] = [.claude, .codex, MemberID(rawValue: "third")]
        var saved = SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: hosts, isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: maxTurns),
            liveStage: LiveStageSettings(agentBodies: true))
        saved.members.append(MemberCard(agent: hosts[2], executor: .claude, name: "Third"))
        let state = try SealedState(saved, root: root), hub = FakeBodyHub()
        var spoke: [MemberID] = []
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: ScriptedRunner(), workspace: root, stage: { SilentStage() }, broadcast: RecordingBroadcast(),
            executor: { _ in .claude }, quotaExhausted: { _ in false },
            activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in hub },
            makeSession: { agent, _, _, _, _ in
                let session = FakeBodySession(agent: agent, hub: hub)
                session.behavior = speaking.contains(agent) ? .speak : .failed
                session.onTurn = {
                    spoke.append(agent)
                    edit(spoke.count) { member, on in
                        for index in state.archive.members.indices where state.archive.members[index].agent == member {
                            state.archive.members[index].enabled = on
                        }
                    }
                }
                return session
            },
            report: { [unowned self] in reports.append($0) }))
        engine.start()
        try await waitUntil { !active }
        XCTAssertEqual(engine.turns, spoke.count)
        return spoke
    }

    /// Switching off the last speaker starts the rotation over, so the first host can lose two turns
    /// before the third gets any.
    func testAShowGoesOnWhileAnyHostCanStillSpeak() async throws {
        let third = MemberID(rawValue: "third")
        let steady = try await runThree(speaking: [third])
        XCTAssertEqual(steady, [.claude, .codex, third, .claude, .codex, third])
        XCTAssertTrue(reports.isEmpty, "\(reports)")
        let switchedOff = try await runThree(speaking: [third]) { turn, enable in
            if turn == 2 { enable(.codex, false) }
        }
        XCTAssertEqual(switchedOff, [.claude, .codex, .claude, third, .claude, third])
        XCTAssertTrue(reports.isEmpty, "\(reports)")
        let switchedBack = try await runThree(speaking: [third]) { turn, enable in
            if turn == 2 || turn == 3 { enable(.codex, turn == 3) }
        }
        XCTAssertEqual(switchedBack, [.claude, .codex, .claude, .codex, third, .claude])
        XCTAssertTrue(reports.isEmpty, "\(reports)")
    }

    func testAShowEndsOnceEveryHostLeftHasLostATurn() async throws {
        let everyone = try await runThree(speaking: [], maxTurns: 80)
        XCTAssertEqual(everyone, [.claude, .codex, MemberID(rawValue: "third")])
        guard case .nobodyCanSpeak(name: "Third", reason: _)? = reports.first else { return XCTFail("\(reports)") }
        XCTAssertEqual(reports.count, 1)
        let leftAlone = try await runThree(speaking: [], maxTurns: 80) { turn, enable in
            if turn == 2 { for other in [.codex, MemberID(rawValue: "third")] { enable(other, false) } }
        }
        XCTAssertEqual(leftAlone, [.claude, .codex, .claude], "The host left alone gets a second try")
        guard case .nobodyCanSpeak? = reports.first else { return XCTFail("\(reports)") }
        XCTAssertEqual(reports.count, 1)
    }

    /// Hosts start one after another, and the member page can switch the next one meanwhile.
    func testEveryHostKeepsTheProgramTheShowOpenedWith() async throws {
        let hub = FakeBodyHub(), broadcast = RecordingBroadcast(), runner = ScriptedRunner()
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: [.codex, .claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 2),
            liveStage: LiveStageSettings(agentBodies: true)), root: root)
        var recordings = 0, made: [Executor] = []
        broadcast.onStart = { recordings += 1 }
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: runner, workspace: root, stage: { SilentStage() }, broadcast: broadcast,
            executor: { state.archive.executor(of: $0) }, quotaExhausted: { _ in false },
            activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in hub },
            makeSession: { agent, _, _, _, _ in
                made.append(state.archive.executor(of: agent))
                let session = FakeBodySession(agent: agent, hub: hub)
                session.onStart = { if agent == .codex { state.archive.setExecutor(.deepseek, for: .claude) } }
                return session
            },
            report: { [unowned self] in reports.append($0) }))
        engine.start()
        try await waitUntil { !active }
        XCTAssertEqual(state.archive.executor(of: .claude), .deepseek)
        XCTAssertEqual(made, [.codex, .claude])
        XCTAssertEqual(engine.turns, 2)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(recordings, 1)
        XCTAssertEqual(broadcast.ends, 1)
        XCTAssertTrue(reports.isEmpty, "\(reports)")
    }

    func testNoHostStartsWhenAnotherCannotTakePart() async throws {
        let hub = FakeBodyHub(), broadcast = RecordingBroadcast()
        let first = FakeBodySession(agent: .codex, hub: hub)
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: [.codex, .claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 2),
            liveStage: LiveStageSettings(agentBodies: true)), root: root)
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: ScriptedRunner(), workspace: root, stage: { SilentStage() }, broadcast: broadcast,
            executor: { _ in .claude }, quotaExhausted: { _ in false },
            activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in hub },
            makeSession: { agent, _, _, _, _ in
                if agent == .claude { throw FakeBodySession.StartupFailure() }
                return first
            },
            report: { [unowned self] in reports.append($0) }))
        engine.start()
        try await waitUntil { !active }
        guard case .agentFailed? = reports.first else { return XCTFail("\(reports)") }
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(first.starts, 0)
        XCTAssertTrue(first.stopped)
        XCTAssertEqual(engine.turns, 0)
        XCTAssertEqual(broadcast.ends, 1)
    }

    func testOnlyProgramsThatStayRunningGetABodySession() throws {
        // A program that can be found is still refused.
        let settings = NativeSettings(deepseekPath: CommandLine.arguments[0])
        let launch = MCPServerLaunch(command: "/fixture/airoom-body", arguments: [], environment: [:])
        for executor in [Executor.deepseek, .antigravity, .zcode, .unavailable] {
            XCTAssertThrowsError(try LiveBodyServices.agentSession(executor: executor, cwd: root, launch: launch,
                                                                   model: "", effort: "", settings: settings)) {
                XCTAssertEqual($0.localizedDescription, FailureNote.bodyUnsupported.text(executor.rawValue))
            }
        }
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
            activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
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
        // Captions go out on their own tasks, so they may land just after the show ends.
        try await waitUntil { !active && broadcast.captions.count == 2 }

        XCTAssertEqual(engine.turns, 2)
        XCTAssertEqual(engine.lastSpeaker, .codex)
        XCTAssertEqual(engine.subtitle, "Body line from \(MemberID.codex.rawValue)")
        XCTAssertEqual(engine.bodyNotes[.codex], .received("Speaking"))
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
