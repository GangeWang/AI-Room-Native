# Mac A 段第五批｜專案與指揮室的顯示分離

Codex 於 2026-12-16 14:23 +08:00 記錄。比對 [#345 的 ae00434](https://github.com/GangeWang/AI-Room-Native/commit/ae00434d6c9e7c4775370d39a4ea05ad47b3ca21) 與 [本批程式 b8819ba](https://github.com/GangeWang/AI-Room-Native/commit/b8819ba7028c94990a216e290549f5f12b43a1a8)。程式目錄樹 `83f23c79f1ee839a14b50048c591ffc2dc578dae`。#279、#236 的同版總驗收仍待完成。

## 改動與審查

[49 處回報對照](events.tsv)涵蓋原清單最後的 37 處專案回報與 12 處指揮室回報，含轉交點。另核對核准通知的來源、工作進度、狀態清除、指揮室錯誤與交回結果。

| 範圍 | Core 保留 | Mac 呈現 |
|---|---|---|
| 專案與舊專案 | 使用者操作的接受或拒絕、上限、工作階段、任務 ID、錯誤與副本 URL | 狀態文字、各任務的顯示順序、驗收及完成通知 |
| 額度 | 以舊格式寫入等待階段、恢復旗標、執行器及重設時刻 | 用通知發生時的成員與專案名稱組句 |
| 指揮室 | 核准、預算、問題、交回分支、錯誤原因和當時的語言。提問通知先取 200 個字元，紀錄保留全文 | 還原錯誤文字、分隔符號，以及優先使用 PR 網址的通知 |

**SOLID 與回歸檢查**　分開流程決策與文字呈現，讓 Mac 和無畫面端沿用注入的回呼接收資料。沒有新增服務協議、WorkbenchModel 成員或 Core 對畫面框架的相依。外部 Swift 呼叫端需更新專案事件、指揮室通知、lastError 和交回失敗的型別。為相容舊存檔，工作階段的既有儲存文字仍由 Core 提供。比較修改前後的操作、存檔、記錄與提示詞，核對原測試名稱、固定資料和檔案長度。Release 與獨立套件各有 11 和 6 組原有警告，按來源檔名與警告內容去重，未增加。

## Codex 本機實測

Apple Silicon，macOS 27.3（26C60）、Xcode 27.0（27A266a）、Apple Swift 6.4。
Mac 全量 1,199 通過、17 既有跳過、0 失敗。獨立無畫面 182/182。
Debug 與 Release 重點各 243/243。與 #345 程式 4b889b8 既有 1,380 筆結果逐名相同，
新增 18 筆全過。兩種宿主各自跑 03 固定基準，不更新原始 JSON。
六項同檔測試在 ae00434 與本版各 6/6。輸入包括 8,001 字訊息、4,001 字任務、
2,001 字補充、合成方案、工作中取消、兩次額度恢復檢查、指揮室額度及切語言後的儲存錯誤。
預期拒絕時不派工、進度可清除、不重送、通知和存檔保持原值，結果符合。
以獨立 QA 場景使用 OBS 33.0.3。AI Room 切場景、送字幕、本機錄影、連按兩次全部中止，
工位與直播各取消一次。5.184 秒 H.264 1920×1080 和 AAC 完整解碼，設定及場景復原。
上述為本機驗證。CI 與 Claude 對 #345 的檢查不計入本批。
17 個既有跳過需實帳號、外部服務或 VTS。未做正式安裝版總驗收、對外推流或 Windows。

[逐名清單](cases.tsv)將原版、此次全量、Debug 重點和 Release 重點分欄。短線代表該組未執行此項。Mac 內含 App 318 項與 Core 898 項。無畫面套件另外編譯，包含指揮室儲存拒絕、方案及額度階段。新增 Mac 15 項、無畫面 3 項，合計 18 項通過。這份中間版另以 860 版清單預檢，保留原有 1,304 筆，10 次刻意破壞驗收資料皆遭拒，復原後結果相同。固定重播檔 `desk-replay.json` 的 SHA-256 為 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。

### 案例與結果

1. 合成 Tea 專案用繁中和英文各送一次過長訊息及任務補充，舊專案不選目錄。兩版都回報正確的限制和理由，沒有模型請求。另以 4,000/4,001 和 2,000/2,001 個組合字元核對界線，超長時沒有存下截斷的前綴。
2. 替身產生單輪方案。核對負責人、規劃、執行、工作副本、報告、驗收、總結與完成通知。原始 sample.txt 只在接受後更新。保留同名任務的獨立 ID，移除其中一項後另一項仍在。進度在結束時清除。暫停時遇到額度錯誤，整體工作沿用暫停階段，個別任務保留指定階段。
3. 用替身卡住規劃工作，預填舊狀態再中止。兩版都清掉狀態與進度，存檔為暫停，沒有完成通知。模擬副本移動與還原都失敗，Core 回報副本位置，Mac 在兩種語言都保留不要結束 App 的警告、完整路徑及原因。
4. 以一小時後重設的合成訊息觸發等待，重設前與重設後兩次檢查，恢復只通知一次，已寫回且不派工。切換語言後確認指揮室等待階段與通知語言一致，先前的儲存錯誤維持原語言，清除後的新錯誤改用新語言。
5. 以本機工作樹、替身指揮官和本機 Git 遠端核對刪檔核准路徑、預算用完、200 個 🍵 加上「最後」的提問及交回分支。連報兩次完成，原行為是兩次通知、同一張卡。沒有建立真正的遠端 PR。另以合成 URL 核對優先顯示連結，未取得時回退至分支名稱。
6. 以 394 份輸入檔逐一比對 SHA-256，在隔離副本加入本機 OBS 驗收入口，確認沒有占用的實例與輸出。使用合成來賓與專用 QA 場景，確認背景載入、送出字幕和啟停錄影，連按兩次全部中止。實際收到字幕、工位及直播各取消一次，原設定和場景復原，本輪 OBS 實例退出。`ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null -` 完整解碼成功。未驗證正式安裝版的真人操作、可聽音量與真實 VTS。

### 重跑

自倉庫根目錄執行。套件的無畫面腳本會自行建立暫存套件。

```bash
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'ProjectFlowCoordinatorTests|QuotaAndStateTests|SmallEngineTests|ProjectStorageTests|ProjectStoresTests|ProtectedWriteTests|RoomHandoffTests|CommandRoomStoreTests|CommandRoomHubTests|CommandRoomEngineTests|CommandRoomDeliveryTests|CommandWorktreeTests|DeskReplayTests|LiveSessionTests|ArchitectureBudgetTests|WorkbenchStopAllTests|ProjectPresentationTests|CommandPresentationTests|ProjectOutputCompatibilityTests|InterfaceLanguageTests|RoundtableTests|SuspendedWorkflowTests|RoomPresentationTests'
swift test --skip-build
swift test -c release -j 5 --filter 'ProjectFlowCoordinatorTests|QuotaAndStateTests|SmallEngineTests|ProjectStorageTests|ProjectStoresTests|ProtectedWriteTests|RoomHandoffTests|CommandRoomStoreTests|CommandRoomHubTests|CommandRoomEngineTests|CommandRoomDeliveryTests|CommandWorktreeTests|DeskReplayTests|LiveSessionTests|ArchitectureBudgetTests|WorkbenchStopAllTests|ProjectPresentationTests|CommandPresentationTests|ProjectOutputCompatibilityTests|InterfaceLanguageTests|RoundtableTests|SuspendedWorkflowTests|RoomPresentationTests'
bash Scripts/test-headless.sh
```

另將 `git archive ae00434d6c9e7c4775370d39a4ea05ad47b3ca21 macos` 解到空目錄，核對 387 份基底檔。只將本批的 `Tests/AIROOMNativeTests/ProjectOutputCompatibilityTests.swift` 放入舊版相同位置。兩份 macos 各跑 `swift test -j 5 --filter ProjectOutputCompatibilityTests`，使用同一組預期值。

反向驗證使用以下篩選條件，在副本依 [逐項改動、實際失敗、原因與還原](mutations.tsv) 執行。先確認 16/16，每次只改一處，核對預期的測試確實失敗，還原後再跑到 16/16。第 12 組首次嘗試從 Mac 呼叫 Core 的內部建構式，編譯失敗，未列為測試命中。復原後重跑 16/16，改在 Core 強制用英文才觸發預期的文字斷言。全部 16 組都以可編譯的改動驗證，最後重比對所有檔案。

```bash
swift test -j 5 --filter 'testBothProjectStoresUseTheCurrentLanguageForRejections|testPlanningShowsTheLeadThenClearsAndNotifiesOnce|testAPlanRunsItsRoundInACopyAndWritesOnlyAfterAcceptance|testStoppingAnActivePlanClearsStatusAndProgressWithoutACompletionAlert|testDeleteWarnsWithCopyLocationIfMovingAndRestoringTheRecordBothFail|testDeletionRecoveryKeepsTheWarningAndCopyLocationInBothLanguages|testLegacyReportsKeepTheFailureReasonAndTheReviewWarnings|testPausedJobRetainsTheSavedStageAndTaskCallsKeepTheirOwnLabels|testProgressSortsRenderedLinesAndKeepsDistinctTasksWithTheSameTitle|testProjectQuotaRecoveryIsSavedAndDoesNotResendOrNotifyTwice|testCommandQuotaUsesTheCurrentLanguageAndStoresItsStage|testCommandErrorKeepsItsOriginalLanguageUntilCleared|testOwnerMessagesWaitWhilePausedAndAQuestionReachesTheOwner|testADeletionWaitsForTheOwnerAndIsCommittedOnceApproved|testARoomOutOfBudgetPausesUntilTheOwnerRaisesItAndApproves|testUnclaimedFileOrderAndHandBackURLFallback'
```

### 待辦和驗證界線

- 17 項跳過與 #345 相同。Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、版本查詢 1、VTS 1、ZCode 4。實帳號、網路或真實 VTS 的選用測試未開啟，ZCode 僅離線。CI 和他人審查另計。
- [四處既有文字判斷](controls.tsv)及共用字典仍在 #279。工位、房間、舊專案的更新條件要改用明確狀態並核對短回覆、亂序、失敗與切換語言。字典有 129 個鍵，[逐鍵出現位置](dictionary.tsv)只統計兩個來源目錄內的完整字串常值，未命中不代表沒用到，仍要檢查動態鍵與舊存檔。英文介面仍沿用部分中文專案提示，本批以相容為準。
- #345 的 #346 和 #347 屬另一輪議題。本批不處理那些問題。待顯示分離完成，再以同一個候選版跑 #236、#279，覆核 #235、#237 及不變量，通過後才能建立 A 段基線。
