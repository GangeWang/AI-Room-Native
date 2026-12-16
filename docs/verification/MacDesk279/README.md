# Mac A 段第三批｜工位、備份、成員與更新提醒

Codex 於 2026-12-16 12:50 +08:00 記錄。基底 [#341 的 5c859d6](https://github.com/GangeWang/AI-Room-Native/commit/5c859d69be3e66825391641bd98a97318d91aa9e) 含 Claude 的驗證署名與不變量紀錄。程式 [ee1c0b9](https://github.com/GangeWang/AI-Room-Native/commit/ee1c0b96ab77ff1a59771e90eba4a45f71c2fe98) 的 macos 目錄樹為 `5dcc6a125e4700e2bcfe32ee3e5f6842adc717ce`。

## 行為及介面

[52 處回報與通知](events.tsv)依前一批的盤點逐處核對。表格列出原行號、這次的程式行及呈現端。工位的兩種復原結果共用 reportRecovery。通知和畫面訊息由 Mac 呈現，Core 仍依狀態與動作結果決定流程。保留提示詞、歷史紀錄、會話註記、記憶來源、附件選擇順序、排程開關及存檔格式。

| 範圍 | 結果 |
|---|---|
| 工位與選檔 | DeskReport 保留 30,000 字上限、執行器、未讀取檔名、缺漏清單及檔案處理結果。DeskNotice 分出完整回覆和未完成通知。附件匯入保留原始錯誤，Mac 在顯示時取文字。 |
| 備份、存檔與還原 | StateRestorer 交付替換來源、原始失敗與待確認副本。BackupCenter 區分取消、確認、匯出及還原結果。保留還原前的語言，暫停提示用還原後的語言。 |
| 成員與記憶 | 忙碌傳成員 ID，匯入分開傳總數與停用筆數，提議傳入姓名和有序條目。狀態與通知分開。 |
| 更新提醒 | 保留檢查中、連線失敗、有新版本及已是最新版本四種狀態，記錄每次變更當下的語言，Mac 產生顯示內容。 |
| 無畫面 | HeadlessDeskHost.Report 區分載入、寫入、工位、備份與成員。依事件判別原因，無須解析畫面字串。 |

**SOLID 與相容性**　引擎負責判斷，Mac 負責選詞。沿用服務回呼、RestoreHost、檔案存取和執行器注入，未新增 WorkbenchModel 成員。公開 Swift 回呼、StateRestorer 初始化及結果、UpdateReminders.status、附件錯誤型別均有原始碼相容性成本，外部 Swift 呼叫端需調整。保留事件發生時的語言資訊以維持回呼順序。移出 11 個僅作呈現的字典鍵，原先缺少英文翻譯的字串仍保留。#340 和 #342 各自追蹤，未納入本次重構。

## Codex 實測

使用 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0（27A266a）、Swift 6.4。帳號、更新回覆、備份金鑰和垃圾桶均用測試替身或獨立暫存位置。OBS 使用本機正式程式。

| 批次 | 觀察 |
|---|---|
| Mac 全量 | 1,164 通過、17 預設跳過、0 失敗。新增 12 個測試方法。 |
| 獨立無畫面 | 166/166。增加工位附件 1、成員操作 5、還原 4、更新提醒 3。 |
| 逐名比較 | [此批清單](cases.tsv)共 1,347 筆，與[第二批](../MacRoom279/cases.tsv)相比原 1,322 筆完全一致，增加 25 筆。兩端重跑的同名案例分別保留。 |
| 重點 | Debug 和 Release 各 243/243，清單完全一致。這部分與全量重疊，未加總。 |
| 架構 | 6 項架構測試通過，檔案行數、Core 禁用框架、原測試方法保留與 git diff --check 核對通過。Release 與無畫面各有 11、6 組既有檔名及警告內容，無新增。 |
| 固定重播 | Mac 與無畫面分別通過 testRecordedDeskAndRecovery。原 03 測資 16 點不變，SHA-256 為 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。 |
| 反向 | [15 組逐案清單](mutations.tsv)列出刻意改動、實際失敗的測試名、原因與還原筆數。每組 12 項均有執行，失敗符合預期，逐組還原後 12/12。 |

### 自審發現並修正的兩項回歸

將 5c859d6 的 macos 匯至獨立位置，逐檔核對 368 個 Git 物件，僅加進本次相同的測試方法。兩個情境在該版本都通過，本批初版都各有一個斷言失敗。修正後一起重跑 5/5，並在完整、Release 與反向驗證再次核對。

1. `testManualRecoveryReportsOutcomeThenBothSnapshotListsAndCanRetry` 用合成的舊工作副本，在移動第二份快照時回傳失敗。第一筆通知出現時同步將語言由英文改成繁中。初版第二筆通知把原英文摘要一起改成中文。現在保留第一筆摘要的語言，清理明細依當下的新語言列出已移動的第一份、保留的第二份和復原紀錄。再解除模擬失敗，確認重試後解除鎖定。舊版 1/1，初版 0/1，修正後 1/1。
2. `testFailedConfirmationKeepsTheLanguageFromBeforeMemoryOnlyNotification` 建立損壞的測試存檔，在等待確認時移除測試用還原來源，切換到記憶體編輯時同步切換語言。初版在通知後才讀取設定，改變了失敗訊息的語言。現在將出錯時的語言交給宿主。磁碟仍是原本的損壞內容，允許暫存編輯。BackupPresentationTests 舊版 4/4，初版 3/4，修正後 4/4。

若要重跑舊版對照，於獨立目錄匯出 5c859d6 的 macos。將本版的 BackupPresentationTests.swift 完整放入 Tests/AIROOMNativeTests，DeskPresentationTests.swift 只保留匯入、類別、測試資料夾、清理及第一個測試方法。執行下方前兩行的目錄及環境設定後跑 `swift test -j 5 --filter 'BackupPresentationTests|testManualRecoveryReportsOutcomeThenBothSnapshotListsAndCanRetry'`。在本批程式上可依反向清單的 snapshot-language 和 failure-language 分別復現錯誤。

### 其他測資與結果

- 工位依序測不存在的文字檔、第一份文字用完 20,000 字後再附 b.txt 和 a.txt，以及切成 DeepSeek 後送圖片。逐次拒收，缺漏名稱順序不變，保留原草稿，執行器零請求。成功及失敗回覆各一次，通知保留完整換行，未確認的執行紀錄仍保留在會話。
- 備份雙向切換繁中和英文。核對主訊息、排程提示、取消時的檔名、確認前的完整路徑、忙碌時保留問題、確認後原副本內容。模擬存檔失敗保留原始磁碟值及錯誤細節。
- 無畫面宿主輸入 30,001 字，取得 30,000 字拒收上限。再還原含自動閒聊的英文備份，收到正確來源、原語言和暫停資訊，未呼叫模型。
- 以兩條合成提議驗姓名、正文順序及持久化來源。停寫時不得報成功。另測更新查詢期間切換語言，結果保留完成時的語言，沒有向線上服務發出請求。

### 重跑

```bash
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='DeskEngineTests|DeskStoreTests|DeskDraftCoordinatorTests|DeskReplayTests|DeskWorkspaceTests|StateRestorerTests|HeadlessDeskHostTests|WorkstationSettingsTests|AttachmentImporterTests|MemoryOnlyEditingTests|MemberRosterActionsTests|SmallEngineTests|UpdateRemindersTests|BackupCenterTests|RecoveryTests|DeskPresentationTests|BackupPresentationTests|MemberPresentationTests|UpdatePresentationTests|ArchitectureBudgetTests|RoomPresentationTests|WorkbenchStopAllTests|SharedStateBridgeTests|WorkbenchSharedStateTests|QuotaAndStateTests|PlatformServicesTests|CodexPDFTests|ZCodeAttachmentTests|LaunchSequenceTests|LiveSessionTests|SuspendedWorkflowTests|ProtectedWriteTests'
swift test -j 5 --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 5 --filter "$focus"
```

反向驗證使用獨立副本。先取得 12/12 的對照，每次按 [mutations.tsv](mutations.tsv) 相對於 Sources 的路徑只改一處，以下列指令跑出指定失敗，還原該處再跑同一指令。

```bash
swift test -j 5 --filter 'testBackupAndImportUseOldLanguageForCompletionAndRestoredLanguageForPause|testUnverifiedCopyUsesPathThenFilenameAndKeepsTheConfirmedCopy|testFailedConfirmationKeepsTheLanguageFromBeforeMemoryOnlyNotification|testArchiveSaveAndRestoreFailuresKeepTheirDetailsAndTheStoredValue|testHeadlessDeskSeparatesLoadInputAndRestoreReports|testAttachmentRefusalsPreserveExecutorAndOrderedNamesWithoutSending|testDeskNoticesKeepTheReplyAndFailedRoundsKeepTheOriginalWarning|testManualRecoveryReportsOutcomeThenBothSnapshotListsAndCanRetry|testRepeatedStopKeepsTheDeskBusyUntilTheCancelledRunSettles|testProposalNoticeRetainsMemberAndEntryOrderWithoutChangingSavedOrigins|testLosingTheEditRightSavesNothingAndShowsNoSuccessNotice|testAnnouncedResultsKeepTheLanguageAtCompletion'
```

### OBS 與未測範圍

核對 379 份輸入的 SHA-256，再於隔離副本加入本機驗收入口。確認沒有其他 OBS、AI Room 或 VTS 實例。使用獨立 QA 場景、合成工位與來賓，讓 AI Room 切換場景、送字幕、啟動 OBS 33.0.3 本機錄影，連按兩次全部中止。收到字幕與錄影起停事件，工位和直播各取消一次。設定與場景復原，本次實例退出。ffprobe 顯示 5.317 秒 H.264 1920×1080 及 AAC，使用 `ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null -` 全片解碼成功。無公開推流。原始影片與本機日誌另存。

17 筆預設跳過與上批相同，含 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、版本查詢 1、VTS 1、ZCode 4。本批未啟用付費實帳號、VTS、正式版本查詢或 Windows。ZCode 只做離線。以上是 Codex 本機結果，CI 和他人驗證另外記錄。尚待其他顯示分離、同一候選版完整執行 #236、複核累積變更和不變量，通過後再建立 A 段基線。
