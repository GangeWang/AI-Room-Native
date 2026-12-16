# Mac A 段第四批｜直播、OBS 及 VTS 的顯示分離

Codex 於 2026-12-16 13:40 +08:00 記錄。基底 [#343 的 d1e2806](https://github.com/GangeWang/AI-Room-Native/commit/d1e280622d88b28065b5bc091b8c6c8e59a04fd0)，程式 [4b889b8](https://github.com/GangeWang/AI-Room-Native/commit/4b889b8eaa3f9652dcfc9e6ec415a7924fbdb53c)。macos 目錄樹 `abb8301b55e2f2efa7de9465f6cd510eeb72db6c`。

## 改動與相容性

| 範圍 | Core 保留的決策 | Mac 負責的顯示 |
|---|---|---|
| 直播 | [13 處回報](events.tsv)改傳拒收原因、輸入上限、成員、逾時秒數和原始錯誤。工作階段的提示、退出和未發言各自回報。 | 狀態列使用原來的成員 ID 或顯示名稱，面板只顯示該成員的最近狀態。 |
| OBS | 快照保留場景、缺少的 NDI 來源、輸出集合、停止選項及警告。遲到的啟動回覆比對輸出身分，再決定是否清除待確認警告。 | 讀取同一份已發佈的快照，組合場景名稱、警告、輸出排序和錯誤細節。 |
| VTS | 啟動進度、重連、換模型、骨架取樣改傳資料。保留呼叫順序、重試上限和取樣時間。 | 顯示連接埠、換模型錯誤、姿勢段號、角度與嘴形精度。 |

**SOLID 與回歸**　引擎維持操作流程。Mac 在呈現端組字，移除依顯示文字判斷 OBS 啟動回覆的作法。服務、執行器、舞台和 OBS 客戶端沿用既有相依注入。外部 Swift 呼叫端需調整 LiveShowServices.report、bodyNotes、OBS 快照及 VTS 狀態型別。沒有新增 WorkbenchModel 成員或 Core 的 UI 框架相依。原字幕、語音腳本、歷史訊息、模型提示、VTS 參數說明與 OBS 場景協定沿用原內容。

## 本機結果

Codex 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0（27A266a）、Swift 6.4 執行。下表將原始測試、實機錄影、合成回覆與額外失敗探查分開記錄。

| 項目 | 結果 |
|---|---|
| 版本對照 | 原版與本版使用完全相同的 LiveOutputCompatibilityTests，各 6/6。 |
| Mac 全量 | 1,184 通過、17 筆原有預設跳過、0 失敗。 |
| 獨立無畫面 | 179/179，增加直播引擎 5、OBS 導演 4、舞台導演 4。 |
| 逐名比較 | [本批清單](cases.tsv)含[第三批](../MacDesk279/cases.tsv)所有 1,347 筆且狀態相同。新增 20 個方法和 13 筆無畫面執行，兩端共 1,380 筆。 |
| 重點 | Debug 及 Release 各 224/224。名稱和狀態逐筆相同，已與全量重疊。 |
| 反向 | [15 組清單](mutations.tsv)列出原始程式、刻意改動、所有失敗方法、原因和還原結果。每組 14 個測試都有執行，均命中指定失敗，逐組還原 14/14。 |
| 架構與基準 | 架構 6 項通過，逐檔檢查行數、Core 禁用框架、舊測試名稱、OBS 客戶端呼叫順序及 git diff --check。Release 和無畫面各有 11、6 組既有警告，無新增。 |

固定重播保留 03 的 16 個檢查點，兩個宿主各自通過。desk-replay.json 的 SHA-256 為 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。

### 輸入與實際行為

1. 無成員、空白主題都擋下直播，不新增開場訊息。觀眾輸入 500/501 字、暱稱 32/33 字、主持人 2,000/2,001 字，檢查合法值可送出、拒絕時保留草稿。另送合成的敏感資料範例，兩種入口皆回報原始拒收原因，未送到 OBS、模型或存檔。
2. 缺少身體程式時改由 AI Room 產生兩輪回覆，字幕和對話都保留原文。合成回覆失敗時，狀態列顯示成員 ID，存檔仍有顯示名稱和原始失敗原因。
3. 讓替身工作階段回傳啟動失敗、未開口、逾時和退出。核對逾時送入 240 秒，替身直接回覆逾時。檢查狀態未變成字幕，沒有假造發言。正常雙人模式另驗交接、互相聽見發言和結束次數。
4. 模擬 OBS 輸出同時逾時，先回覆錄影成功，推流警告仍保留。收到另一個回覆後才清掉，最後兩個輸出各啟停一次。模擬拒絕啟動時保留原因，不送停止命令。場景缺兩個 NDI 來源時依原參與者順序保留姓名與來源。既有錄影、手動重啟、斷線與重試以 TestOBS 替身驗證。
5. VTS 用合成的啟動進度、換模型錯誤 154、其他錯誤 99 和三種骨架取樣核對畫面。只在換模型最後失敗套用 154 的說明。其他 API 回同一代碼仍保留原訊息。幀數、角度、嘴形、姿勢、連線和錯誤細節逐字核對。沒有用真實 VTS 重現換模型失敗或等待斷線重試。

### 重跑方式

```bash
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='LiveOutputCompatibilityTests|LivePresentationTests|OBSPresentationTests|LiveStagePresentationTests|LiveBodyToolTests|LiveAgentPlanTests|LiveArmTests|LiveHotkeyMatcherTests|LiveCueParserTests|LiveShowCuePromptTests|LiveShowHostTests|LiveShowEngineTests|LiveStoreTests|LiveSessionTests|LiveBodyHubTests|LiveStageSetupTests|LiveStageDirectorTests|LiveStageSettingsTests|LivePoseTests|LiveRoomTests|OBSShowDirectorTests|OBSTests|VTubeStudioClientTests|VTubeStudioLauncherTests|RecoveryTests|NativeVTSTests|PlatformServicesTests|WorkbenchStopAllTests|ArchitectureBudgetTests|DeskReplayTests|RoomHandoffTests|SuspendedWorkflowTests|RoomPresentationTests|LoungeAutomationStoreTests'
swift test -j 5 --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 5 --filter "$focus"
```

原版對照先匯出 d1e2806 的 macos 到獨立目錄，核對 379 份原始檔案。把本批 Tests/AIROOMNativeTests/LiveOutputCompatibilityTests.swift 複製到相同相對位置。在兩份 macos 各跑 `swift test -j 5 --filter LiveOutputCompatibilityTests`。這六案不依賴新事件型別。

反向驗證請使用驗收副本，先取得 14/14 對照。依 [mutations.tsv](mutations.tsv) 相對於 Sources 的檔案，每次只套用一處替換，跑以下命令，核對所有失敗，還原該處後再跑一次。清單中的反斜線 n 亦可代表跨行替換，需對照原始行。

```bash
swift test -j 5 --filter 'testViewerAndHostBoundariesKeepDraftsSeparateFromTheTranscript|testViewerAndHostLinesNeedARunningShowAndStayWithinLimits|testRejectedInputStaysOutOfNotesTranscriptAndNextPrompt|testAnExhaustedQuotaEndsTheShowBeforeAnyRequest|testFailedTurnSeparatesMemberIdentifierFromRecordedCause|testBodyTurnTimeoutMatchesTheSessionDeadlineAndSpeaker|testStageNotesAndTimeoutDoNotBecomeSpokenLines|testMissingHelperUsesSpokenTextWithoutInjectingTheStatusIntoTheRoom|testLateRecordingReplyLeavesTheStreamWarningUntilItsOwnReply|testDisconnectedSceneAndLateStartRejectionKeepTheReason|testMissingSourcesKeepHostAndStreamInParticipantOrder|testOutputAndWarningsUseTheAffectedOutputsAndOriginalDetail|testStageKeepsModelBusyDistinctFromOtherVTSErrorsAndShowsTheLaunchPort|testRigSamplePreservesPrecisionSegmentAndDiagnosticDetails'
```

### 實機 OBS

核對 387 個輸入檔案的 SHA-256，再在隔離副本加入本機驗收入口。確認沒有既有 OBS、AI Room、VTS 實例或使用中的輸出。使用 OBS 33.0.3 獨立 QA 場景與合成來賓，由 AI Room 切場景、送字幕、啟動本機錄影及連按兩次全部中止。實際收到字幕和錄影起停回覆，工位及直播各取消一次。原設定與場景復原，本次實例退出。ffprobe 顯示 H.264 1920×1080 和 AAC 共 5.250 秒，`ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null -` 完整解碼成功。未對外推流。影片和原始日誌保留本機。

### 額外探查與待辦

**額外失敗**　LiveBodyShow.run 建立本場目錄後，若 makeHub 拋錯，現有清理動作尚未註冊。原版和本版在兩份隔離副本都各留下一個空的 `airoom-live-*` 目錄。故意注入一次啟動錯誤，沒有發出模型請求，直播正常停止。這個補充探查與上表全量分列。最初僅設定 TMPDIR 時測試未使用指定目錄，防護檢查提前退出。後來只在副本中指定專用暫存根目錄，實際驗到殘留。

另在隔離副本試過先建立獨有子目錄，建立成功即安排清理，再呼叫 makeHub。補充測試合併 29 個相關案例，套用時 30/30，撤回後 29/30，只有暫存清理失敗，再次套用為 30/30。此修法只在獨立副本驗證，依專案規則分開處理。現有英文介面仍有未翻譯的直播與舞台提示，保留原行為，翻譯另案。

17 個預設跳過與上一批相同，Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、版本查詢 1、VTS 1、ZCode 4。未使用實帳號、真實 VTS、線上版本服務或 Windows。ZCode 只做離線。上述皆為 Codex 本機驗收，GitHub CI 及他人複驗另列。#279 尚有其他領域和 #236 同版總驗收，正式 A 段基線留在最後。
