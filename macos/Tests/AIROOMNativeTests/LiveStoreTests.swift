import Combine
import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class LiveStoreTests: XCTestCase {
    @MainActor func testOBSControllerPublishesWholeDirectorSnapshots() async throws {
        let client = TestOBS()
        let obs = OBSController(client: client)
        var snapshots: [OBSShowDirector.Snapshot] = []
        let token = obs.$snapshot.sink { value in
            XCTAssertEqual(value, obs.director.snapshot)
            snapshots.append(value)
        }
        defer { token.cancel() }
        XCTAssertEqual(snapshots.first?.connection, .off)
        await obs.connect(OBSSettings(enabled: true, output: .record))
        XCTAssertTrue(obs.isConnected)
        XCTAssertTrue(snapshots.contains { $0.connection == .connecting })
        XCTAssertEqual(snapshots.last, obs.snapshot)
        await obs.disconnect()
        XCTAssertEqual(snapshots.last?.connection, .off)
        XCTAssertEqual(snapshots.last, obs.director.snapshot)
    }

    @MainActor
    func testStopCancelsActiveReplyAndOnlyStopsItsOwnRecording() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "Unused final reply")),
                                                 waitsForRelease: true, partial: "This partial line never aired.")])
        let client = TestOBS()
        let obs = OBSController(client: client)
        let fixture = try Fixture(runner: runner, obs: obs, stage: LiveStageSettings(
            agentBodies: false, obs: OBSSettings(enabled: true, output: .record)))
        let live = fixture.live
        defer { live.stopLiveShow() }

        live.startLiveShow()
        XCTAssertTrue(live.liveActive)
        XCTAssertTrue(fixture.activity.anythingRunning)
        try await waitFor {
            let recording = await client.active(.record)
            return !runner.requests.isEmpty && recording
        }
        let request = try XCTUnwrap(runner.requests.first)

        live.liveAudienceDraft = "  A viewer question "
        live.liveAudienceName = " "
        live.enqueueLiveAudienceMessage()
        live.liveHostDraft = "  A host prompt "
        live.interjectLive()
        XCTAssertFalse(live.enqueueScheduledMessage(roomID: UUID(), text: "Wrong room"))
        let roomID = try XCTUnwrap(live.liveRoom?.id)
        XCTAssertTrue(live.enqueueScheduledMessage(roomID: roomID, text: "A scheduled prompt"))
        XCTAssertTrue(runner.cancellations.isEmpty)
        XCTAssertEqual(live.liveAudienceDraft, "")
        XCTAssertEqual(live.liveHostDraft, "")

        live.stopLiveShow()
        live.stopLiveShow()
        try await waitFor { !live.liveActive && !obs.showInProgress }
        XCTAssertNil(live.liveStartedAt)
        XCTAssertFalse(fixture.activity.anythingRunning)
        XCTAssertEqual(runner.cancellations, [request.id])
        let recordStops = await client.receivedCount("StopRecord")
        let recording = await client.active(.record)
        let startedStreaming = await client.received("StartStream")
        XCTAssertEqual(recordStops, 1)
        XCTAssertFalse(recording)
        XCTAssertFalse(startedStreaming)
        let savedRoom = try XCTUnwrap(try fixture.persistence.load().rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(savedRoom.entries.filter { $0.speaker == .user }.map(\.body),
                       ["A viewer question", "A host prompt", "A scheduled prompt"])
        XCTAssertEqual(savedRoom.entries.first(where: { $0.speaker == .user })?.displayName, "觀眾 · 匿名")
        XCTAssertEqual(savedRoom.entries.first(where: { $0.speaker == .assistant })?.delivery, .interrupted)
        XCTAssertFalse(savedRoom.entries.contains { $0.body == "This partial line never aired." })
        XCTAssertTrue(savedRoom.entries.last?.body.contains("直播結束") == true)
    }

    @MainActor
    func testOnlyUnacceptedLiveCancellationCanBeRetried() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "late")),
                                                  waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let client = TestOBS()
        let obs = OBSController(client: client)
        let fixture = try Fixture(runner: runner, obs: obs, stage: LiveStageSettings(
            agentBodies: false, obs: OBSSettings(enabled: true, output: .record)))
        let live = fixture.live
        defer { live.stopLiveShow() }
        live.startLiveShow()
        try await waitFor {
            let recording = await client.active(.record)
            return !runner.requests.isEmpty && recording
        }
        let id = try XCTUnwrap(runner.requests.first?.id)
        runner.declineNextCancellation()
        live.stopLiveShow()
        XCTAssertEqual(runner.cancellations, [id])
        live.stopLiveShow()
        live.stopLiveShow()
        // Check the synchronous retries before waiting for teardown. If the retry
        // never reached the runner, only the test's deferred release can unblock it.
        XCTAssertEqual(runner.cancellations, [id, id])
        guard runner.cancellations.count == 2 else { return }
        try await waitFor { !live.liveActive && !obs.showInProgress }
        XCTAssertEqual(runner.cancellations, [id, id])
        let stops = await client.receivedCount("StopRecord")
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.delivery == .interrupted }.count, 1)
    }

    @MainActor
    func testIdleStopDoesNotAffectTheNextShow() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "unused")),
                                                  waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let client = TestOBS()
        let obs = OBSController(client: client)
        let fixture = try Fixture(runner: runner, obs: obs, stage: LiveStageSettings(
            agentBodies: false, obs: OBSSettings(enabled: true, output: .record)))
        let live = fixture.live
        defer { live.stopLiveShow() }
        live.stopLiveShow()
        live.stopLiveShow()
        let idleStops = await client.receivedCount("StopRecord")
        XCTAssertEqual(idleStops, 0)
        XCTAssertFalse(obs.showInProgress)
        XCTAssertTrue(runner.cancellations.isEmpty)
        for count in 1...2 {
            live.startLiveShow()
            try await waitFor {
                let recording = await client.active(.record)
                return runner.requests.count == count && recording
            }
            live.stopLiveShow()
            live.stopLiveShow()
            try await waitFor { !live.liveActive && !obs.showInProgress }
            let stops = await client.receivedCount("StopRecord")
            XCTAssertEqual(stops, count)
            XCTAssertEqual(runner.cancellations, runner.requests.map(\.id))
        }
    }

    @MainActor
    func testStopFromLaunchNotificationDoesNotLeaveOBSRunning() async throws {
        let runner = FakeCLIRunner([:])
        let client = TestOBS()
        let obs = OBSController(client: client)
        let fixture = try Fixture(runner: runner, obs: obs, stage: LiveStageSettings(
            agentBodies: false, obs: OBSSettings(enabled: true, output: .record)))
        let live = fixture.live
        var stopped = false
        let observer = fixture.archive.state.observeWillChange {
            guard live.liveActive, !stopped else { return }
            stopped = true
            live.stopLiveShow()
        }
        defer {
            observer.cancel()
            obs.director.showEnded()
        }

        live.startLiveShow()
        try await waitFor { !live.liveActive }
        XCTAssertTrue(stopped)
        XCTAssertFalse(obs.showInProgress)
        XCTAssertTrue(runner.requests.isEmpty)
        let started = await client.received("StartRecord")
        XCTAssertFalse(started)
    }

    @MainActor
    func testMissingBodyHelperFallsBackToTwoReadOnlyTurns() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "First fixture line"))),
            .codex: .init(result: .success(CLIRunResult(text: "Second fixture line"))),
        ])
        let fixture = try Fixture(runner: runner, stage: LiveStageSettings(agentBodies: true),
                                  hosts: [.claude, .codex])
        let live = fixture.live
        fixture.activity.state.roomRunning = true
        live.startLiveShow()
        XCTAssertFalse(live.liveActive)
        XCTAssertTrue(runner.requests.isEmpty)

        fixture.activity.state.roomRunning = false
        live.startLiveShow()
        XCTAssertTrue(live.liveActive)
        try await waitFor { !live.liveActive }

        XCTAssertTrue(fixture.status.message?.contains("airoom-body") == true)
        XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex])
        XCTAssertTrue(runner.requests.allSatisfy { $0.access == .readOnly })
        XCTAssertTrue(runner.requests.last?.prompt.contains("First fixture line") == true)
        XCTAssertEqual(live.liveTurns, 2)
        XCTAssertEqual(live.liveLastSpeaker, .codex)
        XCTAssertEqual(live.liveSubtitle, "Second fixture line")
        let replies = try XCTUnwrap(live.liveRoom).entries.filter { $0.speaker == .assistant }
        XCTAssertEqual(replies.map(\.delivery), [.completed, .completed])
    }

    @MainActor
    func testLiveViewObserversSeeChangesToSharedArchiveAndActivity() throws {
        let fixture = try Fixture(runner: FakeCLIRunner([:]))
        let live = fixture.live
        var topics: [String] = []
        var busy: [Bool] = []
        let subscription = live.objectWillChange.sink {
            topics.append(live.configuration.topic)
            busy.append(live.roomRunning)
        }

        fixture.archive.state.archive.liveShow.topic = "Updated fixture topic"
        fixture.activity.state.roomRunning = true

        XCTAssertEqual(topics, ["Fixture topic", "Updated fixture topic"])
        XCTAssertEqual(busy, [false, false])
        XCTAssertTrue(live.roomRunning)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testFreshExhaustedQuotaStopsBeforeStartingARequest() async throws {
        let runner = FakeCLIRunner([:])
        let daily = QuotaWindow(id: "fixture", label: "Fixture window", usedPercent: 100, resetsAt: nil)
        let quota = AccountQuota(agent: .claude, windows: [daily])
        let fixture = try Fixture(runner: runner, quotaReader: FakeQuotaReader(result: quota))
        fixture.quotas.refresh(for: .claude)
        try await waitFor { !fixture.quotas.refreshing.contains(.claude) }

        fixture.live.startLiveShow()
        XCTAssertTrue(fixture.live.liveActive)
        try await waitFor { !fixture.live.liveActive }

        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(fixture.live.liveTurns, 0)
        XCTAssertTrue(fixture.status.message?.contains("官方額度已用盡") == true)
    }

    @MainActor
    func testLiveShowIgnoresResetWindowsButStillHonorsOtherExhaustedWindows() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let past = QuotaWindow(id: "short", label: "Short", usedPercent: 100, resetsAt: now.addingTimeInterval(-60))
        let current = QuotaWindow(id: "day", label: "Day", usedPercent: 100, resetsAt: now)
        let future = QuotaWindow(id: "week", label: "Week", usedPercent: 100, resetsAt: now.addingTimeInterval(60))
        let unknown = QuotaWindow(id: "other", label: "Other", usedPercent: 100, resetsAt: nil)
        let cases: [(age: TimeInterval, windows: [QuotaWindow], blocked: Bool)] = [
            (120, [past, future], true), (120, [past, current], false), (120, [past], false),
            (900, [unknown], true), (901, [unknown], false), (-1, [future], false), (0, [], false)
        ]
        for (age, windows, blocked) in cases {
            let quota = AccountQuota(agent: .claude, checkedAt: now.addingTimeInterval(-age), windows: windows)
            XCTAssertEqual(QuotaSignal.blocks(quota, now: now), blocked)
            let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "Fixture reply")))])
            let fixture = try Fixture(runner: runner, quotaReader: FakeQuotaReader(result: quota), quotaNow: { now })
            fixture.quotas.refresh(for: .claude)
            try await waitFor { !fixture.quotas.refreshing.contains(.claude) }
            XCTAssertEqual(fixture.quotas.quota(of: .claude), quota)
            fixture.live.startLiveShow()
            XCTAssertTrue(fixture.live.liveActive)
            try await waitFor { !fixture.live.liveActive }
            XCTAssertEqual(runner.requests.count, blocked ? 0 : 2, "age=\(age), windows=\(windows)")
            XCTAssertEqual(fixture.live.liveTurns, runner.requests.count)
        }
    }

    @MainActor
    func testBodySessionsStartInOrderAndStopWithTheHub() async throws {
        let bodies = BodyFixture()
        let fixture = try Fixture(runner: FakeCLIRunner([:]), stage: LiveStageSettings(agentBodies: true),
                                  hosts: [.claude, .codex], body: bodies)
        let live = fixture.live
        defer { live.stopLiveShow() }

        live.startLiveShow()
        try await waitFor { bodies.sessions.first?.turnStarted == true }
        XCTAssertEqual(bodies.started, [.claude, .codex])
        XCTAssertEqual(bodies.hub.floor, .claude)
        XCTAssertTrue(bodies.sessions.allSatisfy { $0.briefCount == 1 })

        live.stopLiveShow()
        try await waitFor { !live.liveActive }
        XCTAssertTrue(bodies.hub.stopped)
        XCTAssertNil(bodies.hub.floor)
        XCTAssertTrue(bodies.sessions.allSatisfy(\.stopped))
    }

    @MainActor
    func testStageNotesAndTimeoutDoNotBecomeSpokenLines() async throws {
        let bodies = BodyFixture()
        let fixture = try Fixture(runner: FakeCLIRunner([:]), stage: LiveStageSettings(agentBodies: true),
                                  hosts: [.claude], body: bodies)
        let live = fixture.live
        defer { live.stopLiveShow() }
        let index = try XCTUnwrap(fixture.archive.archive.members.firstIndex { $0.agent == .claude })
        fixture.archive.state.archive.members[index].name = "Stage 乙"
        live.startLiveShow()
        try await waitFor { bodies.sessions.first?.turnStarted == true }
        let session = try XCTUnwrap(bodies.sessions.first)
        bodies.hub.onStatus?(.claude, "ready")
        XCTAssertEqual(live.liveBodyNotes[.claude], "ready")
        session.onNote?("line 1\nline 2")
        try await waitFor { live.liveBodyNotes[.claude] == "line 1\nline 2" }
        session.onExit?("ended")
        try await waitFor { live.liveBodyNotes[.claude] == "Stage 乙 的 agent 已結束：ended" }
        let waiter = try XCTUnwrap(session.turnWaiter)
        session.turnWaiter = nil
        waiter.resume(returning: .completionUnconfirmed)
        try await waitFor { !live.liveActive }
        XCTAssertEqual(fixture.status.message, "Stage 乙 這一輪沒有在 4 分鐘內結束，直播已停止。")
        XCTAssertTrue(live.liveSubtitle.isEmpty)
        XCTAssertEqual(live.liveTurns, 0)
        let room = try XCTUnwrap(try fixture.persistence.load().rooms.first(where: \.isLiveRoom))
        XCTAssertTrue(room.entries.allSatisfy { $0.speaker == .system })
        XCTAssertFalse(room.entries.contains { $0.body.contains("ended") || $0.body.contains("分鐘內結束") })
    }

    @MainActor
    func testStopDuringBodyStartupStopsTheLateSessionWithoutStartingTheNext() async throws {
        let bodies = BodyFixture(holdStartup: true)
        let fixture = try Fixture(runner: FakeCLIRunner([:]), stage: LiveStageSettings(agentBodies: true),
                                  hosts: [.claude, .codex], body: bodies)
        let live = fixture.live
        defer {
            live.stopLiveShow()
            bodies.sessions.first?.finishStarting()
        }

        live.startLiveShow()
        try await waitFor { bodies.sessions.first?.waitingToStart == true }
        XCTAssertEqual(bodies.started, [.claude])
        live.stopLiveShow()
        XCTAssertTrue(bodies.hub.stopped)
        let session = try XCTUnwrap(bodies.sessions.first)
        session.finishStarting()
        try await waitFor { !live.liveActive }
        XCTAssertTrue(session.stopped)
        XCTAssertFalse(session.turnStarted)
        XCTAssertEqual(session.briefCount, 0)
        // Every host's session is made up front, but the next one never starts and is let go.
        XCTAssertEqual(bodies.started, [.claude])
        XCTAssertEqual(bodies.sessions.map(\.stopped), [true, true])
    }

    @MainActor
    private final class BodyFixture {
        let hub = BodyHub()
        let holdStartup: Bool
        var started: [Executor] = []
        var sessions: [BodySession] = []

        init(holdStartup: Bool = false) { self.holdStartup = holdStartup }

        var services: LiveBodyServices {
            LiveBodyServices(makeHub: { [self] _ in hub }, makeSession: { [self] executor, _, _, _, _, _ in
                let session = BodySession(holdStartup: holdStartup) { [weak self] in self?.started.append(executor) }
                sessions.append(session)
                return session
            })
        }
    }

    @MainActor
    private final class BodyHub: LiveBodyLink {
        let path = "test-live-body"
        let secret = "test-secret"
        var floor: MemberID?
        var onSpeech: ((MemberID, String, Bool) -> Void)?
        var onToken: ((MemberID, String) -> Void)?
        var onStatus: ((MemberID, String) -> Void)?
        var stopped = false
        func setFloor(_ member: MemberID?) { floor = member }
        func stop() { stopped = true; floor = nil }
    }

    @MainActor
    private final class BodySession: LiveAgentSession {
        var onExit: (@Sendable (String) -> Void)?
        var onNote: (@Sendable (String) -> Void)?
        let holdStartup: Bool
        let onStart: () -> Void
        var startWaiter: CheckedContinuation<Void, Never>?
        var turnWaiter: CheckedContinuation<AgentTurnOutcome, Never>?
        var waitingToStart: Bool { startWaiter != nil }
        var turnStarted = false
        var briefCount = 0
        var stopped = false

        init(holdStartup: Bool, onStart: @escaping () -> Void) {
            self.holdStartup = holdStartup
            self.onStart = onStart
        }

        func start() async throws {
            onStart()
            if holdStartup { await withCheckedContinuation { startWaiter = $0 } }
        }

        func finishStarting() {
            let waiter = startWaiter
            startWaiter = nil
            waiter?.resume()
        }

        func send(_ text: String) { briefCount += 1 }

        func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
            turnStarted = true
            return await withCheckedContinuation { turnWaiter = $0 }
        }

        func stop() {
            stopped = true
            let waiter = turnWaiter
            turnWaiter = nil
            waiter?.resume(returning: .completionUnconfirmed)
        }
    }

    @MainActor
    private func waitFor(_ ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await ready()) {
            guard ContinuousClock.now < deadline else { throw FixtureTimeout() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private struct FixtureTimeout: LocalizedError {
        var errorDescription: String? { "The live show did not reach the expected state." }
    }

    @MainActor
    private final class Fixture {
        let live: LiveStore
        let quotas: AccountQuotaStore
        let activity = AgentActivity()
        let status = WorkbenchStatus()
        let persistence: LocalStateStore
        let archive: ArchiveStore
        private let root: URL

        init(runner: FakeCLIRunner, obs: OBSController? = nil,
             stage: LiveStageSettings = LiveStageSettings(agentBodies: false), hosts: [MemberID] = [.claude],
             quotaReader: any AccountQuotaReading = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])),
             body: BodyFixture? = nil, quotaNow: @escaping () -> Date = { .now }) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            self.root = root
            persistence = try LocalStateStore(root: root, protector: TestStateProtector())
            archive = ArchiveStore(persistence: persistence, runner: runner, status: status)
            archive.acceptLoadedState(SavedState(
                rooms: [TeamRoom(title: "Fixture live room", participants: hosts, isLiveRoom: true)],
                liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 2),
                liveStage: stage))
            quotas = AccountQuotaStore(archiveStore: archive, reader: quotaReader)
            live = LiveStore(archiveStore: archive, activity: activity, quotas: quotas, status: status,
                             runner: runner, workspace: root, obs: obs,
                             bodyExecutable: { body.map { _ in URL(fileURLWithPath: "/usr/bin/true") } },
                             bodyServices: body?.services ?? LiveBodyServices(), quotaNow: quotaNow)
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }
}
