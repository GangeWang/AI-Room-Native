# #523 初審修正與作者複驗

> 本頁記錄 `9ef3280c` 的結果。[二審修正](../second-review/README.md)已更新 #524 結束時的行為，取代本頁「主檔不可讀時反覆要求結束不會覆寫」及反向 R18 的舊預期。

［驗證 Codex 2026-12-30 21:50 +08:00］對照[初審版 84e22271](https://github.com/GangeWang/AI-Room-Native/commit/84e22271449512fdc8a6ba9d227d2bf354089623)、[Claude 初審](https://github.com/GangeWang/AI-Room-Native/pull/523#issuecomment-8221213832)與[將 #524 併回本批的補充](https://github.com/GangeWang/AI-Room-Native/pull/523#issuecomment-8221370966)。程式提交 [9ef3280c](https://github.com/GangeWang/AI-Room-Native/commit/9ef3280c158e08f269499a2fbec25649845a2d85)，文件外識別碼 `13a0f943073c5ab113b87b21303fb2536875a20e`。[18 份變更檔的雜湊](inputs.tsv)取自實際測試副本。

## 發現與修正

| 項目 | 輸入和預期 | 作者驗證 |
|---|---|---|
| #493 舊缺檔 | 同一工位已有失去檔案的附件。依序在打字前、改字後立刻、自動存檔後做備份和匯出 | 三次均能取回當下的文字與舊參照。沒有偽造遺失的檔案內容。也驗過封存話題舊附件遺失、本機存檔失敗後另存新文字與可讀附件 |
| #493 新缺檔 | 以本次副本從同一份原檔解開的話題 ID 和原有附件 ID 判斷是否新加 | 首次沒有主檔、他人話題有同一個附件、剛加的檔案遺失，均拒絕做出缺少新檔的副本。補回後可重試。原已存在的匯出不會被失敗覆蓋 |
| #493 兩個漏測 | 複製未完成的匯入以模擬換機，並另外提供舊版明文主檔 | 新附件即使可解開，隔離期間仍禁止加入備份。經完整重試後，備份可讀。明文遷移改在手動備份剛結束時核對，排除後續讀檔或匯出代做轉換的可能 |
| #482 續談 | 同一輪送出前、收到部分文字時、完成後檢查真實請求選項和顯示 | 一般續談全程顯示。失效 session、重建工作副本、取消或中斷均不誤標。下一輪的資格仍由 `canContinueSession` 決定，顯示查本次實際選用舊 session 的回覆 ID |
| #524 最後半秒 | 指揮室已閒置，送出 owner 訊息後不讓主執行緒先讓出時間，立即結束、備份、匯出或還原 | 每個動作分別測試。結束後重開主檔、讀回手動備份和匯出、還原前取安全備份，都包含最後一次修改。共同待存的工位和指揮室在結束時只寫一次，沒有待存修改時不多寫 |
| #524 寫入失敗與壞檔 | 注入拒寫，另把主檔換成不可解讀的測試資料 | 拒寫時可攜副本仍保留新預算。結束會提醒，重試後存好。主檔不可讀時反覆要求結束不會覆寫。等待確認時保留原始位元組，確認後仍有可讀、含最後指揮室紀錄的安全備份 |

## 作者實測與重跑

| 全量 | 通過 | 跳過 | 失敗 | 較初審新增 |
|---|---:|---:|---:|---:|
| macOS | 2,472 | 17 | 0 | 15 |
| Linux | 1,915 | 9 | 0 | 15 |
| Windows | 3,083 | 9 | 0 | 15 |
| 合計 | **7,470** | **35** | **0** | **45** |

[逐套計數](suites.tsv)與[對照雜湊](compared.tsv)核對原有 7,460 筆名稱及結果。[新增 45 筆](added.tsv)來自每平台 15 個新測試，[35 項跳過](skips.tsv)與初審版相同。沿用[初審完整指令與環境](../README.md#重跑)。macOS 27.3 arm64、Apple Swift 6.4，Linux x86_64、Swift 6.4.3，Windows 11 x64 NTFS、Swift 6.4.4、.NET 10.0.405。三平台都用同一份末版內容。以下獨立重跑及刻意觸發的失敗不重複計入上表。

1. [初審回歸對照](focused.tsv)包括工位、隔離與架構檢查。首次測試還多了一次測試本身比對 URL 失敗，改成另開儲存位置實際還原並比對附件。以相同斷言在 84e22271 上重跑 83 項，有 3 項失敗。兩個 P3 修正後 83 項全過。加入首次備份、新建工作副本兩項後 85 項全過。
2. [#524 證據](command-observations.txt)與[臨時測試內容](command-test.txt)在只修兩個 P3 後取得。即時的兩份副本缺訊息，等 950 毫秒後重做就都有。把七個正式測試加入 WorkstationHostTests，在同一版的 93 項篩選測試中有 6 項失敗。修正後[擴為 147 項](workstation.tsv)全部通過。重跑可用 `swift test --filter WorkstationHostTests`、`swift test --filter ManualBackupDraftTests`、`swift test --filter DeskPageTests` 及 `swift test --filter TransferredRepairTests`。
3. [Mac 視窗與 AppDelegate](BatchOneWindowTests.swift)限測試副本。複製到 `macos/Tests/AIROOMNativeTests`，設定 `QA_WINDOW_OUT` 到可寫的空目錄，執行 `swift test --filter BatchOneWindowTests`。兩個 P3 修正後實看中英各三張狀態，最終版再產生六張並[逐一比對底部狀態列](view-compare.txt)，六張的底部 7% 像素均一致。用 WorkbenchModel 和 AppDelegate.attemptToQuit 驗證指揮室立即備份、密碼匯出、本機還原、匯入和結束。重開後再等 700 毫秒，主檔位元組保持一致。未終止使用者實際 App。第一次誤用不同的 TestStateProtector 讀同機檔，三個讀回點都拒絕。改成同一個測試裝置後兩項皆過，未變更產品保護。
4. [Windows 跨程序測試](Probe.cs)沿用[原測試專案](../windows/Probe.csproj)，依上一份說明編譯並以此次的 airoom-host.exe 重跑。先驗立即及延遲匯出與備份，再暫移測試資料夾內已寫入的合成檔。遺失期間讀取回報 `noSuchAttachment`。已有缺檔時，匯出在 168 毫秒內、備份在 47 毫秒內完成。兩地重開都保留文字和參照，原檔放回後位元組吻合。 [各次實測](windows-result.txt)。[Windows 14 組](windows-groups.tsv)的測試沒有重複或缺項。[資源紀錄](affinity.tsv)含 3,307 筆子程序抽樣，母子程序共用同四個實體核心（遮罩 255，0/1、2/3、4/5、6/7）。[測試封裝](package.json)解壓核對 611 個檔案及授權，[四組舊資料](migration.json)含一次中斷搬遷，原始資料可讀且重試不覆寫。
5. [OBS 33.0.3 實錄](obsSignalDrafts-measurement.json)沿用[同一套測試](../mac/LiveOBSRecordingCheck.swift)。含 #524 的最終版由 AI Room 開始及停止錄影，收到字幕，全部中止後工作取消，移除測試音源。H.264 1920 × 1080、AAC 48 kHz，5.250 秒、312 幀，實測 996.97 Hz。[12 份設定已還原](obsSignalDrafts-restoration.txt)。只有合成內容，無公開推流。
6. [69 次反向驗證](review-reverse.tsv)及[對照組](reverse-controls.tsv)列出 23 處各平台獨立觸發的條件、指定測試、失敗原因、原始與還原檔案雜湊。Mac、Linux 逐次替換並還原再跑。Windows 先編譯未啟用的條件版，每次只打開一項，還原所有原檔後重新編譯驗證。R03/R04、R05/R06、R10/R12 各共用一個條件位置。只認目標測試斷言或預期的錯誤，未把編譯失敗和零測試算入。
7. Windows 先前只含兩個 P3 的中間版完成 2,524 項根套件（2,515 過、9 跳過）、AIROOMCrypto 6 項與 Client 180 項。AIROOMFiles 的 `swift test list --skip-build` 持續耗用處理器，超過三分鐘無輸出。我確認其命令、父程序、當次建置目錄後中止該子程序，該版退出碼 1。這次沒有把中止視為套件通過。包含 #524 的最終版從頭重跑，另核對 AIROOMFiles 的 55 項。無足夠證據判定中間版列舉卡住的原因。
8. [階段及日誌雜湊](checks.tsv)涵蓋中間失敗。另跑 Mac 無畫面 738 項、Linux 無畫面 735 項、Linux 重播 36 項及兩端 Release。Linux CI 的工作站測試數量從 17 提升到 24。未連線真實模型、啟動雙 VTS 或查詢外部發版。舊版 .NET 在探索前排除三個外部服務類別，與首輪相同。沒有使用正式資料、實體鍵盤、WinUI 前景選檔、真正將磁碟填滿、安裝或發版。Claude 的額外案例和 CI 另計。

## 自審

附件差異按話題交給 BackupDrafts 計算。StateBackups 把實際驗證過的來源修訂交給它，比對和合併使用同一版本。檔案與隔離驗證留給 LocalStateStore。DeskEngine 在工作期間保有本輪識別碼，不改續談協定或存檔欄位。指揮室紀錄自行管理排程，WorkstationHost 負責接線，ArchiveState 合併結束時的寫入及失敗警告。強制存檔前驗證主檔，多一次讀取以保護異常檔案。一般閒置查詢不會做這次寫入。此輪沒有引入 UI 相依、新公開協定或新的存檔欄位。#496、#520、#521、#522 另案追蹤。
