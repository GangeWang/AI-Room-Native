# Mac A 段驗收與交接

**程式候選版 [c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35)，安裝版 0.5.1（846）。** 本輪完成 #318、#319、#235 及 #237 的逐項核對。#236 的正式版鍵鼠和輸入法流程尚待 macOS 本機認證，#279 規劃 12 仍待簽核，B 段未開始。

2026-12-15 至 16 日，Codex 在 Apple Silicon arm64、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4 執行。Mac 的 Git 樹為 `955dcc0b932ab620529213a45ccf9872ddbbfbd3`，涵蓋 362 檔。使用合成資料，未推流。CI 與他人驗收請分別看 PR 的 Checks 和討論。

## 證據與範圍

- [逐名測試結果](cases.tsv)列出 1,285 個名稱。預設套件 1,278 個項目和 7 個額外測試。個別重跑不重複加總。`-` 代表那個批次未執行此名稱，separate 欄是獨立驗證。
- [反向驗證](mutations.tsv)列出候選版的變更位置、移除與插入的內容、對應失敗、原因與還原結果。[不變量逐項表](invariants.md)把 I1–I21 對到測試及反向案例。I22–I24 是另驗的候選條目。
- [累積差異清單](paths.tsv)用 `git diff --numstat be706a6 c3c6396 -- macos` 取得。每列為一個路徑的增減行數。
- [獨立重跑用 Swift 程式](fixtures.md)包含圓桌、專案頁、語音、四個合成短答。它們沒有寫入正式 App。
- [固定基準的來源和輸入說明](../DeskReplay.md)、[測資](../../../macos/Tests/Fixtures/desk-replay.json)與[獨立執行腳本](../../../macos/Scripts/test-headless.sh)可供接手者使用。這輪只驗證 Mac 上移除 App 目標後的行為。Linux 與 Windows 建置仍在 B 段。

| 批次 | 通過 | 跳過 | 失敗 | 核對結果 |
|---|---:|---:|---:|---|
| be706a6 Mac | 753 | 17 | 0 | 兩個測試目標合計 770 |
| 9d4434d Mac | 1,086 | 17 | 0 | #327 合併後的 main |
| 9d4434d 無畫面 | 5 | 0 | 0 | 原重播 |
| c3c6396 Mac | 1,122 | 17 | 0 | Native 265，Core 874 含跳過 |
| c3c6396 無畫面 | 139 | 0 | 0 | 5 個重播及 134 個 Core 測試 |
| c3c6396 重點 | 188 | 0 | 0 | 已含在全量 |
| c3c6396 Release | 218 | 0 | 0 | 獨立副本、最佳化建置 |

比對模組、類別、函式與結果，be706a6 的 770 案和 main 的 1,108 案沒有消失或退步。兩個執行環境重用一部分測試，合計 1,261 通過、17 跳過。Release 及獨立套件各有 11、6 種既有編譯警告，依檔名與診斷訊息去重，對照 bc96bcf 沒新增。包含並行捕捉、未使用的回傳值、非同步測試鎖等，尚未宣稱 Swift 6 語言模式無警告。

## #235 累積審查與修正

從 [be706a6](https://github.com/GangeWang/AI-Room-Native/commit/be706a6f25a0de86fd68589e3b4d41ec5d087e0b) 檢視 macos 的 178 個路徑（94 個來源、80 個測試或測資、兩個腳本、套件與 README），增加 14,246 行、減少 1,076 行。核對啟動及還原順序、工作與存檔權限、附件交易、續談、排程及房間目標、任務副本與刪除、直播停止與回呼、文字輸入及畫面相依。舊存檔相容案例和架構預算通過。macos 累積差異及本 PR 差異通過 `git diff --check`。倉庫其他既有反向補丁內的空白沒有重排。

1. 在 be706a6 隔離副本和 bc96bcf 執行相同的直呼探針。取已載入的工作台，寫入合成損壞主檔並還原。預期等待時不變、取消後只可暫存。兩版都能改專案平行上限、每日開場、舉手與直播主題。取消後續談和點名各送出一筆替身請求。兩案各版合計八個斷言失敗。舊版依當時的 storageAvailable 及 memoryOnly 讀狀態。
2. 擴大到六個 Mac 流程。修正前 6 案共 32 個斷言失敗，另兩個工位案例共 19 個斷言失敗。包含圓桌繼續準備、公開與重算，查詢工位個人資料夾會建立目錄。c3c6396 以 `SuspendedWorkflowTests`、`DeskEngineTests`、`ChatDraftBookTests` 和各流程對照重驗。直接呼叫 Core 仍必須守住權限，至少要可暫存才能編輯，需工作或寫檔則必須可儲存。
3. 專案和圓桌原先收不到房間發言結果。現在拒收時保留草稿，包含無人回覆、忙碌、空白或超過 8,000 字。任務 4,000 字、補充 2,000 字用多碼位的 👩‍💻 驗邊界，到上限完整保留、超過時拒絕。舊有模型及存檔格式不變。
4. #318 兩個專案頁共用提示，僅記憶體和不可用的原因分開說明，恢復後消失。#319 準備有效方案與工作狀態，直接驗 11 個新式及 5 個舊式入口，逐個核對不可用、僅記憶體及可儲存對照。額外驗舊專案任務修改，不讓外層 Store 掩蓋 Core 的錯誤。
5. SOLID 靜態核對。View 處理呈現、輸入及清稿，Core 判斷可否接受並回報結果。房間、專案和圓桌共用既有注入的會議服務，正式實作和替身履行相同回傳契約。回傳值是原來缺少的收件結果，沒有新增 UI 依賴、容器或 WorkbenchModel 成員。**原始碼相容性**涉及 `RoundtableDeliberation.post` 和 `ProjectFlowServices.post`，外部實作需要回傳 Bool。現有 Mac 呼叫端、測試替身及無畫面組裝均已編譯。Windows 未改動也未驗證。
6. 靜態搜尋 Mac 畫面直接寫入 archive 的位置，核對選取、草稿和共用狀態的分工。畫面選取留在 App，編輯存檔由相應引擎執行。舊格式文字及報告仍有在 Core 本地化的路徑，未用顯示文字判斷發言成敗。規劃 12 尚待正式 UI 複驗和最後邊界確認。

## 重跑與反向驗證

在乾淨的 c3c6396 副本進入 macos，正常測試不設實帳號旗標。以下為使用的篩選器。Release 使用另一份相同副本。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift build --build-tests -j 5
focus='ProjectStorageNoticeTests|ProjectStorageTests|RecoveryTests|DeskReplayTests|ArchitectureBudgetTests|ProjectStoresTests|EditorInteractionTests|LiveSessionTests|RoomHandoffTests|WorkbenchStopAllTests|SavedStateCompatibilityTests|SuspendedWorkflowTests|ChatDraftBookTests|DeskEngineTests|LiveShowEngineTests|LiveStageSetupTests|ProjectFlowCoordinatorTests|RoundtableEngineTests|LoungeRoomEngineTests'
swift test --skip-build --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 4 --filter "$focus|DeskInputTests|DraftEditorTests|LegacyDiscussionDraftTests"
```

Mac 和無畫面宿主各自核對規劃 03 的同一份 16 點 JSON。雜湊 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。含正常、損壞還原、取消、兩個觀察者、拒絕與外部命令數。其他主要流程使用各自的既有斷言，沒有將它們假稱為 03 的歷史 JSON。獨立套件只複製 Core、測試、測資和替身，核對必要案例出現，使用 `otool -L` 排除 AppKit、SwiftUI、Combine、PDFKit 直接連結。

反向驗證每回都先從候選版匯出獨立 macos 目錄。依 [清單](mutations.tsv)的 source 與行號只改一項。Swift 檔路徑相對於 macos/Sources，行號從一算起，∅ 表示移除，文字中的 `\n` 表示換行。依 test 欄尾端的類別與函式執行 `swift test -j 4 --filter 'ClassName.testMethod$'`。先要求原版通過，再要求改錯版成功編譯、預期的測試因指定斷言失敗，還原 362 檔雜湊後重跑各組。編譯錯誤或未找到測試不算通過。

| 組別 | 反向驗證與還原 |
|---|---|
| P01–P22 | 16 處逐一移除專案檢查、3 處開放還原重入、3 處改錯提示。22/22 命中，還原後 21/21。 |
| G01–G50 | 逐一略過操作權限、改錯發言結果、移除長度檢查。50/50 命中，還原後 16/16。 |
| I 組 | 17 次獨立改動命中，還原 17/17。I4、I5、I6、I12 另由 P、G 組涵蓋。I9 加觀察斷言後也單獨重跑兩次通過。 |
| R 組 | 把 JSON 第 5 筆 busy-reject 的 calls 字串從 1 改成 2。兩端都只有 testRecordedDeskAndRecovery 失敗。還原後 Mac 5/5，獨立套件 139/139。 |

過程曾有四個須釐清的結果。還原重入第一版觀察太早，改在 A 已可見且確認尚未返回時試 B。G08 原先只穿過 Mac Store，補直接 Core 案後才抓到漏檢查。G50 的長文字使失敗輸出接在同一行，改用簡短斷言後重跑。I9 還原後的日誌比對多了一個跳脫符號，實際 XCTest 已過，修正比對再跑也通過。這些都以最終重跑為準。

## #236 實機、整合與跳過項目

**已安裝且直接啟動**。設定 Xcode 的 DEVELOPER_DIR，透過 `xcrun --sdk macosx --show-sdk-path` 指定 SDKROOT，再執行 `zsh Scripts/package-app.sh`、`zsh Scripts/install-app.sh`。本機預設 SDK 曾令打包失敗，明確指定後通過。執行 `codesign --verify --deep --strict` 並比對安裝前後 41 個檔案。保留可回復的舊版，用獨立位置試還原，未更動正式主檔。

- 只用 /Applications 的 AI Room Native 0.5.1（846），每次先確認無其他實例。把 CFFIXED_USER_HOME 指向獨立測試目錄，先確認 Application Support 確實在該處。以 StageA279、四成員、兩舊一新三專案等合成資料連續啟動及退出三次，核對加密檔及重開畫面。第二次退出時程序剛好在 pgrep 與 ps 之間消失，重新核對已退出，第三次也通過。
- 在另一個合成目錄放入損壞的 state.aesgcm。畫面顯示無法解密並停止寫入，輸入原樣保留。警示擋住一般退出，核實程序身分和測試目錄後只停止該測試程序。未把此例計為點選確認後的正常退出。操作前後正式主檔雜湊一致。

**另外實測**。模型和 VTS 使用的正式程式與 c3c6396 相同，當時的 macos 樹為 `38009427b4a2d2233654c0467bafd6e14c2d0ef9`。最後只補強 ProjectStorageTests 及 ProjectFlowCoordinatorTests，逐檔核對 Sources 與 Scripts 完全相同。下列各項使用隔離測試入口，不能據此代簽安裝版完整鍵鼠操作。

| 路徑 | 輸入、預期和實際結果 |
|---|---|
| 四個實帳號 CLI | 空工作目錄、唯讀、要求只回傳指定的合成短碼。Claude Code、Codex、DeepSeek、Gemini（Antigravity）依序為 QUARTZ-3281、MINT-3282、PEAR-3283、CEDAR-3284。去除首尾空白後四個都完全相同。 |
| 額外啟用的七個既有測試 | Claude、Codex 模型清單及版本記錄解析成功。Gemini 看藍色圖，另在空工作目錄寫出含 hi 的 hello.txt。全新無遠端測試 Git 倉庫由 Claude 更新 notes.md、Codex 新增 summary.md，兩位成員各自提交，指揮室回報完成，驗證分支和原倉庫。兩個 VTS 程序依序取得 8001 和 8002，測完只退出本次實例，兩埠釋放。 |
| 圓桌與專案畫面 | 使用實際 WorkbenchModel 與替身回覆。評審、比稿、比較方案使用兩位成員與 Tea menu，準備、公開、適用時採用、紀要、確認及重複交接。呼叫數依序 10、8、8，讀回 confirmed，材料各一份。NSHostingView 繪製新舊專案、繁中英文、已儲存／等待／僅記憶體／已恢復，共 16 張圖。狀態與字串有斷言，圖檔是渲染及抽看，沒有逐像素比對。從文件重建三個測試檔後在 c3c6396 重跑這兩案和語音，3/3。 |
| 語音 | 正式 SpeechPlayer 朗讀「AI Room 語音測試。」並測另一句中止。第一段收到 57 筆振幅、峰值 1、結尾 0。第二段遇到首個非零值要求停止，4 筆後回到 0。未作音質主觀評分。 |
| OBS | 先確認沒有使用中的錄製、直播及其他測試實例，選用獨立 QA 設定及場景，外部先開 OBS 33.0.3，由 AI Room 實際建立場景、接收字幕、開始本機錄影，連續發出兩次全部停止。工位及直播各取消一次、成功停止錄影並還原原本設定和場景集合。c3c6396 的 MKV 為 H.264 1920×1080、AAC、5.250 秒，ffmpeg 全片解碼成功。先前另有 5.269、5.250、5.250 秒三段驗證。前置檢查曾因測試 App 還在執行而擋下，關閉自己的測試程序後重試通過。全程沒有對外推流。 |

由已登入且有測試額度的環境手動選擇下列項目。VTS 須先確認沒有其他在用的實例，測完核對兩埠並退出本輪啟動的程序。OBS 的實機環境需要專用設定與輸出目錄，勿將正式直播設定作為測試目標。檢查影片可用 `ffprobe -v error -show_streams -show_format 錄影.mkv`，再用 `ffmpeg -v error -i 錄影.mkv -f null -`。

```bash
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'LiveCLITests|UpdateCheckTests.testTheLiveReleaseRecordParses'
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'AntigravityLiveTests.test(ReadOnlyRunsSeeAnAttachedImage|WritingRunsCanStillWriteInTheirWorkspace)|CommandRoomLiveTests.testASmallGoalEndToEnd'
AIROOM_LIVE_VTS=1 swift test --skip-build --filter NativeVTSLiveTests
```

預設跳過名單與兩個基線相同。尚未啟用的十個是四個 ZCode 實帳號測試（帳號限制，僅做離線驗證）、兩個 Antigravity 拒絕或跨工作區測試、兩個指揮官逐工具測試及兩個工作樹沙箱實帳號測試。後六個超出本輪實帳號小額合成短答、圖文及雙人工作流程的驗證範圍。逐名見 [cases.tsv](cases.tsv) 的 candidate 與 separate 欄。

**仍待 #236**。XCUITest 初始化時遇 macOS 本機使用者認證，未取得可操作的測試工作階段。以相同正式候選版、隔離資料完成下列流程再簽核 #279，請不要把既有測試、舊版紀錄或上述分項結果當成操作完成。

1. 在設定選擇備份，依次測還原、取消、暫存修改、重試、確認、正常退出及重開。比對原檔、首次草稿、安全備份和新存檔。
2. 對照 [#316 工位](../DeskInput316.md)、[#321 舊專案](../LegacyDiscussion321.md)和 [#322、#323 編輯器](../EditorUndoAndComposition.md)。以正式輸入法及滑鼠驗證全半形、組字、確認、取消、⌘Return、⌘Z、重做、新話題、還原焦點、兩成員和兩舊專案間切換、四彈窗關閉重開與實際收件者。
3. 從正式 UI 逐一驗可用工位、茶歇、排程、三種圓桌、專案、指揮室、直播和全部停止。沿用合成內容和本機錄影，核對儲存及重新開啟的結果。在 #236 補證據後再審 #279。
