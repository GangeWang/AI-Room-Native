# Mac 累積驗收第一輪與兩項還原修正

Codex，2026-12-15，Asia/Taipei。對照 [be706a6](https://github.com/GangeWang/AI-Room-Native/commit/be706a6f25a0de86fd68589e3b4d41ec5d087e0b) 至 [6187a5f](https://github.com/GangeWang/AI-Room-Native/commit/6187a5f71b24be8f5f5d11c104be5e7156247edc)（合併 #313）。[專案修正](https://github.com/GangeWang/AI-Room-Native/commit/ed110a317625a027fa6f161231ff93cbca1c79fc)與[確認修正](https://github.com/GangeWang/AI-Room-Native/commit/f262fe1cfd159bd6864c7b56e34ce00b1c8c8799)分開測。兩個問題在基線和 #313 都能重現，無法歸因於 #313。#235、#236、#237 留待同一最終候選版複驗，#279 規劃 12 尚未簽核。

## 版本與數量

Apple Silicon，macOS 27.3（26C60）、Xcode 27.0、Swift 6.4。每輪比對測試全名及結果，包含獨立建置的五項。專項是全量的子集。三輪均零失敗，跳過的 17 項相同。下表不計故意改壞、探針、實機腳本或補測。

| 提交 | Mac 通過 / 總數 | 獨立無畫面 | 專項 | 與前次差異 |
| --- | ---: | ---: | ---: | --- |
| 6187a5f | 1,016 / 1,033 | 5 / 5 | — | 與 [main 的 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49493554148/job/152365831239) 的 1,038 筆一致 |
| ed110a3 | 1,020 / 1,037 | 5 / 5 | 96 / 96 | 原 1,038 筆一致，新增專案四案 |
| f262fe1 | 1,022 / 1,039 | 5 / 5 | 129 / 129 | 原 1,042 筆一致，新增 Mac 還原兩案 |

`macos` Git 樹依修正順序為 `c01b0a186643711ca75c95125bfb56d14183acb6`、`5994e15129754053a01de2b345ae5e222cf31e39`。每次從該樹匯出，覆核 Sources、Tests、Scripts 共 348 檔摘要，再在獨立副本加上 OBS 觀測或逐次反向驗證。每次僅保留當次改壞，還原後核對全數摘要。每組開始及最後重跑同一組對照測試。審查者可從 PR 的 macOS 工作日誌查各筆名稱與狀態。

```sh
# 在選定提交的乾淨副本
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 4 --filter 'ProjectStoresTests|ProjectFlowCoordinatorTests|ProjectFlowTests|ProjectFlowExtrasTests|LegacyProjectEngineTests|ProjectWorkspaceTests|WorkbenchStopAllTests|RoomHandoffTests|CommandRoomStoreTests|ArchitectureBudgetTests|DeskReplayTests'
swift test -j 4 --filter 'RecoveryTests|HeadlessDeskHostTests|BackupCenterTests|DeskReplayTests|StateRestorerTests|ProjectStoresTests|ProjectFlowCoordinatorTests|WorkstationRuleTests|MemoryOnlyEditingTests|QuitConfirmationTests|WorkbenchSettingsTests|ArchitectureBudgetTests|StateObservationTests|LaunchSequenceTests|ChatDraftBookTests|WorkbenchStopAllTests'
swift test --skip-build
bash Scripts/test-headless.sh
```

[重播輸入](../../macos/Tests/Fixtures/desk-replay.json) 的 SHA-256 為 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。Mac 和無畫面端比對同一組 16 點。在 6187a5f 隔離副本把第 5 點 `busy-reject` 的 `calls` 從字串 1 改為 2，實際仍為 1。`swift test --skip-build --filter DeskReplayTests` 和 `bash Scripts/test-headless.sh` 各五案只失敗 `testRecordedDeskAndRecovery`，還原原始位元組後各 5/5。初次冷建置逾時，完整重跑才採計。

## #235 累積差異及 SOLID

第一父系 64 筆，`git diff --numstat be706a6 6187a5f -- macos` 共 162 檔，增加 10,992 行、刪除 924 行。其中 Sources 的 86 個 Swift 路徑增加 3,552 行、刪除 811 行。`git diff --check` 通過。這輪核對改動清單並追查下列高風險路徑，保留最終逐檔複核。

- 單一職責與開放封閉。沿著 ArchiveState、LaunchSequence、BackupCenter 到兩個宿主比對還原。現在由 BackupCenter 決定能否取走確認，宿主只提供權限與重載操作。新舊專案在 Core 守寫入，UI 讀現有儲存狀態。單靠按鈕停用保護不到程式直接呼叫。
- 里氏替換。相同的不可讀檔、備份 A、另一來源 B 和忙碌狀態原先在兩個入口結果不同。修正後拒絕忙碌確認和換來源，閒置後能重試。專案另有允許模式的完成與停止測試。
- 介面隔離與依賴反轉。重用 RestoreHost、既有狀態與注入的檔案服務及執行器，不增加公開協定或改存檔格式。回報期間的旗標留在 Core 內部。檢查房間分派、停止、工作副本、刪除與附件交易。檔案行數、WorkbenchModel 成員、Core 匯入與伴隨程式的 PDFKit 連結由 ArchitectureBudgetTests 驗證。這次變更檔案沒有新增警告。

## #314 只在記憶體時的專案

使用 [ProjectStoresTests](../../macos/Tests/AIROOMNativeTests/ProjectStoresTests.swift) 的假執行器、備份、獨立工作副本及暫存 `sample.txt`。取消無法驗證的還原後，主檔維持原狀，起草卻送出一筆請求。新舊專案核准時都會改到原目錄，新版還多一筆結案請求。這是直接呼叫 Store 及 Core 的結果。預覽也會建工作目錄，因此一併封住。正常模式的驗收與停止保留。

四個邏輯回歸案例在 6187a5f 均失敗，加入 Mac 可用性欄位後再補該欄位的斷言。修正後四案通過。依下方選取順序標成 A 至 D。

```sh
swift test -j 4 --filter 'testSuspendedProjectCannotStartPlanningOrAskAMember|testSuspendedRoundCannotWriteBackOrConsumeItsCopy|testSuspendedLegacyProjectCannotWriteBackOrRequestReview|testSuspendedPreviewsDoNotCreateWorkspaceDirectories'
```

| 在 ed110a3 副本刻意改動 | 實際失敗與原因 |
| --- | --- |
| `chooseLead` 只查 `canEdit` | A，記憶體模式仍能起草，請求數增加 |
| `ask` 不查儲存 | A，成員收到額外提問 |
| `acceptRound` 及 `flowWorkspace` 不查儲存 | B、D，改原檔、消耗工作副本，且預覽建立目錄 |
| 只移除 `flowWorkspace` 的檢查 | D，預覽建立目錄 |
| `acceptProject` 不查儲存 | C，舊版原檔改變 |
| `reviewProjectWithClaude` 不查儲存 | C，多一筆審查請求 |
| 舊版 `projectChanges` 及 `projectPreview` 不查儲存 | D，讀差異或預覽建立目錄 |

還原後 4/4 通過，348 檔摘要一致。

## #315 確認來源與重入

[RecoveryTests](../../macos/Tests/AIROOMNativeTests/RecoveryTests.swift) 建立稱呼不同的 Backup A、Backup B、Portable 及內容為 `unreadable` 的主檔。還原 A 等待確認，令 `roomRunning` 成立再確認，應保留問題、副本和原檔。閒置後確認要讀回 A。另一案在等待 A 時直接要求 B 再匯入 Portable，原本會讀回 Portable。修正後確認仍為 A，之後才能另選 B。修正前兩案都失敗，[無畫面端](../../macos/Tests/AIROOMCoreTests/HeadlessDeskHostTests.swift) 的對照案已通過。沒有從正常 UI 強行製造忙碌回呼。

```sh
swift test -j 4 --filter 'testBusyMacConfirmationPreservesTheQuestionForRetry|testPendingMacRestoreRefusesAnotherBackupAndPortableImport|testBusyConfirmationKeepsTheOriginalQuestionAndUnreadableBytes|testRestoreCannotReenterFromItsCompletionReport|testRestoreQuestionMustWaitForTheReportingCallToReturn|testConfirmationReportCannotStartAnotherRestore|testCancellationReportCannotStartAnotherRestore'
```

| 在 f262fe1 的 BackupCenter 副本刻意改動 | 實際失敗與原因，依上列順序 A 至 G |
| --- | --- |
| 確認不查 `host.canRestore` | A、C，忙碌時錯誤還原，主檔被換掉 |
| 允許另一來源取代等待中的問題 | B、C，副本或最後載入來源改變 |
| 允許 `replace` 同步重入 | D、F、G，完成、確認或取消的回報中又啟動還原 |
| 允許 `confirm` 同步重入 | E，問題回報尚未返回就先確認 |
| 允許 `cancel` 同步重入 | E，問題回報尚未返回就先取消 |

還原後 7/7 通過，348 檔摘要一致。以上十二次的失敗都直接出現在斷言，沒有額外失敗或跳過。

## #236 安裝版與外部服務

在 6187a5f 執行 `./Scripts/package-app.sh` 與 `./Scripts/install-app.sh`，安裝版 0.5.1（819）。簽章驗證通過，套件與安裝版 41 個檔案摘要相符。前版另存，於新目錄試還原成功。這兩個安裝步驟會改變機器上的版本，單元測試不需要安裝。

- 僅用合成測試資料。使用獨立使用者資料目錄，確認 App 已寫入測試檔且正式檔摘要穩定，再讓 XCUITest 附掛到唯一已知程序。首次嘗試由 Xcode 啟動時隔離設定未生效，已在互動前中止。另一次一般啟動來源無法確認。兩次一般啟動附近均有加密存檔摘要變動，沒有比對解密內容，不能證明資料內容未變。後續隔離程序逐次檢查正式檔摘要。
- 設定 → 資料與備份 → 立即備份，預覽讀回合成稱呼 `ＤｅｓｋＱＡ３１３`。結束後，在新的空白目錄放入該手動備份及 24 位元組 `SYNTHETIC-UNREADABLE-313` 作為主檔。禁止在日用目錄製作這個測試狀態。
- 重開後「立即備份」停用。預覽該手動備份，點恢復、先備份再恢復，確認出現未驗證警告。取消後能編輯稱呼，狀態顯示只在記憶體，主檔和安全副本保留原始 24 位元組。首次斷言要求半形，實際輸入為全形 `ｍｅｍｏｒｙ３１３`，該次斷言失敗。下一次先精確核對全形值，再驗證編輯狀態及停用的儲存按鈕。
- 再選手動備份。第二次警告覆蓋時背景欄位不可存取，原檔未改，兩份安全副本都與受損資料完全相同。按「繼續覆蓋目前資料」，主檔為 3,519 位元組，備份按鈕恢復可用。正常結束再重開，稱呼還原為 `ＤｅｓｋＱＡ３１３`，未保留暫時修改，兩份副本不變。
- 實際切換工位、茶歇、圓桌、排程、專案、指揮室、直播與設定。工位驗收未通過，見 [#316](https://github.com/GangeWang/AI-Room-Native/issues/316)。Claude Code 工位送出前文字區是 `６１８７４５ｐｌｕｓ１`，送出後對話中卻顯示前次的合成草稿。停用模型送出後，Codex 工位全選舊稿改為 `ｒｅｄ１１２２`，等待並點空白處仍為新值，切去設定再回來卻退回舊稿。尚待釐清輸入法組字、XCUITest 及 App 的影響。
- 尚未用同一版實機完成茶歇、排程、評審、比稿、比較方案、新舊專案、指揮室和完整直播操作。單元及整合測試覆蓋部分行為。兩個修正尚未安裝，修正後須再驗受影響操作。

### 獨立連線檢查

只在 6187a5f 的測試副本，使用已登入帳號、空目錄和 `CLIProcessRunner` 唯讀模式。輸入 `Synthetic acceptance check. Use no tools. Reply with only <code>.`。Claude Code 回 `QUARTZ-2613`、Codex 回 `MINT-1527`、DeepSeek Harness 回 `PEAR-3941`、Gemini（Antigravity）回 `CEDAR-5308`。去除前後空白後四者均精確相符。這四案不在預設測試總數內，也沒有走工位輸入框。

17 項預設跳過，另開下列四項均通過。雙 VTS 由專案啟動，VTube Studio 1.35.10 依序使用 8001 和 8002，退出後兩埠釋放。未驗證模型動作、嘴形或實際人聲。請只在有測試帳號、原本沒有 VTS 實體時執行。

```sh
AIROOM_LIVE_CLI=1 swift test --filter 'LiveCLITests|testTheLiveReleaseRecordParses'
AIROOM_LIVE_VTS=1 swift test --filter testLiveLauncherBringsUpBothPortsInOrder
```

其餘 13 項未執行。ZCodeTests 四項因帳號方案僅限官方 App，僅驗離線行為。AntigravityLiveTests 四項、CommandCommanderLiveTests 兩項、CommandWorktreeSandboxLiveTests 兩項、CommandRoomLiveTests 一項涉及額外工具、讀寫或多步模型任務，本輪只送小額合成內容。完整名稱可由 CI 日誌篩選 `skipped`。

### OBS 實錄

沿用[本機實錄步驟](RoomAndLiveSessions.md)，確認無使用中實體或錄影。從乾淨匯出副本加入觀測，使用受控的工位及直播請求。本機 OBS 33.0.3，QA 工具選集合，AI Room 切節目場景、載入背景、傳送字幕並控制錄影。在兩筆請求都在等待時連呼兩次全部中止。每版各產生一段 5.250 秒 1920×1080 H.264/AAC 的 MKV。三版各有一次開始及一次停止，兩筆請求各取消一次。背景與字幕、ffmpeg 全片解碼、設定及場景復原、正常結束均通過。全程未公開推流。音軌存在無法證明人聲或口型正確。

[main 的 Linux Core 工作](https://github.com/GangeWang/AI-Room-Native/actions/runs/49493554090/job/152365831210) 仍是允許編譯失敗的診斷。#286 的四項平台相依尚在，未驗 Windows。PR 的 CI 與獨立審查請分別看該次工作及審查留言。

## #237 不變量對照

依[現行清單](../../invariants.md)與沿革檢查。以下列出能重跑的代表測試，`swift test --filter '<名稱>'`。除註明的實機、靜態檢查及修正前失敗外，所列案例在 f262fe1 均通過。測試驗到的操作不能外推到所有按鈕與所有輸入法。

| 條目 | 輸入、期望與實際觀察 | 代表測試 |
| --- | --- | --- |
| I1 | 切換三態，可儲存或只在記憶體時可編輯 | `testEditingAndWritingAreSeparatePermissions` |
| I2 | 只在記憶體編輯沒有寫入，恢復儲存後離開此狀態 | `testMemoryOnlyEditingNeverWritesAndEndsWhenSavingReturns` |
| I3 | 依兩旗標核對可存、只在記憶體、不可用 | `testTheStatusFollowsTheTwoFlags` |
| I4 | 不可寫入時外部檔仍會改動，#314 修正後原檔和副本保留 | `testSuspendedRoundCannotWriteBackOrConsumeItsCopy` |
| I5 | 等待中停用背景，拒絕換來源。Mac 直接呼叫原先違反，#315 後通過 | `testPendingMacRestoreRefusesAnotherBackupAndPortableImport` |
| I6 | 逐項阻擋忙碌還原。#315 修正忙碌時取走確認的問題 | `testEveryRestoreGateIndependentlyBlocks`、`testBusyMacConfirmationPreservesTheQuestionForRetry` |
| I7 | 還原時先清草稿再重載。另靜態核對替換、可儲存、重載、準備工作區、保存及啟動順序 | `testRestoreWaitsForPermissionAndClearsDirtyDraftsBeforeReloading` |
| I8 | 先復原再保存與啟動。載入中失去權限就停止後續動作 | `testSuspensionDuringLaunchPreventsLaterWritesAndAutomation` |
| I9 | 等待確認期間原檔與副本受保護，取消後記憶體草稿不排存檔 | `testPendingAndCancelledRestoresProtectSafetyCopyAndAllowRecovery`、`testMemoryOnlyDraftCannotScheduleASave` |
| I10 | 實機取消後可改稱呼但不能立即備份。專案按鈕靜態檢查，尚待修正後實機複驗 | `testAfterACancelTheMemoryOnlyButtonsChangeMembersAndTheSavedFileStaysAsItWas` |
| I11 | 禁止編輯時不改成員與記憶，允許暫改時主檔不變 | `testNothingChangesWhileNoStateCanBeEdited`、`testEveryMemoryOnlyChangeWorksAndTheFileStaysAsItWas` |
| I12 | 停用儲存時起草、請求與寫回原先可繞過，#314 後拒絕 | `testSuspendedProjectCannotStartPlanningOrAskAMember`、`testSuspendedLegacyProjectCannotWriteBackOrRequestReview` |
| I13 | 實機從 SettingsView 發起，ContentView 顯示遮罩。無畫面入口獨立，靜態比對兩個來源 | `testRestoreAfterAnUnreadableStartupRequiresItsSeparateConfirmation` |
| I14 | 來源上限 800、測試上限 1,200 行。WorkbenchModel 函式 42、實例屬性 28、Published 3，Core 不匯入 UI | `testWorkbenchMembersMatchBaseline`、`testCoreSourcesDoNotImportUIFrameworks` |
| I15 | 重試保留首次暫停時的草稿，排除只在記憶體的後續修改 | `testRetryKeepsOriginalDraftButExcludesMemoryOnlyChangesFromEveryBackup` |
| I16 | 離線提供無法解開的新格式，拒絕作為權杖 | `testANewerEncryptionFormatIsNeverSentAsTheToken` |
| I17 | 僅明確會話遺失才回退一次，普通失敗不重送 | `testMissingSessionFallsBackToFullPromptOnce`、`testZeroTurnFailuresDoNotResendHistoryOrReplaceTheOriginalError` |
| I18 | 刪除前保存失敗，專案及副本仍在。靜態對照日誌與移入垃圾桶順序 | `testDeleteKeepsTheProjectAndCopiesWhenSavingFails`、`testRecoveryBeforeTrashReopensOnlyTheDeletedProject` |
| I19 | 選檔取消不留封裝附件，存檔失敗不發布或開跑，涵蓋中斷復原 | `testPickerCancellationLeavesNoSealedAttachment`、`testFailedTopicSaveDoesNotPublishOrStart`、`testInterruptedAfterInstallationAndFailedRollback` |
| I20 | 無人可回時保留草稿與排程，超時記正確跳過原因 | `testARoomWithNobodyToAnswerKeepsTheDraftAndTheScheduleUntilSomeoneIsBack`、`testRejectedScheduleWaitsQuietlyAndRecordsTheRightReasonWhenItExpires` |
| I21 | 離線驗證 ZCode 附件轉交與取消清理，缺檔或格式錯誤時不送 | `testRoundtableForwardsBothFilesToGLMAndCleansUpAfterCancellation`、`testMissingSecondFileNeverSendsTheFirstOrLeaksItsPath` |

候選 I22 的忙碌確認見 #315，I23 的失效房間見[房間驗證](RoomTarget.md)，I24 的重送取消和收尾見[停止驗證](StopCancellation.md)及這輪 OBS。三者另列，未自行變更正式清單。
