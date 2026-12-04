import Combine
import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class LiveStoreTests: XCTestCase {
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
    func testMissingBodyHelperFallsBackToTwoReadOnlyTurns() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "First fixture line"))),
            .codex: .init(result: .success(CLIRunResult(text: "Second fixture line"))),
        ])
        let fixture = try Fixture(runner: runner, stage: LiveStageSettings(agentBodies: true),
                                  hosts: [.claude, .codex])
        let live = fixture.live
        fixture.activity.roomRunning = true
        live.startLiveShow()
        XCTAssertFalse(live.liveActive)
        XCTAssertTrue(runner.requests.isEmpty)

        fixture.activity.roomRunning = false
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

        fixture.archive.archive.liveShow.topic = "Updated fixture topic"
        fixture.activity.roomRunning = true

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
             quotaReader: any AccountQuotaReading = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: []))) throws {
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
                             runner: runner, workspace: root, obs: obs, bodyExecutable: { nil })
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }
}
