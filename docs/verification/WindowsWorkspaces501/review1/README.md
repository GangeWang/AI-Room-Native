# PR #504 初審修正與實機複驗

本輪程式為 `aafb19f0`。提交前的原始碼基準為 `b0b63f20`（原程式 `6d8d2028`）。這份紀錄只列本輪，初次驗收保留於[上一版紀錄](../README.md)。#501 的第 1–6 項與 #497、#500 一起複驗。第 7–9 項及第 14 項的共用啟動仍需後續驗收，兩條線確認後才可手動結案。

## 初審對照

| 意見 | 本輪做法 | 可以重跑的測試 |
|---|---|---|
| 1　固定副本殘留 | 不接管既有目錄，也不刪除別人的檔案。首次呼叫另取備用位置。續談記住該位置，身分或位置不符時不用舊對話權杖。 | DeepSeekCopyTests 的殘留、並行、成員隔離、重開及損壞提示 |
| 2　180 字元的子檔 | DeepSeek 在原目錄和備用目錄都保留深層檔案。實際程序工作目錄上限、一般 CLI 的子路徑預檢及敏感資料過濾仍有效。 | WindowsCLIDirectoryTests、DeepSeekCopyTests、[官方程式實測](deepseek/README.md) |
| 3　選定位置上層有 junction | 核對並保持使用者選定前綴和實際落點的目錄控制代碼。私有子目錄、工作樹父資料夾替換仍拒絕。原工作資料無法核對時，不先搬走編輯中的副本。 | WindowsRecycleRootTests、WindowsCommandRetirementTests、WindowsProjectRecycleTests |
| 4　單筆損壞拖垮清單 | 本機與外部逐筆列示。多檔、壞收據、換內容、備份複製、離線或非正規名稱顯示位置，無操作權。同號衝突兩筆都擋。搬移失敗時撤銷可核對的空索引。 | WindowsRecycleListingTests、SettingsRecycleTests、RecycledCopiesTests |
| 5　狀態備份已還原 | 同一專案和同一房間可接回副本，仍核對建立時間、路徑、空位及收據。看待驗收專案及明細預覽不建目錄。取回以前不讓驗收或退回先建立空副本。 | WindowsProjectTrashPageTests 覆蓋新、舊命名與兩輪刪除還原，WindowsProjectRecycleTests 覆蓋衝突 |
| 6　占用提示 | 還原、永久清除、重試前都檢查占用。清除中斷時保留可重試的狀態，不能還原半份內容。 | WindowsRecycleRootTests 的實際占用、WindowsRecycleListingTests 的注入失敗 |
| 7　永久清除後的專案卡 | 只有完成清除且收據和身分仍一致才撤銷相符的中斷紀錄。清除未完成、收據已更新或來源無法辨識時保留。 | WindowsProjectRecycleTests、WindowsProjectTrashPageTests |
| 8　結構、測試、用詞 | 驗證同名父資料夾被替換。移除已無入口的 WindowsDiscardReview 和 6 個舊測試。提示改用「字元」，計數仍按 Windows 的 UTF-16 單位，檔名照原文顯示。 | WindowsCommandRetirementTests、HostWordsTests、WindowsCLIDirectoryTests、[替代清單](removed.tsv) |

### 結構複核

回收交易原先直接呼叫檔案系統，導致讀取、搬移或清除失敗很難穩定驗證。現在由 WorkspaceRecycleIO 注入正式或測試實作。介面保留收據與控制代碼的生命週期，避免呼叫端自行拆開核對與操作。Bin 排交易次序，Catalog 管理索引，Host 核發一次性操作資格，WinUI 顯示狀態。這次只針對回收交易落實相依反轉，未重構全部既有檔案服務。檢查核心依賴、行數限制及兩端 WorkbenchModel 基線，未更改基線型別，未放寬檢查。

DeepSeek 只用固定長度的小檔提示備用位置，最多使用 256 個暫存檔。每次嘗試最多找 16 個備用目錄。提示不存原文、路徑、金鑰或對話識別碼。新回覆如果無法安全記下位置，保留回覆並停止提供該次續談。沒有自動刪除未知殘留目錄。

## 實測資料

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64、Swift 6.4 | 2,326 | 17 | 0 |
| Linux 7.3.9 x86_64、Swift 6.4.3 | 1,775 | 9 | 0 |
| Windows 11 x64、Swift 6.4.4、.NET 10.0.405 | 2,839 | 9 | 0 |
| 合計 | 6,940 | 35 | 0 |

與上一版比對全名，新增 37 筆，少 7 筆。6 筆隨淘汰入口移除，1 筆改由永久清除成功後立即撤銷收據的新行為接替。35 筆跳過項目不變，含 34 筆需啟用即時 CLI 或外部服務的測試及 1 筆雙 VTS。共核對 21 個 Windows 工作及 10,378 筆子程序樣本，均在指定 CPU 集合內。

[逐項比對](cases.tsv) · [各組統計](suites.tsv) · [新增](added.tsv) · [移除與接替](removed.tsv) · [跳過與條件](skips.tsv) · [舊版排除](legacy-exclusions.tsv) · [受測來源](sources.tsv) · [Windows 資源限制](cpu.tsv) · [Mac 與 Linux 檢查](unix-checks.tsv)

- Mac 與 Linux 的主套件、兩個子套件、模組依賴、無畫面重播及 Release 建置沿用[前輪重跑步驟](../README.md#重跑)。Linux 用 ELF 依賴檢查。列舉結果與實跑逐一核對，複驗、重播、真機探針和反向測試都不重複計入。
- WinUI x64 Release 建置為 0 警告、0 錯誤。Windows 11 x64 26300，NTFS，Swift 6.4.4、.NET SDK 10.0.405。本輪系統長路徑值 0。前輪 `6d8d2028` 的[開關對照](../long-path-flags.tsv)各 80 項通過，這次沒有重改整機設定，不把前輪結果列為本輪開啟狀態實測。所有測試和建置程序共用實體核心 0–3 對應的邏輯處理器 0–7，Job mask 255，Swift `-j 4`、MSBuild `-maxcpucount:4`。測試程序移除備份與還原特權。工作目錄在 E 槽，樹狀檔案測試使用 E 槽暫存，其餘使用 C 槽合成暫存。沒有接觸正式工作副本。
- 主套件以 `swift test list` 探索後分成互斥批次，逐批 `swift test --skip-build -j 4 --filter`，使用原專案的 Windows 測試檢查器核對。腳本基準為 `aada2df1`。另跑檔案及加密子套件、Windows 測試檢查器本身、Client、WinUI x64 Release 與舊版 .NET 離線套件。舊版的 3 組即時整合排除條件另列，不列入全量的跳過數。
- Mac OBS 33.0.3，以隔離的 AI Room 測試場景做本機錄影。5.184 秒，H.264 1920 × 1080，AAC 48 kHz 雙聲道，310 幀完整解碼，303 幀亮度高於門檻，校準訊號 996.97 Hz。確認字幕、停止錄影、全部中止、取消工作與還原場景。未推流。12 份設定檔與執行前 SHA-256 一致。見[量測結果](obs.json)。送審產品碼與錄影輸入相同，另加本機錄影測試檔。其後只調整 Windows 測試替身。
- [DeepSeek 實測步驟、輸入及限制](deepseek/README.md) 使用官方 Windows CLI 和測試專用轉接器。真正讀取和續談已通過。沒有將這個結果視為正式版可直接尋找或執行批次檔的證明。

## 反向驗證

本輪共 63 組。Windows Swift 45 組針對 32 個測試，原版、關閉變異開關與還原重建三輪均為 32/32。Windows C# 8 組逐組執行。Mac 和 Linux 各 5 組。每組都在改動生效時由指定測試失敗，還原後指定測試均通過。

1. [Windows 逐項變更與斷言](review-reverse.tsv) 記錄每組測試名稱、刻意改動、失敗原因、還原前後雜湊及測試日誌摘要值。在獨立副本先跑正式測試，Swift 在隔離副本編入可單獨選擇的變更，全部關閉時先確認結果不變，再逐項只打開一個變更並要求指定測試失敗。最後逐檔還原並重建重跑。C# 逐項直接替換、編譯、測試和還原。沒有將開關寫入產品或送審分支。
2. 重跑任一案例可在拋棄式副本將 original 欄唯一符合的片段替換成 mutation 欄，反斜線 n 表示換行。Swift 執行 `swift test -j 4 --filter '測試類別/方法名$'`。C# 執行 `dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj -maxcpucount:4 --filter 'FullyQualifiedName~類別.方法'`。先跑原版，再測變更，最後復原原檔重跑。無測試命中、編譯失敗或非目標失敗均不計數。
3. [Mac 和 Linux 各五組](non-windows/README.md) 由驗證子代理獨立執行。三端的反向驗證使用與送審相同的產品碼及對應測試。子代理與 Windows 反向驗證的 95 檔快照和最後全量的 96 檔相差一項舊測試。其後僅更換 Windows 舊測試的路徑輸出，沒有改動反向驗證的目標。

## 測試中識別的差異

- 真機組合案例先重現備用目錄仍以一般路徑長度拒絕執行，修正後同時測了深檔與殘留，保留預檢對其他 CLI 的保護。
- 專案由狀態備份恢復後，原先直接從回收區還原的測試沒有經過待驗收頁面。這次另外驗開頁和預覽、操作攔截及還原後比對新舊內容。
- Windows 首輪全量有 1 項舊測試失敗。Git Bash 的 `pwd -P` 對同一暫存路徑分別回傳 `/c/…/Temp` 與 `/tmp`，後面的副本名稱完全一致。替身改用原生 `os.getcwd()`，保留相同成員、不同成員及事後目錄清理的斷言。單獨重跑 5/5 通過，最終全量的同一項也通過。Mac 編譯仍顯示既有 Sendable 警告，包括 ProjectFlowBench 及 ProjectWriteRecoveryTests，與初次驗收相同。
- OBS 對照快照時曾因指向前一批目錄而在開始前停止。修正後一次試錄完成但測試副本少了關閉工具，下一次啟動提示未正常結束。已核對設定並復原、補齊關閉工具與測試音，從正常模式完整重錄，以上只計最後一次。
- 未做 WinUI 真人點擊、實體拔除磁碟、實際 OneDrive 內容操作、其他真模型與雙 VTS。外部目錄離線以合成目錄改名重接重現。WinUI 只有 Client 狀態測試、建置及靜態核對。CI、Claude 的初審與後續獨立複審另計。

［作者驗證 Codex 2026-12-29 15:47 +08:00，待獨立複審］
