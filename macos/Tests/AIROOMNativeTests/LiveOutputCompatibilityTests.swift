import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// This suite also runs against the pre-refactor Mac host. No real streaming output.
@MainActor
final class LiveOutputCompatibilityTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("live-feedback-\(UUID())")
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private enum Timeout: Error { case waitingForFixture }
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw Timeout.waitingForFixture }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func makeStore(_ runner: FakeCLIRunner, bodies: Bool = false) throws
        -> (LiveStore, ArchiveStore, WorkbenchStatus, LocalStateStore) {
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: disk, runner: runner, status: status)
        let room = TeamRoom(title: "Fixture", participants: [.claude], isLiveRoom: true)
        archive.acceptLoadedState(SavedState(rooms: [room],
            liveShow: LiveShowSettings(topic: "Tea", turnDelaySeconds: 0, maxTurns: 2),
            liveStage: LiveStageSettings(agentBodies: bodies)))
        let quotas = AccountQuotaStore(archiveStore: archive,
                                       reader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let live = LiveStore(archiveStore: archive, activity: AgentActivity(), quotas: quotas, status: status,
                             runner: runner, workspace: root, obs: OBSController(client: TestOBS()), bodyExecutable: { nil })
        return (live, archive, status, disk)
    }

    func testViewerDefaultFollowsLanguageButTypedNamesAndStoredRolesStayIntact() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "late")), waitsForRelease: true)])
        let (live, archive, _, disk) = try makeStore(runner)
        defer { live.stopLiveShow() }
        XCTAssertEqual(live.liveAudienceName, "觀眾")
        archive.state.archive.settings.language = .english
        XCTAssertEqual(live.liveAudienceName, "Viewer")
        live.startLiveShow()
        try await waitFor { runner.requests.count == 1 }
        live.liveAudienceDraft = "sample"
        live.enqueueLiveAudienceMessage()
        live.liveAudienceName = "小茶"
        archive.state.archive.settings.language = .zhTW
        XCTAssertEqual(live.liveAudienceName, "小茶")
        live.liveAudienceDraft = "second"
        live.enqueueLiveAudienceMessage()
        live.stopLiveShow()
        try await waitFor { !live.liveActive }
        let room = try XCTUnwrap(try disk.load().rooms.first(where: \.isLiveRoom))
        let entries = room.entries.filter { $0.speaker == .user }
        XCTAssertEqual(entries.map(\.displayName), ["觀眾 · 觀眾", "觀眾 · 小茶"])
        XCTAssertEqual(entries.map { $0.liveSpeaker(language: .english) }, ["Viewer", "Viewer · 小茶"])
        XCTAssertEqual(entries.map { $0.liveSpeaker(language: .zhTW) }, entries.map(\.displayName))
        let host = RoomEntry(speaker: .user, displayName: "主持人 · 茶", body: "fixture")
        XCTAssertEqual(host.liveSpeaker(language: .english), "Host · 茶")
        let member = RoomEntry(speaker: .assistant, displayName: "主持人 · 茶", body: "fixture")
        XCTAssertEqual(member.liveSpeaker(language: .english), member.displayName)
    }

    func testInvalidStartReasonsDoNotWriteAnOpeningEntry() throws {
        let runner = FakeCLIRunner([:])
        let (store, archive, status, _) = try makeStore(runner)
        store.setLiveParticipant(.claude, included: false)
        store.startLiveShow()
        XCTAssertEqual(status.message, "直播模式需要至少一位已啟用、在場的 AI 成員。")
        store.setLiveParticipant(.claude, included: true)
        archive.state.archive.settings.language = .english
        store.updateLiveConfig { $0.topic = "  " }
        store.startLiveShow()
        XCTAssertEqual(status.message, "Set a show topic first.")
        archive.state.archive.settings.language = .zhTW
        store.startLiveShow()
        XCTAssertEqual(status.message, "請先設定直播主題。")
        XCTAssertFalse(store.liveActive)
        XCTAssertTrue(store.liveRoom?.entries.isEmpty == true)
        XCTAssertFalse(store.obs.showInProgress)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testViewerAndHostBoundariesKeepDraftsSeparateFromTheTranscript() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "late")), waitsForRelease: true)])
        let (live, _, status, disk) = try makeStore(runner)
        defer { live.stopLiveShow() }
        live.startLiveShow()
        try await waitFor { runner.requests.count == 1 }
        let viewer = String(repeating: "🍵", count: 500)
        let name = String(repeating: "王", count: 32)
        for (text, who) in [(viewer + "！", name), (viewer, name + "乙"), ("  ", name)] {
            status.message = nil
            live.liveAudienceName = who
            live.liveAudienceDraft = text
            live.enqueueLiveAudienceMessage()
            XCTAssertEqual(status.message, "觀眾訊息限 1–500 字，暱稱限 32 字。")
            XCTAssertEqual(live.liveAudienceDraft, text)
        }
        live.liveAudienceName = name
        live.liveAudienceDraft = viewer
        live.enqueueLiveAudienceMessage()
        XCTAssertEqual(live.liveAudienceDraft, "")
        let instruction = String(repeating: "茶", count: 2_000)
        live.liveHostDraft = instruction + "！"
        live.interjectLive()
        XCTAssertEqual(status.message, "直播中的插話限 1–2,000 字。")
        XCTAssertEqual(live.liveHostDraft, instruction + "！")
        live.liveHostDraft = instruction
        live.interjectLive()
        XCTAssertEqual(status.message, "已插話，下一位發言的 AI 會先處理。")
        XCTAssertEqual(live.liveHostDraft, "")
        XCTAssertTrue(runner.cancellations.isEmpty)
        live.stopLiveShow()
        try await waitFor { !live.liveActive }
        let room = try XCTUnwrap(try disk.load().rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(room.entries.filter { $0.speaker == .user }.map(\.body), [viewer, instruction])
        XCTAssertEqual(room.entries.first(where: { $0.speaker == .user })?.displayName, "觀眾 · \(name)")
        XCTAssertTrue(live.liveSubtitle.isEmpty)
        XCTAssertEqual(runner.cancellations.count, 1)
    }

    func testMissingHelperUsesSpokenTextWithoutInjectingTheStatusIntoTheRoom() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "A short reply")))])
        let (live, _, status, disk) = try makeStore(runner, bodies: true)
        defer { live.stopLiveShow() }
        live.startLiveShow()
        try await waitFor { !live.liveActive }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertEqual(status.message, "找不到身體程式（airoom-body），改用 AI Room 代演。")
        XCTAssertEqual(live.liveSubtitle, "A short reply")
        let entries = try XCTUnwrap(try disk.load().rooms.first(where: \.isLiveRoom)).entries
        XCTAssertEqual(entries.filter { $0.speaker == .assistant }.map(\.body), ["A short reply", "A short reply"])
        XCTAssertFalse(entries.contains { $0.body.contains("airoom-body") })
        XCTAssertFalse(runner.requests.contains { $0.prompt.contains("找不到身體程式") })
    }

    func testFailedTurnSeparatesMemberIdentifierFromRecordedCause() async throws {
        let cause = NSError(domain: "Fixture", code: 7, userInfo: [NSLocalizedDescriptionKey: "fixture failure"])
        let runner = FakeCLIRunner([.claude: .init(result: .failure(cause))])
        let (live, archive, status, disk) = try makeStore(runner)
        let i = try XCTUnwrap(archive.archive.members.firstIndex { $0.agent == .claude })
        archive.state.archive.members[i].name = "Stage Alias"
        live.startLiveShow()
        try await waitFor { !live.liveActive }
        XCTAssertEqual(status.message, "直播已停止，因為 \(MemberID.claude.rawValue) 的回覆沒有成功完成。請檢查帳號及連線。")
        let entries = try XCTUnwrap(try disk.load().rooms.first(where: \.isLiveRoom)).entries
        let reply = try XCTUnwrap(entries.first { $0.speaker == .assistant })
        XCTAssertEqual(reply.delivery, .failed)
        XCTAssertEqual(reply.displayName, "Stage Alias")
        XCTAssertEqual(reply.body, "直播回覆未確認：fixture failure")
        XCTAssertTrue(live.liveSubtitle.isEmpty)
        XCTAssertEqual(runner.requests.count, 1)
    }

    func testLateRecordingReplyLeavesTheStreamWarningUntilItsOwnReply() async throws {
        // TestOBS is a local actor and has no connection to OBS or a streaming service.
        let client = TestOBS(lateStart: true)
        let obs = OBSController(client: client)
        defer { obs.director.showEnded() }
        obs.director.showStarted(OBSSettings(enabled: true, output: .streamAndRecord), topic: "Test")
        try await waitFor { obs.snapshot.lastWarning(language: .zhTW) == "OBS 啟動推流的結果待確認。" }
        XCTAssertEqual(obs.snapshot.outputStatus(language: .zhTW), "OBS 輸出啟動待確認")
        await client.replyToStart(.record, .accepted)
        try await waitFor { obs.snapshot.outputStatus(language: .zhTW) == "錄影中" }
        XCTAssertEqual(obs.snapshot.lastWarning(language: .zhTW), "OBS 啟動推流的結果待確認。")
        await client.replyToStart(.stream, .accepted)
        try await waitFor { obs.snapshot.outputStatus(language: .zhTW) == "推流中、錄影中" }
        XCTAssertNil(obs.snapshot.lastWarning(language: .zhTW))
        obs.director.showEnded()
        try await waitFor { !obs.showInProgress }
        XCTAssertEqual(obs.snapshot.outputStatus(language: .zhTW), "收播時已停止推流、錄影。")
        XCTAssertNil(obs.snapshot.stopActions)
        for request in ["StartRecord", "StartStream", "StopRecord", "StopStream"] {
            let count = await client.receivedCount(request)
            XCTAssertEqual(count, 1, request)
        }
    }

    func testDisconnectedSceneAndLateStartRejectionKeepTheReason() async throws {
        let client = TestOBS(lateStart: true)
        let obs = OBSController(client: client)
        defer { obs.director.showEnded() }
        await obs.director.buildScene(hosts: [], topic: "Fixture")
        XCTAssertEqual(obs.snapshot.sceneStatus(language: .zhTW), "請先連上 OBS。")
        obs.director.showStarted(OBSSettings(enabled: true, output: .record), topic: "Fixture")
        try await waitFor { obs.snapshot.lastWarning(language: .zhTW) == "OBS 啟動錄影的結果待確認。" }
        await client.replyToStart(.record, .rejected("Fixture reason"))
        try await waitFor { obs.snapshot.outputStatus(language: .zhTW) == nil }
        XCTAssertEqual(obs.snapshot.lastWarning(language: .zhTW), "OBS 沒有開始錄影：Fixture reason")
        obs.director.showEnded()
        try await waitFor { !obs.showInProgress }
        let count = await client.receivedCount("StopRecord")
        XCTAssertEqual(count, 0)
    }
}
