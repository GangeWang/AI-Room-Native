# Windows 接手按鈕與額度重置驗收

[PR #473 複查](https://github.com/GangeWang/AI-Room-Native/pull/473#issuecomment-8139332393) · [四個檔案的變動及 SOLID 自審](round3-edits.tsv) · [八個新增案例](round3-cases.tsv) · [九組反向驗證](round3-negative.tsv)

**R3-01**　Claude 等額度時，畫面顯示可交給 Codex。第三個帳號稍後自動恢復額度。舊程式比對整份候選名單，把原本可用的 Codex 一併拒絕。現在宿主保留最後一次顯示的專案，在送出時以同一個時間、同一份目前額度重算兩個專案的接手條件。接手人必須在原卡上出現，送出時也仍須可用。

作者 Codex 於 2026-12-28 在 Windows 11 x64 10.0.26300、NTFS、Swift 6.4.4、.NET SDK 10.0.405、Git 2.56.1.windows.2、Python 3.12.10 實測。以 `0ea5102` 為起點，程式與測試提交為 `4a1f659003c9e87969b281dfc2c37c187e6c24bb`，驗收檔案樹為 `6676c954dc0a3b944b4c265bd23b2cd8bb2c506d`。編譯和測試共用四個實體核心，每核選一個邏輯處理器。使用合成資料、臨時工作區、替身和本機程序。

## 從失敗到通過

先在原版加上 Claude 的三個測試，其他內容維持原樣。三個成員分屬不同程式。Claude 等待，Codex 可以接手，第三人的額度使用率為 100%。

| 情況 | 修正前 | 修正後 |
|---|---|---|
| 對照組，第三人 600 秒後重置，立即按下 | 接手成功，測試替身在結束時遺失停止訊號，等 30 秒逾時 | 接手成功且正常結束 |
| 第三人 3 秒後重置，等 4 秒再按 | 同一張票連按三次都收到 `handoffChanged` | 第一次送出即成功 |
| 同上，啟動宿主的定時檢查並等 34 秒 | `handoffChanged` | 第一次送出即成功 |
| 另一筆等待已解除，額度尚未恢復，重畫後按鈕不變，之後才重置 | 第一次修正仍沿用更早的專案狀態，接手失敗 | 同一票保留最後重畫的快照，接手成功 |

- 前三案直接使用審查者的 `ReviewStaleOfferTests.swift`，SHA-256 為 `0f0462e416fa6acbd9d9e1f8d1e86c685a564a2cfea064bd7f7a091765c22302`。三案與 22 項接手及取消測試合跑 25/25。保留審查者的測試作為本機證據。提交中的回歸案例使用可指定的顯示時間，涵蓋實際重置與超過 15 分鐘的樣本，無須等待實際重置。
- 當原本的接手人已滿額，拒絕代碼現在是 `handoffUnavailable`。沒有新增額度查詢或等待。另一個成員後來恢復也不能用原票指定他。更換等待、輪次、任務、暫停或狀態，舊票仍被拒絕。普通失敗任務仍能在沒有額度卡時重新分配。
- 測試替身先前在預約與開始等待之間可能漏接停止，兩筆請求同時存在也可能取消錯人。現在依請求 ID 在鎖內轉交狀態，鎖外恢復回覆。舊替身分別重現誤入編輯與取消錯人的失敗。沒有修改實際 CLI 執行器。
- 逐項撤掉保護，九組實驗共十個預期的 XCTest 失敗。每次還原後核對原始檔雜湊與索引。全部還原後宿主七組 91/91 通過。另用同一執行檔、每次新建暫存目錄，將 22 項接手與取消測試連跑十輪，220/220 通過。上述四批共 77 次採樣、439 筆程序遮罩均為 `0x55`。

## Windows 全量結果

| 套件 | 通過 | 失敗 | 略過 | 合計 |
|---|---:|---:|---:|---:|
| Swift 主套件 | 2,043 | 9 | 9 | 2,061 |
| AIROOMFiles | 37 | 6 | 0 | 43 |
| AIROOMCrypto | 4 | 0 | 0 | 4 |
| .NET 用戶端 | 103 | 0 | 0 | 103 |
| Python 檢查器 | 18 | 0 | 0 | 18 |
| **總計** | **2,205** | **15** | **9** | **2,229** |

- 按套件和完整測試名稱核對[首輪清單](cases.tsv)的 `0944e89` 欄與[第二輪增量](round2-cases.tsv)的 `9f803d9` 欄。這 2,221 項逐項結果與本輪相同，另增 [8 項](round3-cases.tsv)全部通過。上輪 `9f803d9` 到 `0ea5102` 只有驗收文件差異。
- 15 項本機失敗都包含 Win32 1314，缺少建立符號連結的權限。9 項略過是 8 項真實 CLI 及 1 項線上版本查詢，未啟用外部服務。未改測試清單或 Windows 權限。主套件的合成雲端、跨磁碟寫入防護、#472 與 #476 本輪皆通過。一次通過無法證明這兩個間歇性問題已修復。
- WinUI x64 桌面版建置零警告、零錯誤。.NET 測試包含 3 項實際宿主、5 項實際 Body 與 3 項接手按鈕檢查。主套件與子套件建置各限 `-j 2`。全量共 40 次採樣、251 筆程序紀錄，全部為四核遮罩。

## Windows 介面

以 `ProjectSampleTests/testQuotaWait` 從新版宿主產生 `projects-quota.json`，再用 AIROOMPictures 實際載入 WinUI 控制項。等待卡除了隨機票號外與參考樣本相同。傳給用戶端的接手內容只有票號與候選名單，沒有傳出專案快照。

| 像素尺寸 | 淺色與深色控制項 | 與第二輪同尺寸圖片的差異 |
|---|---|---|
| 600 × 460 | 兩種皆可捲到接手按鈕 | 淺色完全相同，深色工作階段列有一個像素差一階 |
| 1,240 × 830 | 兩種皆可操作 | 淺色左側專案焦點框。深色新增專案焦點框及訊息邊緣 10 個像素 |
| 1,920 × 1,080 | 兩種皆可操作 | 兩張完全相同 |

六個組合都提供「接著做」、「交給 Codex 接手」和「重新查詢額度」三個動作，且只有一個可用的接手按鈕。視窗檢查驗控制項、可到達性和畫面內容，沒有用實體滑鼠點擊或切換 F11。送出與拒絕行為另由宿主測試覆蓋。

## 在 Windows 重跑

先在獨立工作樹依 [Windows 測試說明](../../../windows/Scripts/windows-tests.md)設定 `$work`、本機相依套件與另一個磁碟機上的暫存位置。請從儲存庫根目錄執行。這台機器的 CPU 0、2、4、6 分屬四個實體核心。其他電腦先確認自己的四核遮罩。所有同時進行的編譯與測試工作共用這組核心。

```powershell
# 以下遮罩只適用於上述已驗證配置。在專用 PowerShell 7 執行。
$proc = [Diagnostics.Process]::GetCurrentProcess()
$proc.ProcessorAffinity = [IntPtr]0x55
$proc.Refresh()
if ($proc.ProcessorAffinity.ToInt64() -ne 85) { throw '請檢查 CPU 遮罩' }
$inherited = pwsh -NoProfile -NonInteractive -Command '[Diagnostics.Process]::GetCurrentProcess().ProcessorAffinity.ToInt64()'
if ($LASTEXITCODE -or $inherited -ne '85') { throw '子程序沒有繼承指定的 CPU' }
$env:DOTNET_PROCESSOR_COUNT = '4'
$env:SWIFTPM_MAX_CONCURRENT_OPERATIONS = '4'
$env:MSBUILDDISABLENODEREUSE = '1'
$env:UseSharedCompilation = 'false'
$env:AIROOM_LIVE_CLI = '0'
$env:AIROOM_LIVE_VTS = '0'
$env:AIROOM_SAMPLES = $null
swift build --scratch-path "$work\b" --build-tests --disable-automatic-resolution -j 3
if ($LASTEXITCODE) { throw '建置失敗' }
swift test --scratch-path "$work\b" --skip-build --disable-automatic-resolution --filter 'DeskRunnerCancellationTests|ProjectTaskHandoffTests|ProjectWritingPageTests|ProjectsPageTests|ProjectWritePanelTests|DeskPageTests|QuotasPageTests'
if ($LASTEXITCODE) { throw '宿主回歸失敗' }
```

預期重點測試共 91 項通過。要重做反向驗證，先在專用副本保存原檔。每次僅套用[對照表](round3-negative.tsv)的一種改動，以該列測試名稱替換篩選條件。將測試類別與方法間的點換成斜線，重新建置後再測。確認 XCTest 在該列記載的斷言失敗，還原並核對檔案，再重建及重跑。編譯失敗、找不到測試或未執行均不算驗出問題。

Windows 全量另依上述測試說明執行。本機將主套件按 `swift test list` 的名稱切成互斥的批次，避免超過 Windows 命令長度。雲端標記測試使用允許測試標記的 NTFS 磁碟，其餘使用支援短檔名的另一顆 NTFS 磁碟。將 [#476](https://github.com/GangeWang/AI-Room-Native/issues/476) 涉及的 `testAWorkerClaimsCommitsAndTheCommanderHearsTheResult` 放在獨立程序，同樣計入總數，避免程序越界時連帶中斷其他案例。每批及合併後都對照測試清單，沒有放寬例外或逾時。

## 其他驗證與限制

- **獨立複查**　Claude 先前對 `0ea5102` 確認 R2-01 至 R2-05，並提出 R3-01。上表是作者對本輪修正的 Windows 本機結果。
- **先前 CI**　`0ea5102` 的 [Windows](https://github.com/GangeWang/AI-Room-Native/actions/runs/52206965143) 和 [Linux Core](https://github.com/GangeWang/AI-Room-Native/actions/runs/52206965135) 通過，[macOS](https://github.com/GangeWang/AI-Room-Native/actions/runs/52206965172) 的架構檢查仍受 [#470](https://github.com/GangeWang/AI-Room-Native/issues/470) 影響。本輪託管 CI 請依本輪提交的 Checks 判讀。
- **範圍**　本機只跑 Windows。未測 macOS、Linux、正式帳號、實際模型額度或使用者專案。共用 Core、用戶端契約、套件版本、工作流程和存檔格式均無變更。
