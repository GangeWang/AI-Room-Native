# Windows 換核後的七項驗收

[逐案清單](cases.tsv)收錄 264 個 Windows 測試名稱，每個案例在本機與 Windows CI 都通過。前六項沿用 [#391 的 261 項](https://github.com/GangeWang/AI-Room-Native/issues/391#issuecomment-8158911931)，另加 #239 三項。兩端是同一批測試，不重複計數。[#386 的 16 個原生探測情境](probe.md)另計。

驗收基準是 [`ab6c940`](https://github.com/GangeWang/AI-Room-Native/commit/ab6c9405885c3207ba0c8dc082b365cb884c53b4)。和 [#505](https://github.com/GangeWang/AI-Room-Native/pull/505) 實測提交 `abf8df5` 的 Git 樹完全相同，均為 `a65d1f2f492d94fd63aa8276e908130a5ecc907e`。範圍限 WinUI 3 與共用 Swift Core。舊 .NET 版沒有回補。

## 請 Claude 複核的行為

| 工單 | Windows 案例 | 輸入與實際結果 | 適用邊界 |
|---|---:|---|---|
| [#386](https://github.com/GangeWang/AI-Room-Native/issues/386) | 162 | 原 70 敗、67 略過全過。另有 [14 個程序測試](../../../core/Tests/AIROOMExecutionTests/WindowsProcessTests.swift)和 [11 個管線測試](../../../core/Tests/AIROOMExecutionTests/WindowsLinePipeTests.swift)。雙通道各 1 MiB、退出碼 7、取消與程序樹回收都符合預期。 | 使用原生替身，未登入或呼叫真實模型。帳號探測另見下方。 |
| [#387](https://github.com/GangeWang/AI-Room-Native/issues/387) | 3 | [磁碟機路徑](../../../core/Tests/AIROOMCoreTests/WindowsFolderBoundaryTests.swift#L235)和[交接連結](../../../core/Tests/AIROOMCoreTests/CoreTests.swift#L556)通過。拒絕相對、網路、裝置、一般檔案與不存在位置，連結不帶對話或權杖。 | 另驗[主機回應](../../../cli/Tests/AIROOMHostTests/SettingsPageTests.swift#L123)。沒有實際啟動接收端桌面程式。 |
| [#388](https://github.com/GangeWang/AI-Room-Native/issues/388) | 58 | 原 6 敗與補充 52 例均過。[工作樹](../../../core/Tests/AIROOMCoreTests/WindowsPathBoundaryTests.swift#L89)對外接合點拒絕，內部別名共用認領。短名與跨磁碟比較有實測。 | NTFS。雲端標記採合成資料，不代表已驗真實同步服務或 ReFS。 |
| [#389](https://github.com/GangeWang/AI-Room-Native/issues/389) | 17 | [撤銷](../../../core/Tests/AIROOMCoreTests/DeskWorkspaceTests.swift#L232)還原內容並保留使用者後改的 DACL。[登入指令檔與目錄](../../../core/Tests/AIROOMCoreTests/WindowsLoginScriptTests.swift#L68)檢查目前帳號、衝突與每次請求前的權限。 | 驗 Windows 存取控制，未操作真實登入。 |
| [#208](https://github.com/GangeWang/AI-Room-Native/issues/208) | 18 | 兩位成員都離席後傳「你好」，[拒送並保留草稿](../../../cli/Tests/AIROOMHostTests/LoungePageTests.swift#L112)，成員零呼叫。[同一刻觸發](../../../cli/Tests/AIROOMHostTests/SchedulesPageTests.swift#L115)的「早會」仍啟用，「喝水」提醒完成。 | 18 項為兩組測試總數。其中上述兩案直接驗證原問題。未建立系統排程。 |
| [#466](https://github.com/GangeWang/AI-Room-Native/issues/466) | 3 | [分別占用工作副本、基準副本及原件](../../../cli/Tests/AIROOMHostTests/WindowsHeldAcceptanceTests.swift#L33)。前兩者完成後拒絕重複驗收，重開仍為已接受，保留後續修改。鎖住原件時拒寫，釋放後可重試。 | 使用隔離專案和真實 Windows 鎖，不回補舊版。 |
| [#239](https://github.com/GangeWang/AI-Room-Native/issues/239) | 3 | [Windows 讀入 Mac 樣本](../../../windows/Tests/AIROOMWindowsTests/WindowsStorageTests.swift#L200)，再驗[固定 Windows 匯出檔](../../../core/Tests/AIROOMCoreTests/WindowsPortableExchangeTests.swift#L18)的內容、預覽、匯入、備份和還原。 | [macOS 的兩案](https://github.com/GangeWang/AI-Room-Native/actions/runs/52449547012/job/162252078033)是另外一個平台的交叉驗收，未加進 Windows 計數。 |

### 原生 CLI 與跨平台匯出

- #386 以 [CLIPlatformTests](../../../core/Tests/AIROOMCoreTests/CLIPlatformTests.swift#L279) 另行核對不支援的啟動腳本在執行前被拒絕。這項在 Windows 全量中通過，未加入 162 的歷史範圍。[原生替身的 16 項實測](probe.md)亦獨立記錄。
- #239 以 Mac `5c54bc3` 的合成樣本為起點，Windows 增補訊息、草稿與 7 位元組附件，產生 [Windows 固定樣本](../../../core/Tests/AIROOMCoreTests/Fixtures/windows-239.airoomexport)。[PR #502](https://github.com/GangeWang/AI-Room-Native/pull/502) 的 macOS `1e91cc2` 讀回兩項均過（0.117、0.128 秒），原話題 UUID、時間、訊息、兩份附件、目的端設定及還原結果都相符。這兩個測試和樣本到 `ab6c940` 未變。使用測試金鑰，沒有交換使用者資料或操作兩台電腦的前景選檔視窗。即時匯出的最後一筆草稿另由 [#493](https://github.com/GangeWang/AI-Room-Native/issues/493) 追蹤。

### #386 的 Windows 自動回歸測試

依 [#507 初審](https://github.com/GangeWang/AI-Room-Native/pull/507#issuecomment-8180869361)，[AccountProbeTests](../../../core/Tests/AIROOMCoreTests/AccountProbeTests.swift) 中七個原本只在 macOS 和 Linux 執行的案例已接上 Windows CI。Windows 共 12 項，macOS 和 Linux 各 15 項。三個比較 Unix HOME 寫法的測試仍限原平台。這些新增的 Windows 執行結果與上方歷史清單分開計算。

在已設定 Swift 工具鏈、Git for Windows 與 CPU 親和性的 Windows x64 PowerShell 中，從倉庫根目錄執行下列指令。請確認 12 項都實際執行，沒有失敗或略過。

```powershell
swift test -j 8 --filter AccountProbeTests
```

| 驗證面向 | Windows、macOS、Linux 共用案例 |
|---|---|
| 短清單、276,000 位元組輸出、64 KiB 前後、超長進度輸出和無換行結尾 | `testShortAndLargeModelListsFinishBeforeTheDeadline`、`testModelListsAcrossPipeBoundary`、`testModelAfterLongProgressAndUnterminatedFinalLine` |
| 空輸出、非零退出、未登入 | `testEmptyStatusAndNonzeroExitRetainTheirMeanings` |
| 靜默、先關閉標準輸出、先輸出再延遲結束、另一個寫入端仍存活 | `testDeadlineAppliesToSilenceAndToExitAfterClosingOutput`、`testAnExitedParentDoesNotWaitForeverForAnotherWriter` |
| 逾時後確實回收忽略結束訊號的程序 | `testTimeoutReapsAChildThatIgnoresTermination` |

Windows 使用 [TestProgram](../../../core/Tests/AIROOMCoreTests/TestProgram.swift) 的原生啟動器和 Git 隨附的 shell，呼叫正式 `OfficialCLIProbe.check`。最後一案從 MSYS 取得 shell 的 Windows PID，必須在替身原定 10 秒結束前驗到程序已退出。只有收到 `timedOut` 不能證明已回收。

### 本輪反向驗證

Windows 11 26300 x64、NTFS、Swift 6.4.4、Git for Windows。限制在同一組 4 核 8 緒（0xFF），未用真實帳號。以 `swift test -j 8 --filter AccountProbeTests` 執行全部 12 項。另在隔離副本中只移除 [ChildProcess.runReadingOutput](../../../core/Sources/AIROOMProcesses/ChildProcess.swift#L113) 的 `defer { stopInBackground() }`，重新編譯後用 `--filter testTimeoutReapsAChildThatIgnoresTermination` 單獨驗證。

| 隔離副本狀態 | 預期 | 實測 |
|---|---|---|
| 正常回收 | 12 項通過 | 12/12，4.139 秒，無略過 |
| 暫時移除回收 | 狀態仍是逾時，程序未及時退出，必須失敗 | 唯一斷言失敗在等候程序結束。等 5 秒後取得 `WAIT_TIMEOUT`（258），預期 `WAIT_OBJECT_0`（0）。 |
| 還原並核對來源雜湊 | 12 項再次通過 | 12/12，3.549 秒，無略過 |

上述負向更動只存在隔離副本。測試先判定程序是否退出，之後才重試清除 Windows 仍在占用的臨時檔案。

## 證據和重跑方式

2026-12-29，Windows 11 x64 10.0.26300、NTFS、Swift 6.4.4、.NET SDK 10.0.405。原始本機全量 2,416 過、15 個建立符號連結權限不足（Win32 1314）、9 略過。[Windows CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/52473155908) 2,431 過、0 敗、9 略過。這 264 項均不在失敗或略過名單。本節的歷史計數固定在 #505，最新自動測試與反向驗證結果另見 [#507](https://github.com/GangeWang/AI-Room-Native/pull/507)。

- [Windows CI 測試包](https://github.com/GangeWang/AI-Room-Native/actions/runs/52473155908/artifacts/18126116139) SHA-256 為 `0c05ec00f5391482b8b4fd4dce082d4e4b6f8e8d2a447f606756e453c83cd7b8`。對照 `main-list.txt` 與 `main-test.txt`。`ciLog` 是原輸出行號，`localLog` 為本機分批日誌位置。
- `initial` 是 [Core286](../Core286/cases.tsv) 階段的 147 項，80 敗、67 略過。`supplement` 是 114 項補充。`exchange` 為 3 個匯出案例。原始結果或 macOS 欄的 `-` 表示不屬於該次比對。
- Windows 從倉庫根目錄執行。用已核對同一組 4 個實體核心和全部 8 條硬體執行緒的 PowerShell，子程序須繼承相同遮罩。使用兩個不同的 NTFS 磁碟區，暫存磁碟支援短名。以下命令會執行完整 Windows 檢查，再從結果取出 264 項。執行環境若缺少符號連結權限，應保留原始失敗紀錄。

```powershell
$env:AIROOM_LIVE_CLI = $env:AIROOM_LIVE_VTS = "0"
$run = [guid]::NewGuid().ToString('N').Substring(0, 8)
$env:TEMP = $env:TMP = (New-Item -Type Directory -Path "C:/qa-$run").FullName
$logs = "E:/qa-$run/logs"
python -B -X utf8 windows/Scripts/test_windows.py --base ab6c9405885c3207ba0c8dc082b365cb884c53b4 --scratch "E:/qa-$run/build" --logs $logs
$exitCode = $LASTEXITCODE
```

要複核既有 CI，直接把 `$logs` 指向解壓後的測試包即可。

```powershell
$cases = Import-Csv docs/verification/Windows391/cases.tsv -Delimiter ([char]9)
$actual = @{}
Import-Csv "$logs/windows-results.tsv" -Delimiter ([char]9) | ForEach-Object {
    $actual.Add($_.case, $_.result)
}
if (($cases.case | Sort-Object -Unique).Count -ne 264 -or $cases.Count -ne 264) { throw 'case list' }
$failed = @($cases | Where-Object { $actual[$_.case] -ne 'passed' })
if ($failed.Count) { $failed.case; throw 'missing or failed case' }
$cases | Group-Object issue | Select-Object Name,Count
```

上列子集比對不會取代完整檢查的 `$exitCode`。macOS 在可用的 Swift 開發環境執行 `swift test --filter WindowsPortableExchangeTests`，兩案都應通過。

## 保留事項

[換核總表 #391](https://github.com/GangeWang/AI-Room-Native/issues/391) 仍有 #207、#209、#210、#211。#382 的 ReFS 實機驗收、#465 的舊版撤銷問題和 #501 的兩線確認都不在這次結案範圍。
