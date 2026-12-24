import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

final class LivePresentationTests: XCTestCase {
    func testLimitsAndTimeoutUseTheValuesSentByCore() {
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.invalidAudienceMessage(messageLimit: 333, nameLimit: 12)),
                       "觀眾訊息限 1–333 字，暱稱限 12 字。")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.invalidInterjection(limit: 1_234)), "直播中的插話限 1–1,234 字。")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.turnTimedOut(name: "茶", seconds: 240)),
                       "茶 這一輪沒有在 4 分鐘內結束，直播已停止。")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.turnTimedOut(name: "乙", seconds: 90)),
                       "乙 這一輪沒有在 90 秒內結束，直播已停止。")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.quotaExhausted(.codex)), "\(MemberID.codex.rawValue) 的官方額度已用盡，直播已暫停。")
    }

    func testBodyAndInputFailuresRetainTheirOriginalDetails() {
        let error = NSError(domain: "Fixture", code: 7, userInfo: [NSLocalizedDescriptionKey: "first\nsecond"])
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.inputRejected(error)), "first\nsecond")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.bodyUnavailable(error)), "直播無法開始：first\nsecond")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.agentFailed(name: "Fixture 乙", cause: error)),
                       "Fixture 乙 的 agent 無法啟動：first\nsecond")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.agentExited(name: "Fixture 乙", reason: "exited (3)")),
                       "直播已停止，因為 Fixture 乙 的 agent 中斷了：程式已結束（3）")
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.nobodyCanSpeak(name: "Fixture 乙", reason: "airoom-body tool not connected: failed")),
                       "直播已停止，因為連續幾輪都沒有人能開口。Fixture 乙：airoom-body 工具沒有連上：failed")
        XCTAssertEqual(LivePresentation(language: .zhTW).note(.turnFailed(reason: "Claude turn failed")), "這一輪沒有完成：Claude 沒有完成這一輪")
        XCTAssertEqual(LivePresentation(language: .zhTW).note(.received("A\nB")), "A\nB")
        XCTAssertEqual(LivePresentation(language: .zhTW).note(.agentExited(name: "Alias", reason: "done")), "Alias 的 agent 已結束：done")
        XCTAssertEqual(LivePresentation(language: .zhTW).note(.silentTurn), "這一輪沒有開口。")
    }
}

final class OBSPresentationTests: XCTestCase {
    func testSceneStatusNamesTheMissingStreamsInInputOrder() {
        XCTAssertEqual(OBSPresentation(language: .zhTW).scene(.ready(scene: "Fixture")), "場景「Fixture」已就緒。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).scene(.building), "正在建立場景……")
        let missing = OBSSceneStatus.missingSources([.init(host: "Zed", stream: "source2"),
                                                      .init(host: "Ada", stream: "source1")])
        XCTAssertEqual(OBSPresentation(language: .zhTW).scene(missing),
                       "場景已建立。OBS 還沒看到這些 NDI 畫面，已先填好名稱，出現後會自動接上：Zed（source2）、Ada（source1）。若一直是黑的，請確認那個 VTube Studio 有開 NDI 輸出。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).scene(.failed(.other("bad background"))), "建立場景失敗：bad background")
        XCTAssertEqual(OBSFailure.client(.disconnected).displayText(language: .zhTW), "和 OBS 的連線中斷了。")
    }

    func testOutputAndWarningsUseTheAffectedOutputsAndOriginalDetail() {
        let outputs: Set<OBSOutputEvent.Output> = [.record, .stream]
        XCTAssertEqual(OBSPresentation(language: .zhTW).output(.active(outputs)), "推流中、錄影中")
        XCTAssertEqual(OBSPresentation(language: .zhTW).output(.stopped(outputs)), "收播時已停止推流、錄影。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).output(.confirmed), "已確認 OBS 輸出狀態。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).output(.stopping), "OBS 收播處理中……")
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.verifyStopped(outputs)), "請到 OBS 確認推流、錄影是否已停止。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.startPending(.record)), "OBS 啟動錄影的結果待確認。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.startPending(.stream)), "OBS 啟動推流的結果待確認。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.statusUnavailable(.record, .other("busy"))), "無法確認 OBS 的錄影狀態：busy")
        let audio = OBSPresentation(language: .zhTW).warning(.inputUpdateFailed(name: OBSProtocol.audioInput,
                                                                cause: .client(.timedOut("GetInputSettings"))))
        XCTAssertTrue(audio.contains("可能沒有聲音"))
        XCTAssertTrue(audio.contains("GetInputSettings"))
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.inputUpdateFailed(name: "Example", cause: .client(.timedOut("write")))),
                       "OBS 更新「Example」失敗：OBS 沒有回應 write。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.openingDelayed), "OBS 沒有及時準備好，直播已先開始。錄影或推流可能漏掉開頭，也可能沒有聲音。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.sceneUnconfirmed("Example")),
                       "無法確認 OBS 正在播出「Example」。已略過尚未開始的錄影或推流，請檢查節目場景。")
        XCTAssertEqual(OBSPresentation(language: .zhTW).warning(.missingScene("Example")), "OBS 裡找不到場景「Example」。已略過新錄影或推流。請先按「建立／更新直播場景」。")
    }
}

final class LiveStagePresentationTests: XCTestCase {
    func testRigSamplePreservesPrecisionSegmentAndDiagnosticDetails() {
        let idle = LiveRigSample(frames: 30, headX: 2.25, mouth: 0.52, trace: nil, error: nil)
        XCTAssertEqual(idle.displayText(language: .zhTW), "骨架串流：已送出 30 幀 · FaceAngleX 2.2 · 嘴 0.52 · 待機")
        XCTAssertEqual(idle.displayText(language: .english), "Rig stream: 30 frames sent · FaceAngleX 2.2 · Mouth 0.52 · Idle")
        let pose = LiveRigSample(frames: 36, headX: -3.1, mouth: 0.125,
                                 trace: .pose(segment: 4, headX: -12.9), error: .sendFailed(detail: "busy"))
        XCTAssertEqual(pose.displayText(language: .zhTW), "骨架串流：已送出 36 幀 · FaceAngleX -3.1 · 嘴 0.12 · 第 4 段 → head -12 · 送出參數失敗：busy")
        XCTAssertEqual(pose.displayText(language: .english), "Rig stream: 36 frames sent · FaceAngleX -3.1 · Mouth 0.12 · Segment 4 → head -12 · Failed to send parameters: busy")
        let playback = LiveRigSample(frames: 42, headX: 0, mouth: 0,
                                     trace: .playback(segment: 3, rig: false, client: true, connected: true), error: nil)
        XCTAssertEqual(playback.displayText(language: .zhTW), "骨架串流：已送出 42 幀 · FaceAngleX 0.0 · 嘴 0.00 · 第 3 段 · rig=false client=true 連線=true")
        XCTAssertEqual(playback.displayText(language: .english), "Rig stream: 42 frames sent · FaceAngleX 0.0 · Mouth 0.00 · Segment 3 · rig=false client=true connected=true")
        let partial = LiveRigSample(frames: 48, headX: 2, mouth: 0, trace: .pose(segment: 5, headX: nil), error: nil)
        XCTAssertTrue(partial.displayText(language: .zhTW).hasSuffix("第 5 段 → head -"))
        XCTAssertTrue(partial.displayText(language: .english).hasSuffix("Segment 5 → head -"))
    }

    func testRigErrorUsesTheCurrentLanguageWithoutChangingTheOriginalDiagnostic() {
        let detail = "MouthOpen 100% · 參數\nbusy"
        let sample = LiveRigSample(frames: 6, headX: 0, mouth: 0, trace: nil, error: .api(code: 154, message: detail))
        let zh = sample.displayText(language: .zhTW)
        XCTAssertTrue(zh.hasSuffix("待機 · VTube Studio 錯誤 154：\(detail)"))
        XCTAssertTrue(sample.displayText(language: .english).hasSuffix("Idle · VTube Studio error 154: \(detail)"))
        XCTAssertEqual(sample.displayText(language: .zhTW), zh)
    }

    func testStageKeepsModelBusyDistinctFromOtherVTSErrorsAndShowsTheLaunchPort() {
        let busy = LiveStageIssue.failedModelChange(code: 154, message: "loading")
        XCTAssertEqual(busy, .modelBusy(code: 154))
        XCTAssertEqual(LiveStageIssue(VTSError.api(code: 154, message: "unrelated")),
                       .client(.api(code: 154, message: "unrelated")))
        XCTAssertEqual(LiveStageIssue(busy), busy)
        XCTAssertEqual(busy.displayText(language: .zhTW), "VTube Studio 錯誤 154：VTube Studio 目前不能換模型，通常是 VTS 視窗裡有對話框或設定視窗開著（例如 Auto-Setup 詢問）。關掉後再按「連線」。")
        let client = VTSError.api(code: 99, message: "fixture")
        XCTAssertEqual(LiveStageIssue(client), .client(client))
        XCTAssertEqual(LiveStageIssue.failedModelChange(code: 99, message: "fixture"), .client(client))
        XCTAssertEqual(LiveStageIssue(client).displayText(language: .zhTW), "VTube Studio 錯誤 99：fixture")
        let missing = VTubeStudioLauncher.Failure.notInstalled
        XCTAssertEqual(LiveStageIssue(missing), .launcher(missing))
        XCTAssertEqual(LiveStageIssue(missing).displayText(language: .zhTW), missing.localizedDescription)
        XCTAssertEqual(LiveStageLaunch.checking.displayText(language: .zhTW), "檢查 VTube Studio…")
        XCTAssertEqual(LiveStageLaunch.opening(port: 8017).displayText(language: .zhTW), "正在開啟 VTube Studio（連接埠 8017）…")
        XCTAssertEqual(LiveStageIssue.armParameter(name: "fixture", cause: .other("busy")).displayText(language: .zhTW), "建立手臂參數 fixture 失敗：busy")
    }
}
