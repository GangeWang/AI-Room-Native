# 專案複核與 VTS 骨架除錯列

Codex 於 2026-12-16 20:23 +08:00 在 macOS 27.3（26C60）、Apple Silicon arm64、Xcode 27.0（27A266a）、Swift 6.4 驗證。基底 [3576b17](https://github.com/GangeWang/AI-Room-Native/commit/3576b17d2d6bd2984354c0664275b3002217922e)，本次修復 [a0c2c2b](https://github.com/GangeWang/AI-Room-Native/commit/a0c2c2b0b4284f4ffc6fee7d482812a94b0e5a55)，`macos` 樹 `1e102a9023d10d84ed6519e08e66317e7a97fa75`。

[逐案結果](cases.tsv)涵蓋 Mac、獨立無畫面、Debug 與 Release 重點測試及 OBS。每次刻意改錯的程式、命中的測試、失敗原因和復原結果見[反向驗證](mutations.tsv)。倉庫只收錄合成輸入與去識別的檢查結果。帳號、原始日誌、個人存檔、錄影和直播設定留在本機。

## #353 回應 Claude 二審

[二審](https://github.com/GangeWang/AI-Room-Native/pull/355#issuecomment-7770101690)針對 [00e751a](https://github.com/GangeWang/AI-Room-Native/commit/00e751a7b9da7ce7f3072ef71cc6df849850d56b)。在該版只加入前三個解析測試和存檔測試，並保留原本的明確決定測試。執行下列篩選共 5 項，4 個新增測試失敗，合計 18 個斷言。原有測試含 17 個拒絕放行的輸入，修正前後都通過。

```bash
# 從 macos 執行
swift test -j 5 --filter 'testReviewRepairs|testReviewAllowsWhitespace|testUnreadableReviewerTextStays|testOnlyAnExplicitReviewVerdictCanPass'
```

| 案例 | 輸入及上一版問題 | 修正後預期與實測 |
|---|---|---|
| P1 | `changes` 回覆的 `summary` 和 `findings[].request` 含未跳脫的 `"Hello"`、`"Hi"`，先前判為無法判讀 | 正確退件。摘要、位置 `index.html` 與要求 `把 "Hello" 改成 "Hi"。` 逐字保留。 |
| P2 | `pass` 的摘要在字串內直接換行，先前無法判讀 | LF、CR、CRLF 皆通過且保留各自的換行。原本合法的換行跳脫、雙引號與反斜線也維持原值。 |
| P4 | 單一程式碼區塊的起始標記尾端有空白，先前無法判讀 | `json` 加空白、`JSON` 加 Tab 或無語言標記加空白都可讀。完整區塊內可以同時有 P1、P2 的格式問題。 |
| P3、P5 及其他拒絕案例 | 區塊前有說明、物件後接「以上。」、結尾接「不通過」、開頭標記夾字、未封口、陣列、兩個物件、未知決定 | 即使內部物件能修補，整份回覆仍無法判讀。缺少明確決定時一律暫停。 |
| 暫停與重開 | 退回一次後收到前後有空白、含「未通過」、🫖、LF、百分號、雙引號及 CRLF 的原文。上一版只剩錯誤摘要 | 暫停和存檔重開後，任務錯誤都含完整原文。共用提示只含摘要。會議室、前次退件要求、下一次複核提示都不帶入原文。重試成功會清除這筆錯誤。 |

- 先以嚴格解析讀整份回覆或完整區塊的內容，失敗才對同一份內容呼叫 `LoungeEngine.repairedJSON`。仍要求單一物件及明確的 `pass`、`changes` 或既有 `fail` 決定。共用修補函式新增對 Swift 視為單一字元的 CRLF 處理。沒有改用擷取局部物件的寬鬆入口。
- `testRepairedReviewsRequestOneCorrectionThenWaitForAcceptance` 使用合成專案與腳本回覆。第一次複核用 P1 退件，作者第二次收到完整要求，兩次都寫同一副本。下一次複核在有行尾空白的區塊以 CRLF 回覆通過。退件一次，任務完成，當輪只有 `sample.txt` 變更，停在等待驗收，原始檔仍是 `Original fixture`。
- `testReviewFailureDetailsPreserveVerbatimOutputOnlyDuringReview` 用繁中、英文及超過 6,000 字的原文測試呈現資料。確認保留前後空白、Markdown 文字與換行，單行、空字串細節及其他階段的錯誤不會多出詳情。**靜態檢查**確認任務區和看板使用同一個可展開的純文字詳情，允許選取，捲動區最高 140 點。沒有用實機點開 UI。
- 保存範圍限於該任務的現有 `error` 欄位，會隨重試清除。這項設計不另建永久歷程。複核期間其他多行錯誤也會將第一行以外的內容收在「複核詳情」。

## #353 原有誤判與續審

初版在 `3576b17` 重現四個失敗案例。純文字「不通過」讓任務直接進入驗收，缺少 `verdict` 會多派一次寫入，達到兩次退件上限時錯誤回覆仍可能讓任務合入當輪副本。原始目錄仍需擁有者驗收才寫回。

本次重跑純文字否定、缺欄位、退件上限與保留原文四條暫停路徑。透過 `ProjectFlowCoordinator` 確認 `failedAt = reviewing`，保留退件數與上次問題，當輪看不到未通過的變更。以隔離的測試存檔寫入、讀回並建立新協調器後繼續，第一個請求是同一位複核者、同一目錄、唯讀，通過後才看到當輪差異，沒有重派寫入。有效退件到達上限的規則未更動。

## #347 只處理骨架除錯列

在原版以模擬傳輸送出含換行的失敗原因及錯誤 154，兩個檢查都看到 Core 加上的中文。修正後驗證下列行為。

- 傳輸失敗保留 `socket\nbusy`，送出幀數維持 0。無等待者的 API 錯誤記錄 154 和 `fixture 100%`，已送出的幀數為 1。缺資料時保留原本的 -1 和空訊息。正常回應不產生錯誤。
- 用測試客戶端完成連線，開啟 Codex 的 AI 骨架，經實際舞台取樣取得錯誤 123 和 `original`，Claude 沒有收到這份取樣。
- 同一份取樣在繁中、英文、繁中間切換，維持原細節、換行、百分號和數字精度。VTS 錯誤 154 仍顯示原文，不套用換模型失敗的專用提示。
- 其餘直播、OBS 和 VTS 通知的英文缺口仍由 #347 追蹤。

## 本機批次與重跑

從 `macos` 執行。Debug 篩選會先建置測試。全量使用同一份建置。無畫面套件在 Mac 上獨立建置，重點測試與全量重疊。

```bash
focus='ProjectFlowTests|ProjectFlowExtrasTests|ProjectFlowCoordinatorTests|ProjectStorageTests|ProjectWorkspaceTests|LiveStagePresentationTests|LiveStageDirectorTests|LiveStageTests|LiveStageSetupTests|VTubeStudioClientTests|NativeVTSTests|ProjectPresentationTests|ArchitectureBudgetTests|CatalogCompatibilityTests|DeskReplayTests|OBSShowDirectorTests'
swift test -j 5 --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
swift test -c release -j 5 --filter "$focus"
```

| 批次 | 實測 |
|---|---|
| Mac 全量 | 1,246 項，1,229 通過、17 預設跳過、0 失敗。Native 323 項、Core 923 項。 |
| 獨立無畫面 | 231/231。將新增的五個 Core 測試列入腳本必要清單，缺任一項便失敗。 |
| Debug、Release 重點 | 各 119/119，逐名逐結果一致。 |
| SwiftPM 外部引用 | 兩種建置均通過，產品與獨立呈現端皆核對 129 鍵和兩種語言。 |
| 跨版本 | 對照 [00e751a 清單](https://github.com/GangeWang/AI-Room-Native/blob/00e751a7b9da7ce7f3072ef71cc6df849850d56b/docs/verification/ReviewAndRig/cases.tsv)，既有 Mac 1,240 項、無畫面 226 項、重點各 113 項和 OBS 1 項結果全數一致。Mac 新增 6 項，其中 5 項也在無畫面套件執行。`baseline` 欄仍對照[最初 1,425 筆](../SwiftPM286/cases.tsv)，名稱與結果都保留。 |

## 反向驗證

在一次性副本依 [mutations.tsv](mutations.tsv) 的路徑，每次只把 `original` 一處替換為 `replacement`。從 `macos` 執行 `swift test -j 4 --filter 測試名稱`，只接受指定 XCTest 的斷言失敗，編譯錯誤不計。還原整檔並核對 SHA-256 後再重跑下列篩選。F1a–F1d 與 F2a–F2e 為原有九組，R1–R8 為本次新增。共 17 組全數命中，每次還原後 16/16 通過。

R6 特別核對了兩次。限制詳情只剩前十字後，XCTest 列出指定的呈現測試失敗及兩個預期內的斷言失敗，沒有印出長字串的逐字差異。首次日誌檢查因找不到差異明細而中止。以另一份來源雜湊相同的乾淨副本先跑 16/16，再重做 R6，確認只執行指定測試、兩個失敗、沒有非預期錯誤。還原後再跑 16/16，接著完成 R7、R8。

```bash
swift test -j 4 --filter 'testOnlyAnExplicitReviewVerdictCanPass|testUnreadableReviewCannotMergeAtReturnLimit|testUnreadableReviewPausesAndRetriesOnlyTheReview|testRigSendFailureKeepsTheTransportDetail|testRigUnmatchedAPIErrorKeepsCodeAndMessage|testRigDiagnosticReachesOnlyTheConnectedMembersSample|testRigErrorUsesTheCurrentLanguageWithoutChangingTheOriginalDiagnostic|testRigSamplePreservesPrecisionSegmentAndDiagnosticDetails|testReviewRepairsUnescapedQuotesInSummaryAndFinding|testReviewRepairsLiteralLineBreaksButKeepsValidEscapes|testReviewAllowsWhitespaceOnFenceWithoutAcceptingSurroundingText|testUnreadableReviewerTextStaysWithTheFailedTaskAcrossReload|testReviewFailureDetailsPreserveVerbatimOutputOnlyDuringReview|testRepairedReviewsRequestOneCorrectionThenWaitForAcceptance|testMissingReviewVerdictDoesNotStartAnotherWrite|testRigErrorDefaultsAndSuccessfulFramesStayDistinct'
```

## OBS 本機實錄

逐檔核對 400 份 `macos` 輸入，在隔離副本加入觀測入口。依[本機錄影檢查](../RoomAndLiveSessions.md)先確認 OBS、AI Room、VTS 與錄影均未佔用。開啟 OBS 33.0.3，切換至 QA 設定及場景，由 AI Room 切換節目場景、載入背景、控制錄影及送字幕。實際收到字幕，連續兩次全部中止後，工位和直播各取消一次，錄影開始與停止各一次。OBS 日誌沒有啟動推流，原設定及場景集合已還原，本輪 OBS 已關閉。

MKV 為 5.184 秒，H.264 1920×1080、AAC，完整解碼無錯。SHA-256 為 `24d8e6399836a37072bf0e1718d3b5f29812f5b5fd9c1ffbb2449991ed351bbb`。

```bash
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json input.mkv
ffmpeg -v error -xerror -nostdin -i input.mkv -map 0 -f null -
```

## 介面與驗收邊界

- **SOLID 與回歸檢查**　解析器只判決定，任務執行器用內部錯誤傳遞原文，協調器分開處理存檔和提示，Mac 負責展開顯示。Core 沒有引入 UI。模型提示、存檔格式和 WorkbenchModel 未改。架構預算通過，本次最大原始碼 668 行、測試 742 行。與上一版相同批次按檔名和訊息比對，仍有既有編譯警告，未發現新增警告。
- **本 PR 既有介面變更**　`FlowReview.pass` 仍可讀寫。`VTubeStudioClient.lastUnmatchedError` 和 `LiveRigSample.error` 已從 `String?` 改為 `VTSStreamDiagnostic?`，外部直接讀取需處理 `.sendFailed(detail:)` 和 `.api(code:message:)`。舞台可在內部注入客戶端，既有公開初始化方式保留。
- **既有跳過與未測**　17 項為 ZCode 4、Antigravity 4、指揮官 2、指揮室 1、工作副本 2、模型目錄 2、版本查詢 1、雙 VTS 1。預設批次未開這些外部測試。未使用真實帳號估計回覆格式頻率，未故意讓真實 VTS 故障，未測 Windows、公開推流或正式版 #236、#279 的整套 UI。
- **版本與他人驗證**　[前一輪交接](https://github.com/GangeWang/AI-Room-Native/blob/00e751a7b9da7ce7f3072ef71cc6df849850d56b/docs/verification/ReviewAndRig/README.md)記載安裝的 0.5.1（902）來自 `49e4363`。本輪沒有覆蓋該安裝。Claude 二審測的是 `00e751a`，本頁的最新數字均來自 Codex 本機。GitHub CI 與 Claude 對本次提交的覆核另計。
