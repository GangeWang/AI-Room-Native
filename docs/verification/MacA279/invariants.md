# 狀態不變量逐項核對

範圍是 [c3c6396 的清單](https://github.com/GangeWang/AI-Room-Native/blob/c3c6396ea8c0c927cf51267367427a3ea5ff0a35/invariants.md)。以下代表測試均在候選版執行通過，另外標出只做靜態核對及仍待實機的部分。各列代碼對應 [反向驗證清單](mutations.tsv)。反向驗證只證明指定變動會使對應測試失敗。

| 項目 | 輸入與預期，實際結果相符 | 候選版測試 | 反向案例 |
|---|---|---|---|
| I1 | 對 saved、memoryOnly、unavailable 取編輯和寫入權限。前兩種能編輯，只有 saved 能寫入。 | `testEditingAndWritingAreSeparatePermissions` | I1 |
| I2 | 以可讀存檔進入僅記憶體，改使用者名稱後主檔位元組不變。重啟儲存後 memoryOnly 自動清除。 | `testMemoryOnlyEditingNeverWritesAndEndsWhenSavingReturns` | I2 |
| I3 | 用兩個旗標切換三態，依序核對三態讀值與恢復後的旗標。 | `testTheStatusFollowsTheTwoFlags` | I3 |
| I4 | 讓新式與舊式專案進入合法可執行步驟，再停用儲存。原始資料夾、工作副本與請求數保持原狀。額外以工位路徑查詢確認不建立目錄。 | `testSuspendedRoundCannotWriteBackOrConsumeItsCopy` | P01–P16、G42 |
| I5 | 把目前檔案換成不可解讀的合成資料，再要求還原 A。在 Mac 同步通知內嘗試確認、取消及換成 B，仍等待原決定。另測工作入口和工位文字、附件。 | `testPendingMacRestoreRefusesAnotherBackupAndPortableImport`<br>`testMacRestoreNotificationCannotConfirmOrCancelItsOwnQuestion`<br>`testMacConfirmationNotificationCannotReplaceTheRestoreSource` | P17–P19、G01–G46 |
| I6 | 逐一製造各種忙碌條件並再按確認。問題與來源保留，待空閒可重試。 | `testEveryRestoreGateIndependentlyBlocks`<br>`testBusyMacConfirmationPreservesTheQuestionForRetry` | P17–P19 |
| I7 | 有未寫回的草稿時先拒絕還原，再放行。重載時看見已還原的新狀態、沒有舊草稿，回呼依次為指揮室、工作區、背景。另核對 BackupCenter 的儲存順序。 | `testRestoreWaitsForPermissionAndClearsDirtyDraftsBeforeReloading` | I7 |
| I8 | 啟動載入工位時停用儲存。已完成房間、指揮室和工位恢復，略過後續寫入和自動工作，仍保留模型探索與完成通知。 | `testSuspensionDuringLaunchPreventsLaterWritesAndAutomation` | I8 |
| I9 | 排入 800 毫秒延遲寫入，在暫停後直接查時鐘已無工作。在最後回呼到達前失去寫入權也不儲存。 | `testPendingAndCancelledRestoresProtectSafetyCopyAndAllowRecovery`<br>`testMemoryOnlyDraftCannotScheduleASave`<br>`testSuspendedComposerCannotStartOrFinishASaveOrOverwriteAFrozenDraft`<br>`testSuspensionFreezesOnlyTheDirtyTopicForTheSafetyBackup` | I9、G43–G45 |
| I10 | 實際呼叫 Mac 可編輯操作並檢查檔案，實際繪製兩個專案頁的中英文三態及恢復畫面。靜態核對按鈕停用條件，未完成正式版逐鍵操作。 | `testAfterACancelTheMemoryOnlyButtonsChangeMembersAndTheSavedFileStaysAsItWas` | I10、P20–P22 |
| I11 | 禁止編輯時直接執行成員修改、記憶匯入及提案，存檔與請求不變。進入暫存模式可改記憶。另核對現行 resolveProposal 已有 canEdit。 | `testNothingChangesWhileNoStateCanBeEdited`<br>`testEveryMemoryOnlyChangeWorksAndTheFileStaysAsItWas` | I11 |
| I12 | 不可用與僅記憶體時阻擋專案、排程、續談、圓桌與舞台工作。另以可存檔對照確認會收到有效請求。 | `testSuspendedProjectCannotStartPlanningOrAskAMember`<br>`testSuspendedLegacyProjectCannotWriteBackOrRequestReview`<br>`testDirectLegacyTaskEditsNeedPermissionEvenWithoutTheMacStore`<br>`testSuspendedDeskRejectsTopicChangesAndDoesNotCreatePersonalDirectories` | P01–P16、G11、G18、G24–G26、G31–G36 |
| I13 | 損壞檔啟動實測停止寫入。Mac 模型取消後再要求還原並確認，讀回來源內容。靜態比對設定頁的觸發、ContentView 的遮罩與獨立的無畫面入口。正式版按鍵待 #236。 | `testRestoreAfterAnUnreadableStartupRequiresItsSeparateConfirmation` | I13 |
| I14 | 核對 Swift 來源 800 行和測試 1,200 行上限，WorkbenchModel 為 42 個函式、28 個實例屬性，其中 3 個 Published。檢查 Core 匯入和獨立測試二進位的直接連結。 | `testWorkbenchMembersMatchBaseline`<br>`testCoreSourcesDoNotImportUIFrameworks`<br>`testSourceFilesStayWithinLineBudgets`<br>`testTestFilesStayWithinLineBudget` | I14 |
| I15 | 先留下未寫入的草稿，取消後在記憶體修改，再重試。安全備份只有首次暫停時的草稿，後來的編輯未進磁碟。 | `testRetryKeepsOriginalDraftButExcludesMemoryOnlyChangesFromEveryBackup` | I15 |
| I16 | 離線合成未知加密格式，沒有可用登入，能辨識格式無法解讀。未讀正式憑證、未對 ZCode 發請求。 | `testANewerEncryptionFormatIsNeverSentAsTheToken` | I16 |
| I17 | 假 CLI 回報會話確定遺失，下一次收到完整歷史且只重試一次。普通失敗不重送。 | `testMissingSessionFallsBackToFullPromptOnce`<br>`testZeroTurnFailuresDoNotResendHistoryOrReplaceTheOriginalError` | I17 |
| I18 | 在獨立工作區使儲存失敗。專案、房間和未套用副本都在，未移入垃圾桶。另測移動前中斷的復原。 | `testDeleteKeepsTheProjectAndCopiesWhenSavingFails`<br>`testRecoveryBeforeTrashReopensOnlyTheDeletedProject` | I18 |
| I19 | 取消選檔、拒絕寫入和模擬附件交易中斷。原附件保留，失敗未發布新議題或送出請求。 | `testPickerCancellationLeavesNoSealedAttachment`<br>`testFailedTopicSaveDoesNotPublishOrStart`<br>`testInterruptedAfterInstallationAndFailedRollback` | I19 |
| I20 | 讓房間沒有可回覆成員。草稿及待送排程保留，過期才記跳過。另測專案與圓桌是否如實轉報拒絕，忙碌、空白與過長都不送，正常輸入才出現發言。 | `testARoomWithNobodyToAnswerKeepsTheDraftAndTheScheduleUntilSomeoneIsBack`<br>`testRejectedScheduleWaitsQuietlyAndRecordsTheRightReasonWhenItExpires`<br>`testDiscussionDraftIsAcceptedOnlyIfTheProjectOrRoundtableActuallyPostsIt` | I20、G47–G48 |
| I21 | 以合成 PDF 和圖片驗證離線 GLM 交接順序、內容及取消後清理。缺第二檔不送。 | `testRoundtableForwardsBothFilesToGLMAndCleansUpAfterCancellation`<br>`testMissingSecondFileNeverSendsTheFirstOrLeaksItsPath` | I21 |

I9 在隔離副本的 `testSuspensionFreezesOnlyTheDirtyTopicForTheSafetyBackup` 內，緊接 `book.suspend(preserving: book.pendingBackupDrafts())` 加入 `XCTAssertFalse(clock.hasPendingSave)`。只移除 suspend 的取消動作時，時鐘仍有待辦。還原後保留額外斷言重跑兩次均通過。原測試檔已復原。

另驗下列候選條目，未增修正式清單。

- I22 通過 `testBusyConfirmationKeepsTheOriginalQuestionAndUnreadableBytes`。
- I23 通過 `testMissingRoomDoesNotResumeOrDecideForTheActiveMeeting`。
- I24 通過 `testDirectDoubleStopPreservesAnExistingRecordingAndCancelsOnlyOnce`<br>`testStopDuringBroadcastSetupClosesOnceEvenIfStartFinishesLate`。
