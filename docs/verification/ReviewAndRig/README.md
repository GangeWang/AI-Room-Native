# 專案複核與 VTS 骨架除錯列

Codex 於 2026-12-16 在 macOS 27.3（26C60）、Apple Silicon arm64、Xcode 27.0（27A266a）、Swift 6.4 執行。基底 [3576b17](https://github.com/GangeWang/AI-Room-Native/commit/3576b17d2d6bd2984354c0664275b3002217922e)，修復版 [49e4363](https://github.com/GangeWang/AI-Room-Native/commit/49e4363d384f53bf2d8a2634cb91544a60280c33)，macos 樹 `67f0efa56c6105086ba3f91ba74e5324af0d2ab4`。

[逐名清單](cases.tsv)與[反向驗證逐項表](mutations.tsv)包含本輪結果。測試只用合成專案、測試替身和隔離的本機錄影。未將帳號日誌、個人存檔或直播設定放進倉庫。

另從程式提交執行 `./Scripts/package-app.sh` 和 `./Scripts/install-app.sh`，確認沒有執行中的 AI Room 才將 899 版移至垃圾桶備援。安裝後為 0.5.1（902），Info.plist 指向 `49e4363`。本機簽章驗證及三個執行檔 SHA-256 比對通過，原始加密主檔雜湊未變。沒有接手鍵鼠執行正式版 UI 驗收。

## #353 複核回覆的處理

| 輸入 | 修復後預期與實測 |
|---|---|
| `不通過`、`未通過`、`沒有通過`、`通過`、`verdict: pass`、`verdict: changes` 等文字 | 無法判讀。文字中包含肯定字樣不會放行。 |
| 否定句夾帶 JSON 範例、陣列、物件後有其他文字、空回覆、缺欄位、非字串或未知決定 | 無法判讀。保留原文供呼叫端檢查，不拿局部範例當結論。 |
| `{"verdict":"pass"}`、PASS、單一完整的 JSON 程式碼區塊 | 明確通過。 |
| `changes`、既有的 `fail` JSON 回覆 | 依原有的退件次數、問題與異議規則處理。有效退件到達上限的行為未更動。 |

在原版加入四個失敗案例，四個都能重現問題。純文字「不通過」讓任務變成 done，整輪進入 acceptance。缺少 verdict 會多派一次寫入。達兩次退回上限時，純文字也能讓任務副本併入該輪。這裡的合併是專案的工作副本，原始目錄仍需擁有者驗收才寫回。

修正後透過 `ProjectFlowCoordinator` 跑三條整合路徑。以 `sample.txt` 為初始檔，測試替身只修改工作副本。無效回覆使該任務停在 `failedAt = reviewing`，保留退件數與前一輪的問題。該輪沒有得到這份變更。用測試保護器把暫停狀態寫入磁碟，重新載入並換一個協調器，按繼續後第一次呼叫仍是同一位複核者、同一目錄、唯讀。收到有效通過才看得到該輪差異，沒有重派寫入。原檔始終是 `Original fixture`。

## #347 只處理骨架除錯列

在原版以模擬傳輸送出含換行的失敗原因及錯誤 154，兩個檢查都看到 Core 加上的中文。修正後驗證下列行為。

- 傳輸失敗保留 `socket\nbusy`，送出幀數維持 0。無等待者的 API 錯誤記錄 154 和 `fixture 100%`，已送出的幀數為 1。缺資料時保留原本的 -1 和空訊息。正常回應不產生錯誤。
- 用測試客戶端完成連線，開啟 Codex 的 AI 骨架，經實際舞台取樣取得錯誤 123 和 `original`，Claude 沒有收到這份取樣。
- 同一份取樣在繁中、英文、繁中間切換，維持原細節、換行、百分號和數字精度。VTS 錯誤 154 仍顯示原文，不套用換模型失敗的專用提示。
- 其餘直播、OBS 和 VTS 通知的英文缺口仍由 #347 追蹤。

## 本機批次與重跑

在 `macos` 執行。全量預設未開真實 CLI 或雙 VTS。下表的重點測試與全量重疊。無畫面欄是獨立套件在 Mac 上執行。

```bash
swift build --build-tests -j 5
swift test --skip-build
focus='ProjectFlowTests|ProjectFlowExtrasTests|ProjectFlowCoordinatorTests|ProjectStorageTests|ProjectWorkspaceTests|LiveStagePresentationTests|LiveStageDirectorTests|LiveStageTests|LiveStageSetupTests|VTubeStudioClientTests|NativeVTSTests|ProjectPresentationTests|ArchitectureBudgetTests|CatalogCompatibilityTests|DeskReplayTests|OBSShowDirectorTests'
swift test -j 5 --filter "$focus"
swift test -c release -j 5 --filter "$focus"
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

| 批次 | 觀察 |
|---|---|
| Mac 全量 | 1,240 項，1,223 通過、17 預設跳過、0 失敗。Native 322 項及 Core 918 項。 |
| 獨立無畫面 | 226/226。增加專案及舞台測試檔，並將四個關鍵案例列為必要檢查。 |
| Debug、Release 重點 | 各 113/113，逐名逐結果一致。 |
| SwiftPM 外部引用 | 兩種建置均通過，產品和獨立呈現端都驗證了 129 鍵與兩種語言。 |
| 跨版本 | 對照[前版清單](../SwiftPM286/cases.tsv)，原有 1,425 筆 Mac 和無畫面結果無一消失或改變。Mac 新增 9 項，無畫面多執行 32 項，均通過。 |

## 反向驗證

在一次性副本依 [mutations.tsv](mutations.tsv) 的路徑，每次只把 `original` 一處替換為 `replacement`。從 `macos` 執行 `swift test -j 4 --filter 測試名稱`，核對命中的 XCTest 斷言，編譯失敗不計。每次還原完整檔案、核對 SHA-256，再用下列篩選重跑。共 9 次命中指定的失敗，每次還原後都通過 10/10。

```bash
swift test -j 4 --filter 'testOnlyAnExplicitReviewVerdictCanPass|testUnreadableReviewCannotMergeAtReturnLimit|testUnreadableReviewPausesAndRetriesOnlyTheReview|testRigSendFailureKeepsTheTransportDetail|testRigUnmatchedAPIErrorKeepsCodeAndMessage|testRigDiagnosticReachesOnlyTheConnectedMembersSample|testRigErrorUsesTheCurrentLanguageWithoutChangingTheOriginalDiagnostic|testRigSamplePreservesPrecisionSegmentAndDiagnosticDetails|testMissingReviewVerdictDoesNotStartAnotherWrite|testRigErrorDefaultsAndSuccessfulFramesStayDistinct'
```

## OBS 本機實錄

以與修復版逐檔核對的 400 份 macOS 輸入另建隔離副本，只在該副本加入觀測入口。沿用[本機錄影檢查](../RoomAndLiveSessions.md)。確認沒有現有錄製或直播，開啟 OBS 33.0.3，使用 QA 設定與場景。由 AI Room 控制本機錄影，觀察場景切換、字幕，連續兩次呼叫全部中止。工位和直播各取消一次，錄影開始、停止各一次。沒有推流，已還原原設定及場景集合並關閉本輪 OBS。

MKV 5.317 秒，H.264 1920×1080、AAC，完整解碼無錯。檔案保留在本機，SHA-256 為 `719a0fba98807830eb94833ffa693b47e1c2fffe37d9dd4d08a5d545369fbe0e`。

```bash
ffprobe -v error -show_streams -show_format input.mkv
ffmpeg -v error -xerror -nostdin -i input.mkv -map 0 -f null -
```

## 介面與驗收邊界

- 複核解析只負責辨識結果。是否繼續、能否合併留在任務流程。保留可讀寫的 `FlowReview.pass`，新增三態 verdict。錯誤沿用既有的存檔文字與失敗階段。沒有調整共用的茶歇室 JSON 解析，也沒有更改模型提示或存檔格式。
- `VTubeStudioClient.lastUnmatchedError` 和 `LiveRigSample.error` 由 `String?` 改為 `VTSStreamDiagnostic?`。外部直接讀取這兩個公開欄位的程式需處理 `.sendFailed(detail:)` 和 `.api(code:message:)`。Mac 依選定語言顯示，Core 不依賴呈現模組。為了測試真實取樣路徑，舞台可從內部注入建立客戶端的函式，保留既有公開初始化方式。架構與行數預算測試通過，未擴增 WorkbenchModel。
- 17 個預設跳過為 ZCode 4、Antigravity 4、指揮官 2、指揮室 1、工作副本 2、模型目錄 2、版本查詢 1、雙 VTS 1。這批未開額外帳號或 VTS 實例，未用真機故意製造 VTS 故障，未估計模型回錯格式的頻率。未執行 Windows 實測、公開推流或完整的 #236、#279。GitHub CI、Claude 覆核及前一版 899 的補測均另計。
