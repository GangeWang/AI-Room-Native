import Foundation
import XCTest
import AIROOMAppleStage
import AIROOMCore

/// Drive the production Core entry points directly. Only the external services are fakes.
@MainActor
final class LiveSessionTests: XCTestCase {
    @MainActor private final class Voice: SpeechPlaying {
        var lines: [String] = []
        var stops = 0
        func stop() { stops += 1 }
        func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
                   onMouth: @escaping (Double) async -> Void) async {
            lines.append(text)
            await onMouth(0.4)
            await onMouth(0)
        }
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("show-\(UUID())")
    private let voice = Voice()
    private let activity = ActivityState()
    private var stageRequests = 0

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func makeSession(client: TestOBS, runner: FakeCLIRunner, record: Bool,
                             openingLimit: Duration = .seconds(10))
        throws -> (LiveSession, OBSShowDirector, ArchiveState, AccountQuotas) {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let state = ArchiveState(persistence: store, runner: runner)
        let settings = LiveStageSettings(speechEnabled: true, vtsEnabled: false, agentBodies: false,
                                         obs: OBSSettings(enabled: record, output: .record))
        state.acceptLoadedState(SavedState(
            rooms: [TeamRoom(title: "Live", participants: [.claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture", turnDelaySeconds: 0, maxTurns: 2), liveStage: settings))
        let quotas = AccountQuotas(state: state, reader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let director = OBSShowDirector(client: client, applicationAudioID: nil, openingLimit: openingLimit,
                                       writeBackground: { _, _ in "" })
        let stage = LiveStageDirector(speech: voice)
        let session = LiveSession(state: state, activity: activity, quotas: quotas, runner: runner, workspace: root,
                                  obs: director, stage: { [weak self] in
                                      self?.stageRequests += 1
                                      return stage
                                  }, bodyExecutable: { nil })
        return (session, director, state, quotas)
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < limit else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testIdleStopDoesNotOpenStageAndRehearsalSharesTheShowVoice() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "Live line")))])
        let (session, obs, _, _) = try makeSession(client: TestOBS(), runner: runner, record: false)
        session.engine.stop()
        XCTAssertFalse(session.engine.isRunning)
        XCTAssertFalse(obs.showInProgress)
        XCTAssertEqual(stageRequests, 0)
        XCTAssertEqual(voice.stops, 0)
        session.setup.rehearseStage(.claude, script: "Rehearsal")
        try await waitFor { !self.voice.lines.isEmpty }
        XCTAssertEqual(voice.lines, ["Rehearsal"])
        XCTAssertTrue(runner.requests.isEmpty)

        session.engine.start()
        XCTAssertTrue(session.engine.isRunning)
        session.setup.rehearseStage(.claude, script: "Blocked")
        try await waitFor { !session.engine.isRunning }
        XCTAssertEqual(voice.lines, ["Rehearsal", "Live line", "Live line"])
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertEqual(session.engine.subtitle, "Live line")
        XCTAssertFalse(activity.anythingRunning)
    }

    func testDirectDoubleStopPreservesAnExistingRecordingAndCancelsOnlyOnce() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "late")), waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let client = TestOBS(recording: true)
        let (session, obs, _, _) = try makeSession(client: client, runner: runner, record: true)
        defer { session.engine.stop() }
        session.engine.start()
        try await waitFor {
            let checked = await client.received("GetRecordStatus")
            return checked && !runner.requests.isEmpty
        }
        XCTAssertTrue(obs.snapshot.showInProgress)
        session.engine.stop()
        session.engine.stop()
        try await waitFor { !session.engine.isRunning && !obs.snapshot.showInProgress }
        let stops = await client.receivedCount("StopRecord")
        let recording = await client.active(.record)
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(recording)
        XCTAssertEqual(voice.stops, 1)
        XCTAssertEqual(runner.cancellations, runner.requests.map(\.id))
        XCTAssertEqual(session.engine.liveRoom?.entries.filter { $0.delivery == .interrupted }.count, 1)
    }

    /// OBS stops answering at `request`; the show speaks after the limit and OBS recovers later.
    private func runThroughStuckOpening(_ request: String, stopsBeforeRecovery: Bool)
        async throws -> (starts: Int, stops: Int, recording: Bool) {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "late")), waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let client = TestOBS(pauseOn: request)
        let (session, obs, _, _) = try makeSession(client: client, runner: runner, record: true,
                                                   openingLimit: .milliseconds(100))
        defer { session.engine.stop() }
        session.engine.start()
        try await waitFor { await client.received(request) }
        XCTAssertTrue(runner.requests.isEmpty)
        try await waitFor { !runner.requests.isEmpty }
        XCTAssertEqual(obs.lastWarning, .openingDelayed)
        if stopsBeforeRecovery {
            session.engine.stop()
            try await waitFor { !session.engine.isRunning }
            XCTAssertTrue(obs.showInProgress)
            await client.release(request)
        } else {
            await client.release(request)
            try await waitFor { obs.outputStatus == .active([.record]) }
            session.engine.stop()
        }
        try await waitFor { !session.engine.isRunning && !obs.showInProgress }
        return (await client.receivedCount("StartRecord"), await client.receivedCount("StopRecord"),
                await client.active(.record))
    }

    func testRecordingThatStartsAfterTheOpeningLimitIsStoppedWithTheShow() async throws {
        let result = try await runThroughStuckOpening("SetCurrentProgramScene", stopsBeforeRecovery: false)
        XCTAssertEqual(result.starts, 1)
        XCTAssertEqual(result.stops, 1)
        XCTAssertFalse(result.recording)
    }

    func testShowStoppedDuringAStuckOpeningNeverStartsRecording() async throws {
        let result = try await runThroughStuckOpening("SetCurrentProgramScene", stopsBeforeRecovery: true)
        XCTAssertEqual(result.starts, 0)
        XCTAssertEqual(result.stops, 0)
        XCTAssertFalse(result.recording)
    }

    func testRecordingRequestedBeforeTheStopButAcceptedLaterIsStillStopped() async throws {
        let result = try await runThroughStuckOpening("StartRecord", stopsBeforeRecovery: true)
        XCTAssertEqual(result.starts, 1)
        XCTAssertEqual(result.stops, 1)
        XCTAssertFalse(result.recording)
    }

    func testStopTargetsReadTheSameLiveActivityWithoutStores() throws {
        let runner = FakeCLIRunner([:])
        let (live, _, state, quotas) = try makeSession(client: TestOBS(), runner: runner, record: false)
        let desk = DeskEngine(state: state, services: DeskServices(runner: runner, workspace: root, activity: activity))
        let lounge = LoungeSession(state: state, services: LoungeRoomServices(
            runner: runner, workspace: root, activity: activity))
        let table = lounge.makeRoundtable()
        let legacy = LegacyProjectEngine(state: state, services: LegacyProjectServices(runner: runner, activity: activity))
        let project = ProjectSession(state: state, runner: runner, workspace: root, activity: activity, quotas: quotas,
                                     lounge: lounge, report: { _ in }, progress: { _ in }, notify: { _ in })
        let targets: [any StoppableWork] = [desk, lounge, table, legacy, project.coordinator, live.engine]
        let flags: [(Bool) -> Void] = [
            { [activity] in activity.busyAgents = $0 ? [.claude] : [] },
            { [activity] in activity.roomRunning = $0 },
            { [activity] in activity.roundtableRunning = $0 },
            { [activity] in activity.projectBusy = $0 },
            { [activity] in activity.flowRunning = $0 },
            { [activity] in activity.liveActive = $0 }
        ]
        for (index, flag) in flags.enumerated() {
            flag(true)
            XCTAssertEqual(targets.indices.filter { targets[$0].isRunning }, [index])
            flag(false)
        }
        var flushed = 0
        Workstation.stopAll(desk: desk, lounge: lounge, roundtable: table, legacy: legacy,
                            project: project.coordinator, live: live.engine, finishCommands: { flushed += 1 })
        XCTAssertEqual(flushed, 1)
        XCTAssertEqual(stageRequests, 0)
        XCTAssertTrue(runner.requests.isEmpty)
    }
}
