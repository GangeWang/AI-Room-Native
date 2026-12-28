# Windows 換核第二輪驗收

[PR #473 的退回意見](https://github.com/GangeWang/AI-Room-Native/pull/473#issuecomment-8120894991) · [逐檔自審](round2-edits.tsv) · [測試增量](round2-cases.tsv) · [補充驗收清單](round2-checks.tsv)

2026-12-28，Codex 於 Windows x64 實測。審查範圍從 `a798957` 接入 `bf932cd`（#468），本機 `d51a5a9` 與 GitHub 試合併 `b66bee8` 的檔案樹同為 `54146078ce320dacd88e915376af659e272c3e89`。產品實測版本為 `833828a`，其後 `21befaa` 修正重跑說明，`9f803d97a6cc4c4f55d57016110a1a4fffcbf12b` 只調整 Windows 的測試對端並新增斷線案例。以下以最後一版全套為準。

## Windows 回歸

| 套件 | 通過 | 失敗 | 略過 | 合計 |
|---|---:|---:|---:|---:|
| Swift 主套件 | 2,035 | 9 | 9 | 2,053 |
| AIROOMFiles | 37 | 6 | 0 | 43 |
| AIROOMCrypto | 4 | 0 | 0 | 4 |
| .NET 用戶端 | 103 | 0 | 0 | 103 |
| Python 檢查器 | 18 | 0 | 0 | 18 |
| **合計** | **2,197** | **15** | **9** | **2,221** |

- [上次 2,191 項](cases.tsv)在本輪逐項比對，`0944e89` 欄的名稱和結果全部相同。另有 [30 個新增項目](round2-cases.tsv)，含合入 #468 後已有的 7 項和本輪新增的 23 項，均通過。`b7f81ad` 是上次實測的 PR 試合併，之後到 `b66bee8` 只改 Windows CI 執行機。15 項失敗均為缺少符號連結權限的 Win32 1314。未啟用 8 項真實 CLI 和 1 項 GitHub 版本查詢。原例外清單和驗收基線未動。
- [上次 Windows CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/52103315202)的 3 個真實宿主測試、2 個帳戶權限測試、1 個跨碟測試，這台全部通過。當時的其他同版本機測試也能通過，還須看修正後的託管 CI。未在本機實測內建 Administrator 或實際 UTC 設定。Linux 與 macOS 的結果看各自 Checks，#470 仍另行處理。
- Windows 10.0.26300、NTFS、PowerShell 7.7.0、Swift 6.4.4、.NET SDK 10.0.405、Windows App SDK 2.6.5、VS 2022 Build Tools 17.14.47、Git 2.56.1.windows.2、Python 3.12.10。WinUI Debug x64 建置零警告、零錯誤。SwiftPM 對 debug 捷徑另有 I/O 512 警告，產品和測試程式都有建立。此分支的 CI 工具版本仍為 Swift 6.4.3 與 .NET SDK 10.0.403。#474 的升級在另一條分支。

## 各項修正和實測

| 編號 | 修正與覆驗 |
|---|---|
| R2-01 | 設定時區前先核對 Windows 偏移。不能安全交給 Foundation、無法映射、停用夏令或規則不符時，改採目前偏移並在下一個分鐘邊界重查。修前 144 區中 4 區崩潰、5 區無對應。修後各區獨立啟動均成功，4,958 個時間點符合原生偏移。固定偏移無法事先預報未來的夏令切換。 |
| R2-02 | 宿主讀取 Core 的候選，按專案、頁面、等待、輪次、任務與票號檢查，送出後按任務識別碼確認實際接手人。Claude 四案修前 1/4，修後 4/4。可用成員成功換人且模擬派工一次。同帳號、停用或同時等待均無按鈕、拒絕、零派工。另驗 117 個 Swift 與 30 個 .NET 案例，涵蓋存檔阻擋、舊呼叫、多頁與代寫。 |
| R2-03 | 管線和登入檔測試比對實際使用者 SID，要求唯一且完整的授權。模擬登入執行上限 15 秒。真實宿主提早退出時記錄結束碼。沒有擴大登入權限或變動架構檢查。 |
| R2-04 | CI 暫存保留在系統磁碟，建置改用 RUNNER_TEMP 下的目錄。實測同碟會略過，分碟可通過。工作流程防護在同碟時明確停止。 |
| R2-05 | Windows 首頁與封裝說明改用可攜位置，區分隔離驗收與舊版回讀。110 項文件檢查通過，包含實際建立及解開合成 ZIP。外部工具用替身核對參數。另驗 13 項本機跨碟重跑步驟。 |

WinUI 驗收工具用隱藏視窗讀取 98 個樣本，在 1240×830 各驗深淺色，共 196 項。另選額度卡和四個代寫樣本，各跑 600×460、1240×830、1920×1080 及深淺色，共 30 項。兩批有重疊，未計入 2,221 項。未接觸正式資料、真實派工、直播、前景 F11、乾淨新機或 ARM64。本輪不處理 #469、#470、#471，沒有驗證這三張單已修好。

### 全量之外的斷線複驗

將 Windows 相依更新放到獨立的驗收副本時，`testVTubeStudioTranscriptUsesTheSyntheticMemberAndDropsCleanly` 收到 `disconnected`。用三份既有測試程式在本機迴路交錯重跑，每組 40 次。單獨跑 `833828a` 時 2 次失敗，試合版 1 次，相依分支 0 次。這個現象在套件升級前也能重現，尚無證據指向相依版本。

舊測試伺服器送出快捷鍵後立即關閉連線。額外要求對端回覆 Close 的兩個草稿，分別有 20/150 與 8/150 筆遇到 WinSock 10054。原測試要驗的是最後一筆回覆及斷線狀態。現在讓測試伺服器等到客戶端讀完最後一筆才送出關閉訊號。另以第二個案例在回覆前斷線，必須回報 `disconnected` 且清掉連線狀態。沿用真實 WinHTTP、隨機本機測試埠、`test-only`、合成角色和「開心」快捷鍵。兩案在 150 次獨立程序中各通過 150 次。刻意讓正常案例也提前斷線，原案收到 `disconnected` 而失敗，新增的斷線案例通過。還原檔案並核對雜湊後，`WindowsStudioTests` 和 `WindowsWebSocketTests` 共 25/25 通過。產品通訊不變。

## 刻意移除防護後的結果

使用隔離的副本、測試用程序或記憶體中的範例。下表簡寫測試類別，相應的完整案例名稱見 [原案](cases.tsv)與[增量](round2-cases.tsv)。

| 刻意改動 | 實際失敗及原因 | 還原後 |
|---|---|---|
| 注入 UTC 讀值，拿掉 Etc/UTC 防護 | `OldDataIsLookedForBeforeAnythingIsOpened` 在 hello 前收到 hostGone，宿主結束碼 0xC000001D | 同樣 UTC 輸入 3/3，移除注入後原機時區 3/3 |
| 快取額度阻擋固定為 false | `testFreshQuotaIsReadWithoutQueryingOrCreatingWaitsFromThePage` 將滿額候選送入執行，發生多餘的模擬查詢 | 先拒絕，無查詢 |
| 只檢查兩個人不同 | `testADisabledMemberCannotTakeOver` 把停用成員送入 Core，只回一般失敗 | 回 handoffUnavailable |
| 只比內容、不驗票號 | `testOnePageClosingKeepsTheOtherPagesUnchangedTicketValid` 被已關閉頁面的舊票先接走任務 | 舊頁拒絕，原頁仍能交接 |
| 換卡後仍讓無票號舊呼叫通過 | `testTheNextWaitRoundOrTaskCannotReuseTheTicket` 發生意外派工，後續等待逾時 | 等待、輪次或任務改動均拒絕 |
| 接手人已有工作就算成功 | `testARefusalByTheCoordinatorCannotBeReportedAsSuccess` 誤把舊工作視為新交接 | 實際未轉交時回 notCarriedOut |
| 一律送出空票號 | `AChangedWaitOrProjectInvalidatesTheButtonEvenWithTheSameCandidate` 無法區分新舊操作 | 舊按鈕失效 |
| 拿掉代寫和任務的互斥判斷 | `NoFallbackToTheRosterOrToAWriter` 出現多餘的接手選項 | 代寫不顯示任務接手，前述七組重跑 Swift 117/117、.NET 30/30 |
| 額度樣本多一位接手人 | `ViewportChecks` 偵測到多餘按鈕 | 還原原樣本，兩種尺寸共 20/20 |
| 額度樣本禁止操作 | `ViewportChecks` 偵測到已停用的唯一接手按鈕 | 原樣本可用，同上 |
| 放行所有管線 SID | `testAGroupIsNeverThePipeOwnersSID` 未拒絕管理員群組 | 拒絕群組 |
| SID 直接回傳原字串 | `testOnlyOneProtectedFullAccessGrantToTheSameSIDCounts` 將 SY 和 S-1-5-18 視為不同 | 等價 SID 通過 |
| 模擬登入等待改為 0.0001 秒 | `testWindowsLoginFileRunsOnlyTheChosenProgram` 回報登入指令逾時 | 恢復 15 秒，連同兩個 SID 反例重跑 18/18 |
| 宿主替身在握手前以 42 結束 | `OldDataIsLookedForBeforeAnythingIsOpened` 失敗，記錄 0x0000002A | 換回真實宿主與附屬工具 8/8 |
| CI 的兩個根目錄指向同一磁碟機 | 工作流程的同碟檢查在測試前停止 | 分碟成功，路徑測試 4/4 |
| 說明範例拿掉同碟檢查 | 同槽也呼叫三次 Python 參數替身 | 同槽零次、異槽三次，含錯誤退出和中文路徑 13/13 |
| 摘要全零且拿掉雜湊比對 | `negative-bad-hash` 錯包到達驗收替身 | 在解壓前停止 |
| 摘要檔記錄另一個 ZIP，略過檔名比對 | `negative-bad-name` 仍進入驗收替身 | 在解壓前停止 |
| 讓 VERSION 與 ZIP 名稱不同，略過檔名版本檢查 | `negative-wrong-version` 等到解壓才擋下 | 在解壓前停止 |
| 保留兩組同名包，略過唯一性檢查 | `negative-duplicate` 錯誤選用其中一個 | 在解壓前停止 |
| 重新計算含舊版內容的 ZIP 摘要，略過內部版本核對 | `negative-wrong-inner-version` 接受內部版本不符的包 | 在呼叫宿主前停止 |
| 舊版建置替身回 1，移除結束碼檢查 | `negative-legacy-exit-check` 失敗後仍回讀 DLL | 正確停止，還原正確輸入後六組通過 |

另以未自行建立主控台的原生程式驗證 [中斷行為的審查意見](https://github.com/GangeWang/AI-Room-Native/pull/473#discussion_r5066008064)。原本的 `CREATE_NO_WINDOW` 六次都能收到中斷，3–6 毫秒內寫入記號並以 42 結束。讓程序脫離主控台後，未寫記號且以 15 結束。改成忽略中斷，2.013 秒後才終止。還原後再次成功。這台未重現自動審查所述的行為，保留原本產品碼。

## 重跑方式

從儲存庫根目錄依 [Windows 測試說明](../../../windows/Scripts/windows-tests.md)建立暫存與建置分屬兩個磁碟機的環境，執行檢查器與全套。使用相同的 `$work` 單獨複驗重點如下。

```powershell
swift test --scratch-path "$work\b" --skip-build --filter 'WindowsTimeZoneTests|ProjectTaskHandoffTests|WindowsProjectSaveTests|WindowsLinePipeTests|WindowsLoginScriptTests|testWindowsLoginFileRunsOnlyTheChosenProgram|testAWriteIsNotAcceptedOnTheOtherDrive|WindowsStudioTests|WindowsWebSocketTests'
if ($LASTEXITCODE) { throw 'Swift 重跑失敗。' }
$previousHost = $env:AIROOM_HOST_EXE
try {
    $env:AIROOM_HOST_EXE = Join-Path (swift build --scratch-path "$work\b" --show-bin-path) 'airoom-host.exe'
    if ($LASTEXITCODE -or !(Test-Path -LiteralPath $env:AIROOM_HOST_EXE -PathType Leaf)) { throw '找不到測試宿主。' }
    dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj -c Debug --no-restore --filter 'FullyQualifiedName~RealHostTests|FullyQualifiedName~RealBodyTests|FullyQualifiedName~QuotaWaitTests'
    if ($LASTEXITCODE) { throw '用戶端重跑失敗。' }
} finally {
    $env:AIROOM_HOST_EXE = $previousHost
}
```

上述重跑指令在這台機器改用已建置的快取路徑，Swift 76/76、.NET 11/11 均通過。這是前述全套中的定向重跑，未重複加總。

作者本機的暫存磁碟機能測短檔名，但模擬雲端標記得到 Win32 363。另一個 NTFS 磁碟機能建立標記。離線重跑時先由 `swift test list` 列出測試，將 `WindowsFileTreeTests` 七項指定到可建立標記的磁碟機，其餘主套件按類別分八組，暫存使用支援短檔名的磁碟機。以原始 `check_run` 檢查各批及合併後的輸出和結束碼。每項恰好執行一次，沒有因結果改動測試名單。分組為這台機器的驗證方式，GitHub CI 繼續用原本的驗收程式。
