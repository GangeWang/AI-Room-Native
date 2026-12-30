# PR #513 三審修正與作者驗收

［驗證 Codex 2026-12-30 13:59 +08:00］

[Claude 三審](https://github.com/GangeWang/AI-Room-Native/pull/513#issuecomment-8209839441) 的版本為 `4956a438`。本輪版本 `f24fa8d6` 修正本機備份還原和不含附件的密碼匯入，另補撤回中斷的測試。三個後續問題獨立追蹤。

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Swift 6.4 | 2,379 | 17 | 0 |
| Nyarch Linux 7.3.9 x86_64，Swift 6.4.3 | 1,827 | 9 | 0 |
| Windows 11 26300 x64 NTFS，Swift 6.4.4，.NET 10.0.405 | 2,991 | 9 | 0 |
| 合計 | 7,197 | 35 | 0 |

[全量逐案結果](cases.tsv) · [套件及日誌指紋](suites.tsv) · [新增測試](added.tsv) · [跳過清單與原因](skips.tsv) · [建置及驗證](checkpoints.tsv) · [相對共同基準的檔案指紋](inputs.tsv)

按平台、套件、案例名稱核對前一輪 7,214 筆，沒有刪減。新增 6 個測試，每個平台都執行，合計多 18 筆。原有 35 筆跳過項目相同。舊版 .NET 只跑離線 302 項，另外排除 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests` 三類真實連線案例，這三類未計入 35 筆跳過。聚焦、重跑、反向驗證、OBS 及跨版本比對不重複計入。

Windows 表格採第二次完整執行，舊版 .NET 離線套件另跑一次。沒有把兩輪各自通過的個案拼在一起。[兩輪結果](windows-results.tsv) · [各套件摘要](windows-batches.tsv) · [首輪失敗重查](windows-rechecked.tsv)

Windows 首輪主套件 2,447 項，2,430 通過、9 跳過、8 失敗。六個新增案例在首輪就通過。檔案與加密套件、Windows 檢查器及桌面用戶端也都通過。使用原版本、同一套件探索清單、相同 14 批篩選條件與相同的四核限制完整重跑。SwiftPM 列出模組的先後不同。核對完整名稱及實際執行紀錄，2,447 項在對應的各批都各自只出現一次。沒有延長測試時限或修改測試例外。

| 首輪現象 | 案例數 | 查證 |
|---|---:|---|
| 帳號與模型清單探測 | 2 | 模型清單逾時，另一案在讀取子程序編號時找不到檔案 |
| 代理程式回覆 | 3 | 沒等到預期的停止通知、延遲完成通知或第一輪請求的檔案標記 |
| 指揮室 | 2 | 一案 `wait` 回「還沒結束」，工作狀態仍是 `running`。另一案等不到提交開始。#476 的同名測試本次未崩潰 |
| 模擬 OBS | 1 | 重試停止的狀態仍是 `awaitingStop`，保留確認提示。這個案例使用模擬錄影器，實際 OBS 的錄影和停止另測 |

初次執行時多次量到整機負載 100%，第二輪開始前兩次抽樣是 38% 和 24%。八項在第二次完整執行都通過。這能說明結果會波動，無法單憑這個對照判定根因。既有時限問題可對照 #433、#476 和 #498。沒有更改這些測試或連接真實模型。

## P3 重現與修正

[修正前逐案結果](before.tsv) 使用 `4956a438` 的正式程式，先只加兩個測試檔的變更。與本輪通過版比較，唯一的正式程式差異是 [LocalState.swift](../../../../core/Sources/AIROOMCore/LocalState.swift)。資料均為合成，測試使用隔離資料夾及 `BackupTestProtector`。密碼檔實際經過匯出及開啟。

在新增附件的交易裡建立暫存狀態、放入新檔、以硬連結安裝，停在發布存檔前。Mac 將該檔案上鎖，Windows NTFS 設唯讀，Linux 將測試附件目錄設為 0500，以一般帳號執行。先證明嚴格復原確實拋出 `AttachmentRollbackError`，再驗下列情境。

| 新增情境 | 三審版 | 修正版 |
|---|---|---|
| 存檔可讀，本機備份還原 | 被殘檔擋下 | 成功，重開讀回備份內容 |
| 存檔損壞，本機備份還原 | 確認後仍被擋下 | 確認前不改存檔，確認後可讀回，保險副本保持原樣 |
| 存檔可讀，密碼檔沒有附件 | 被殘檔擋下 | 成功，重開讀回匯入內容 |
| 存檔損壞，密碼檔沒有附件 | 確認後仍被擋下 | 保險副本逐位元組相同，確認後可救回 |
| 一般材料存檔傳入空陣列、含附件匯入、匯出 | 三者都拒絕 | 仍拒絕，存檔和附件清單未變 |
| 取消重匯，清理到一半再次中斷 | 已受保護 | 保留此保護並補上反向驗證 |

三平台各自重現四項失敗和兩項通過。解除限制前核對原連結身分、位元組與交易資料夾仍在。解除限制後重新開啟，確認殘檔及交易資料夾清掉，沒有讀到未發布的存檔。

### 為什麼不用所有空陣列判斷

`commit` 也會處理一般材料存檔。這次只讓本機還原及沒有附件的密碼匯入呼叫私有的 `restoreStateOnly`。沿用原本交易鎖，在鎖內用開啟帳號的清理規則檢查後才存檔。仍會阻擋正在替換原件的失敗，以及另一份複本的未完成修復。備份、未驗證副本確認、清除本機設定與暫停排程仍按原先的順序處理。

程式碼審查涵蓋單一職責和相依方向。還原入口選擇適用的交易規則，收據、檔案身分與平台操作仍在交易和檔案模組。沒有新增公開介面、儲存欄位、收據格式、外部依賴或 UI 相依。沒有更動一般材料寫入、匯出的清理方式或放寬測試例外。

## 撤回後再次中斷

[TransferredRepairTests](../../../../core/Tests/AIROOMCoreTests/TransferredRepairTests.swift) 使用正式交易建立已搬遷的複本及未發布的重匯，在 `removeStage` 測試接點刪除暫存 `state.aesgcm` 後丟出權限錯誤，模擬遞迴清理中斷。驗證 `reimport.json` 已先移除。重開前後讀取受影響的附件以及匯出都應被擋，舊交易和原狀態仍在。完整重匯後可以讀回正確內容。這是受控中斷，沒有實體斷電。

## 重跑與反向驗證

從倉庫根目錄執行。Windows 要在同一個已限制四個實體核心的工作環境內執行，僅指定平行度不足以限制子程序。

```sh
swift test -j 4 --filter 'StateOnlyRecoveryTests|TransferredRepairTests/testInterruptedAbortCannotTurnAnUnpublishedRetryIntoApproval'
swift test -j 4 --filter 'StateOnlyRecoveryTests|TransferredRepairTests|MaterialTransactionTests|InterruptedRepairTests|WindowsReadOnlyRepairTests|PortableAttachmentRepairTests|PortableBackupListTests|BackupPreviewTests|StateRestorerTests|PortableExportTests'
```

修正前對照可在獨立副本只把 `core/Sources/AIROOMCore/LocalState.swift` 換回 `4956a438`，其餘檔案維持送審版。每輪都要重編。Linux 須使用不能略過目錄寫入限制的一般測試帳號。

[變異、失敗斷言與原始碼指紋](review-reverse.tsv) · [原版、無變異與還原結果](reverse-controls.tsv)

| 變異 | 刻意改動 | 指定測試抓到的錯誤 |
|---|---|---|
| R01 | 本機備份還原前再執行嚴格清理 | 鎖定新檔使還原再次拋錯 |
| R02 | 空附件匯入回到一般材料寫入 | 無法匯入密碼檔 |
| R03 | 忽略複本的待修復項目 | 應拒絕的覆蓋還原被允許 |
| R04 | 一般材料存檔只要空陣列就放行 | 不該成功的存檔覆寫現況 |
| R05 | 匯出也忽略未清理的新檔 | 匯出沒有照預期拒絕 |
| R06 | 撤回時保留重匯授權 | 授權檔還在，未發布的附件可以讀取，匯出也被放行 |
| R07 | 開啟時忽略原件替換中的回復失敗 | 混合狀態被放行 |
| R08、R09 | 分別跳過本機還原和密碼匯入前的保險副本 | 存檔損壞時沒有先要求確認 |
| R10 | 確認後回報成功卻不寫入存檔 | 重新開啟仍讀到損壞的內容 |
| R11 | 有附件的密碼檔也只還原存檔 | 應被拒絕的匯入改變存檔 |

Mac 每次在獨立副本直接替換一段、重編、驗證只執行指定一案且失敗，再復原原始碼並重編、重跑同案。Linux 和 Windows 在隔離副本插入測試用的條件分支，先測原版與條件全關，再一次只觸發一項。最後還原原始檔，重編並重跑全部 8 個不同的指定案例。每平台 11 組均命中，合計 33 組。編譯失敗、沒有執行、跳過或其他案例失敗都不算。正式程式不含變異開關。

要重做單項，從表內找 `file`、`original`、`mutation`、`test`。將換行和定位字元的文字表示分別換回實際換行和定位字元，在隔離副本把原段落換成變異段落。Linux 或 Windows 將環境變數 `AIROOM_513_R4` 設為該列 ID。用 `swift test -j 4 --filter '類別/方法$'`，確認指定測試失敗。移除環境變數並還原檔案，再次重編及確認通過。

## APFS 中斷實驗

另從獨立副本執行[原有的重播腳本](../review3/remount/README.md)。本輪使用 `2f70a701` 對照重掛行為，這不是上表的 P3 基準。每一次都只處理探針自己建立的磁碟映像、目錄和測試程序。

- [9 組對照](remount.tsv)涵蓋同卷複本、跨卷複本、改號重掛，各有發布前退出、發布後退出與完整發布。舊對照版重現已知的 5 項失敗，修正版 9 組全過。
- [3 組延伸驗證](remount-extra.tsv)在完整重匯後分別讓程序立即退出、清理權限不足、退出後再次改號重掛。最後一案的卷 UUID 保持相同，裝置號從 16777245 變為 16777249。三案重開時都能讀到新狀態、正確的替換附件與無關附件，原密文仍在，匯出和再次匯入都成功。所有測試映像已卸載。

## 全量、實機及範圍

- 本輪沿用[全量指令和套件範圍](../README.md#指令與邊界)。Mac 實跑 SwiftPM 獨立消費端的 Debug 與 Release、Core 與原生 App 的 Release、架構、重播和無畫面驗收。Linux 另跑無畫面 Host、相依圖、ELF 與 Release。Mac 編譯仍有既有檔案的 Sendable 和已淘汰 API 警告，本次三個改動的 Swift 檔未見新增警告。
- [Mac 交叉檢查](combined-mac.tsv)把 main `a9f88e74` 相對分支基準 `2ab1f898` 修改的四個 Host 測試檔放入獨立副本，執行 `swift test -j 5 --filter 'AIROOMHostTests|StateOnlyRecoveryTests|TransferredRepairTests|InterruptedRepairTests'`，280 個 Host 加 26 個 Core 測試通過。未合併分支。
- Windows [聚焦 84 項](windows-focus.tsv)全過。主套件按探索清單分成 [14 組](windows-groups.tsv)，保留每組 SwiftPM 篩選條件、結果與雜湊，並核對 `windows/Scripts/check_windows_tests.py` 的逐項結果。工作與建置在 E 槽，依案例分別用 C、E 槽暫存。另跑兩個獨立套件、Windows 檢查器、Debug 和 Release 桌面建置、新版用戶端與舊版離線測試。
- [Windows 四核](affinity.tsv)使用同一組實體核心的 8 個邏輯 CPU（0–7），工作物件限制遮罩 255，SwiftPM 與 MSBuild 平行度上限 4。在 10 個工作抽查 7,461 筆子程序遮罩，全部符合。舊版預期失敗與反向測試分列，不納入全量分母。
- [長路徑開關](long-path-flags.tsv)在沒有其他相關程序時以 0、1 各跑 103 個合成案例。結束後立即恢復原值 0，由另一程序獨立讀回，未重開機。
- [Mac OBS 33.0.3 實機錄影量測](obsSignal513R4-measurement.json)使用隔離測試場景，以 AI Room 的 OBS 控制流程開始與停止本機錄影，驗證場景切換、字幕、全部中止和取消。沒有推流。錄影 5.250 秒，H.264 1920 × 1080、AAC 48 kHz 雙聲道，解碼 313 幀。997 Hz 校準音實測 997.06 Hz。關閉測試啟動的 OBS，還原原設定，12 份檔案雜湊均與測前相同。

此處都是作者驗證。GitHub Actions 與 Claude 複核另計。未真人點選 WinUI、未測真模型服務、真實斷電、跨電腦遷移、ReFS 或 OneDrive。#516（複本救援）、#517（開啟提示）、#518（並行讀取）另有正式追蹤單，本輪不改變這三種行為。#501 仍由兩端共同確認後手動結案。
