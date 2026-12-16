# 907 重跑與反向對照

## 候選版及原有測試

先用乾淨的 [c02fd33](https://github.com/GangeWang/AI-Room-Native/commit/c02fd334a3d95e64f84e9c8fc8772920bfecc701)。在 `macos` 目錄執行。安裝會替換現有 App，將原 App 移至垃圾桶保留。沒有要替換安裝版時，直接從測試段開始。

```bash
git rev-parse HEAD HEAD:macos
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
./Scripts/package-app.sh
./Scripts/install-app.sh
codesign --verify --deep --strict --verbose=2 "/Applications/AI Room Native.app"
```

```bash
swift build --build-tests -j 5
swift test --skip-build
bash Scripts/test-headless.sh
focus='StreamOutputCompatibilityTests|DeskEngineTests|DeskReplayTests|ProjectStoresTests|LoungeRoomEngineTests|LiveShowEngineTests|LiveSessionTests|RoomHandoffTests|SmallEngineTests|ArchitectureBudgetTests|WorkbenchStopAllTests|RoundtableEngineTests|InterfaceLanguageTests|ProjectOutputCompatibilityTests|ProjectPresentationTests|LiveOutputCompatibilityTests|DeskPresentationTests|ProjectStorageTests|SuspendedWorkflowTests|ProjectFlowCoordinatorTests|QuotaAndStateTests|ProtectedWriteTests|CommandRoomStoreTests|CommandRoomHubTests|CommandRoomEngineTests|CommandRoomDeliveryTests|CommandWorktreeTests|CommandPresentationTests|RoundtableTests|RoomPresentationTests|CatalogCompatibilityTests|ImageGenerationEngineTests|ScheduleAndReferenceTests|BackupPresentationTests|AutomationEngineTests|SharedStateBridgeTests|RoundtableStoreTests|BackupCenterTests|LaunchSequenceTests|GeneratedImageTests|EditorInteractionTests|DeskInputTests|DraftEditorTests|ChatDraftBookTests|StateRestorerTests|LiveStageDirectorTests|OBSShowDirectorTests|ProjectFlowTests|ProjectFlowExtrasTests|ProjectWorkspaceTests|LiveStagePresentationTests|LiveStageTests|LiveStageSetupTests|VTubeStudioClientTests|NativeVTSTests'
swift test --skip-build --filter "$focus"
swift test -c release -j 5 --filter "$focus"
swift test --skip-build --filter 'DeskInputTests|EditorInteractionTests|DraftEditorTests'
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

在 [cases.tsv](cases.tsv) 以完整 XCTest 名稱比較結果。Mac 全量有兩個測試套件，獨立無畫面有一個。Swift Testing 額外回報的 0 項不包含 XCTest。兩種重點組態逐名一致。另跑的編輯器 60 項由工位 22、共用編輯器 4、互動 34 組成。

## 合成測資、實機與額外測試

在另一份同版隔離副本放入[三個測試檔](../MacA279/fixtures.md)，這次使用的檔案與其中的程式段逐一比對相符。沿用該文的目標路徑，建立副本時將舊提交換為 `c02fd33`。只有測試目標加入口。依下列批次重跑，實帳號只傳合成資料並會使用額度。先確認沒有其他 VTS 工作，再讓測試本身透過啟動器建立兩個 VTS 行程。確認各自所屬埠後只退出本次行程。

```bash
export QA279_EVIDENCE="$(mktemp -d)"
swift build --build-tests -j 4
swift test --skip-build --filter 'StageAAcceptance|A279FixtureTests'
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'Acceptance279ExecutorTests|AntigravityLiveTests|LiveCLITests|CommandRoomLiveTests|UpdateCheckTests.testTheLiveReleaseRecordParses'
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'CommandCommanderLiveTests|CommandWorktreeSandboxLiveTests'
AIROOM_LIVE_VTS=1 swift test --skip-build --filter NativeVTSLiveTests
```

- 比對四個代碼的 `exact=true`、三個圓桌狀態與交接筆數、兩段語音結果。新舊專案分別以繁中及英文開啟，涵蓋正常、等待確認、只在記憶體及已恢復四態。輸出 16 張非空白檔案，這項檢查不保證所有像素或版面都正確。
- 模型與工具批次另覆核指揮官、隔離工作副本、指揮室小目標、圖片、讀寫、模型目錄和版本查詢。第一次外層腳本使用 zsh 保留變數，在送出請求前停止。改正腳本後兩批完整執行，12/12 及 4/4。
- 兩種 OBS 測試按 [#236 操作表](UI.md) 和[實錄步驟](../RoomAndLiveSessions.md)進行。需要事先配置的測試設定、場景和錄影目錄。實機入口只觀察正式版是否確實啟動錄影、送入字幕及停止。另一份副本用正式控制路徑測雙重停止。各自核對原先選取、錄影起停次數、零推流及影片雜湊，兩個檔案都跑以下指令。

```bash
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json input.mkv
ffmpeg -v error -xerror -nostdin -i input.mkv -map 0 -f null -
shasum -a 256 input.mkv
```

## 反向驗證

在一次性副本每次只改一處，還原後才進下一項。未改動倉庫原始測資。

| 刻意改動 | 實際攔截 | 還原後 |
|---|---|---|
| `macos/Tests/Fixtures/desk-replay.json` 第 5 筆 busy-reject，calls 字串從 1 改成 2 | Mac 和獨立 Core 都只有 `testRecordedDeskAndRecovery` 因呼叫次數不符失敗，分別執行 5 及 231 項 | 還原原始位元組，SHA-256 與 [03 測資](candidate.json)相符。Mac 5/5、無畫面 231/231 |
| 拿掉套件的 AIROOMPresentation 產品 | 外部引用找不到產品 | 還原 Package.swift，129 鍵兩種語言通過 |
| 把查詢換回直接使用 ArchiveText | 外部呈現端找不到內部型別 | 還原 LocalizedUI.swift，129 鍵兩種語言通過 |
| 將 InterfaceLanguage 的 public extension 換成 package | 外部呼叫端無法存取 archiveText | 還原 ArchiveText.swift，129 鍵兩種語言通過 |
| 取存檔文字一律用 zhTW | 英文比對命中 Archive mismatch，程式以 133 結束 | 還原 ArchiveText.swift，129 鍵兩種語言通過 |
| [#355 逐項表](mutations.tsv) 的 F1、F2 和 R 共 17 組 | 每次只換 original 到 replacement，先用對應測試名篩選。每個都命中指定的 XCTest 斷言 | 各自還原來源、比對 SHA-256。每次重跑下列 16 項皆通過 |

```bash
swift test --skip-build --filter DeskReplayTests
bash Scripts/test-headless.sh
swift test -j 4 --filter 'testOnlyAnExplicitReviewVerdictCanPass|testUnreadableReviewCannotMergeAtReturnLimit|testUnreadableReviewPausesAndRetriesOnlyTheReview|testRigSendFailureKeepsTheTransportDetail|testRigUnmatchedAPIErrorKeepsCodeAndMessage|testRigDiagnosticReachesOnlyTheConnectedMembersSample|testRigErrorUsesTheCurrentLanguageWithoutChangingTheOriginalDiagnostic|testRigSamplePreservesPrecisionSegmentAndDiagnosticDetails|testReviewRepairsUnescapedQuotesInSummaryAndFinding|testReviewRepairsLiteralLineBreaksButKeepsValidEscapes|testReviewAllowsWhitespaceOnFenceWithoutAcceptingSurroundingText|testUnreadableReviewerTextStaysWithTheFailedTaskAcrossReload|testReviewFailureDetailsPreserveVerbatimOutputOnlyDuringReview|testRepairedReviewsRequestOneCorrectionThenWaitForAcceptance|testMissingReviewVerdictDoesNotStartAnotherWrite|testRigErrorDefaultsAndSuccessfulFramesStayDistinct'
```

反向表以 `macos/Sources` 為路徑根。R6 把詳情截到 10 字，XCTest 只列出該測試的兩個失敗，未印長文字差異。SwiftPM 四項都用 `bash Scripts/test-swiftpm-consumers.sh`。另以 README 所用的相對路徑與套件識別字重跑成功。

## 證據檢查

對十份臨時改動做拒絕測試。每次恢復原輸入，重新比對輸出均與原檢查一致。

| 改動 | 實際拒絕原因 |
|---|---|
| 候選提交換成零值、macOS 目錄樹換成零值，各一次 | 不是同一候選版 |
| 任一來源檔摘要換成零值 | 來源檔不符 |
| 改寫 Mac 套件結尾 | 成功結尾筆數不符 |
| Mac 通過改為跳過 | 與先前具名結果不符 |
| Mac 通過改為失敗 | 出現失敗 |
| 移除獨立套件的一筆開始記號 | 起訖不完整 |
| 將獨立重播改為跳過 | 缺少成功的重播 |
| 將凍結測資第五筆呼叫次數改為 9 | 來源摘要改變 |
| 將對照表第五筆動作改為 ignored | 第五筆與原始預期不同 |

以上檢查與 [#356 選字時序](IME.md) 的行為觀察分開。UI 測試驅動成功執行，只表示有完成送鍵與記錄。是否真的交給執行器，另查替身收件、畫面與重開後的歷史。
