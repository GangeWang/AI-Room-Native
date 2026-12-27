# Windows 換核審查紀錄

2026-12-27，Codex 在 Windows x64 實測。對應 [#391](https://github.com/GangeWang/AI-Room-Native/issues/391)。本次保留舊 Windows 專案，提供 Claude 第二輪獨立審查。沒有合併舊版移除分支。

## 給審查者

[首輪後的差異](https://github.com/GangeWang/AI-Room-Native/compare/e5bf235214f042359552df0300ebb4437329d425...5145a69e4371b0cfec998e1b26bb753441f0298f)共 17 筆第一父系提交，含同步主線。請先查復原決定、目錄身分、鎖定與落盤，再核對畫面。這是 Windows 作者的結果，Mac、Linux、GitHub CI 和第二輪獨立審查要另外判讀。

| 版本 | 原測試提交 | 公開對照 |
|---|---|---|
| Claude 首輪審查 | `84cac68` | [e5bf235](https://github.com/GangeWang/AI-Room-Native/commit/e5bf235214f042359552df0300ebb4437329d425) |
| 合併 #467 前 | `f6f0037` | [0374565](https://github.com/GangeWang/AI-Room-Native/commit/03745650946022a8c3face6697f3fbd17f4f4cc8) |
| 合併 #467 | `45f5cd5` | [f72e72e](https://github.com/GangeWang/AI-Room-Native/commit/f72e72e3dd8dc74b7534e664f1a02e0cac74dca7) |
| Windows 宿主與 WinUI 接線 | `0944e89` | [5145a69](https://github.com/GangeWang/AI-Room-Native/commit/5145a69e4371b0cfec998e1b26bb753441f0298f) |

[全部 174 筆對照](commits.tsv)列出原始提交、送審提交和檔案樹。38 筆提交說明移除本機裝置名稱，其後子提交的識別碼也會跟著變更。原提交說明中提及的雜湊與測試記錄屬於當時本機環境。每一筆提交的完整檔案樹都核對過。最後實測的樹是 `4bc87a823c2475f1f35e21bebb094296b8aa706f`。其後這筆僅附審查文件。Windows 本機驗收以 `5b774bb`（#467）為基準，開 PR 前的 main 已有 `bf932cd`（#468），需另驗合併後的組合。

## Windows 實測範圍

Windows 10.0.26300 x64、NTFS、Swift 6.4.3、.NET SDK 10.0.403、Windows App SDK 2.6.5、Python 3.12.10、PowerShell 7.7.0。測試使用獨立暫存目錄、合成存檔、CLI 替身、localhost 服務及真實檔案控制代碼。未讀寫正式資料。

[完整逐案結果](cases.tsv)以套件和測試名稱比對，包含權限失敗及跳過的原因。前後共有項目結果一致。原始失敗照實列出。

| 版本 | 通過 | 失敗 | 跳過 | 合計 |
|---|---:|---:|---:|---:|
| 首輪 | 2,071 | 15 | 9 | 2,095 |
| #467 前 | 2,127 | 15 | 9 | 2,151 |
| #467 合併 | 2,156 | 15 | 9 | 2,180 |
| Windows 接線完成 | 2,167 | 15 | 9 | 2,191 |

最後一輪 2,073 個 Swift、100 個 .NET、18 個 Python。比首輪多 96 項，全部通過。主套件 9 項、AIROOMFiles 6 項在建立符號連結時遇到 Win32 1314。另有 9 項需真實服務或線上版本資料而跳過。SwiftPM 建置目錄捷徑也有權限警告。WinUI x64 建置零警告、零錯誤。未調整例外清單掩蓋失敗。

- **復原與收據**　以收據 A1、原件 A2、已核對修改 A3 驗保留後能再寫回。驗首次寫入且舊快照損壞、無法確認版本、日誌同路徑替換、原件後改、重新檢查和另一頁已確認。保留原件後改，舊票號不得執行。復原選項只有宿主可決定。確認內容最多列五條路徑，其他路徑在完整清單。確認對話框的文案及指令用純函式測試。
- **工位與專案**　#465 以單檔 `data` 改成 `data/sub/note.txt` 並同時修改 `a.txt`。換核版兩次都在寫回前拒絕，原件完整，副本能撤回。尚未支援直接轉型。#466 在驗收時用 Windows 原生控制代碼分別占用工作副本、基準及原件。清理失敗不應重寫已驗收內容，原件被鎖應拒絕並可重試。三項都通過。另一個舊 .NET 修正分支沒有包含在此 PR。
- **介面**　從宿主重錄兩次各 98 份合成樣本。WinUI 隱藏視窗深淺色，600×460、760×540、1240×830 共 588 張，另抽驗 22 個情境的 1106×753 與 1920×1080 共 88 張。檢查頁面、鍵值、尺寸、動作是否可見、是否可用及裁切。先前版本和導覽修正的試用副本有前景視窗及 F11 驗證，最後送審版僅驗隱藏視窗和隔離啟動前檢查。
- **封裝**　本機 x64 ZIP 含 609 個清單檔案，逐項核對壓縮檔及解壓內容。以 main、0.3.0、pr111 和 main 刻意中斷共四組合成資料驗搬移、重試、舊版讀回及原件未動。另解第二份逐次損壞，見[九項拒絕清單](package.tsv)。所有案例均如預期，還原後重跑通過。本機 Debug、Release 宿主各跑 [183 項獨立案例](probes.tsv)，全數通過。這些額外案例是作者本機工具的紀錄，未計入 2,191 項。
- **未驗範圍**　正式資料、真實登入、模型派工、OBS 或 VTube Studio 實際開播、高對比、螢幕閱讀器、乾淨新機、ARM64、這個版本的 Mac 與 Linux 本機全量。

### 異常與重跑

1. `e4d2d60` 的中間全量另有一次 `WindowsWebSocketTests.testFourMiBExactlyIsAcceptedWithoutTruncation` 在 5.048 秒回報 WinHTTP 12030。沒有變更逾時，同一測試程式和最終版本各重跑 4 輪 × 8 項都通過。後三個里程碑全量也通過該項。原因仍未確定。
2. 760×540 第一次截圖在第 193 張後出現 `0xC000027B`。保留原始批次。單獨重跑設定頁 4 張、8 個新程序共 32 張及全批 196 張均過。沒有查到對應 Windows 事件，未確認原因。

### 反向驗證

[八組刻意改動與測試名稱](mutations.tsv)列出每次單獨改動、觸發的判斷與還原後結果。宿主 3 次、用戶端 5 次，各自驗證程式碼還原雜湊。宿主還原後 23/23，確認選項 11/11。

- 不指定 Windows 在安裝收據時才中斷，`testInterruptedManualReceiptInstallCanResumeOnlyWithMatchingDisplacedReceipt` 因舊收據尚未移開就失敗，找不到應保留的版本。把故障點設回安裝階段，復原、修改方案、報告、宿主與登入腳本重跑 98/98。
- 略過清除舊建議來源，`QuickNavigationChecks` 在切換頁面時偵測到殘留資料。還原後，按下候選項及唯一文字送出兩條路徑在深淺色共四組通過。
- 刻意拿掉回放頁面、改錯鍵值、只給局部更新、先給局部再補整頁、讓啟動狀態不符。修正前缺頁仍會輸出兩張圖。修正後五組都以結束碼 1 停止且不寫圖，正常樣本全量通過。

## 重跑

先看 [Windows 測試說明](../../../windows/Scripts/windows-tests.md)和[隔離封裝驗收](../../../windows/Scripts/Packaging/README.md)。在儲存庫根目錄用 PowerShell 執行。先核對基準，使用新的暫存位置。第一次建置會取得套件，離線環境請依測試說明預備固定版本。不得使用正式資料目錄。

```powershell
$base = git merge-base HEAD origin/main
$work = Join-Path $env:TEMP ("air-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
python -B -X utf8 -m unittest discover -s windows/Scripts -p test_checker.py -v
python -B -X utf8 windows/Scripts/test_windows.py --base $base --scratch "$work\b" --logs "$work\logs"
swift test --scratch-path "$work\b" --skip-build --filter 'ProjectWriteRecoveryTests|ProjectWritePanelTests|ProjectWriteStatusTests|WindowsHeldAcceptanceTests|testReplacingAFileByAFolderDoesNotPartiallyWriteOtherEdits'
dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj -c Debug --no-restore --filter FullyQualifiedName~ProjectWritePromptTests
```

## 保留給共用 Core 的問題

- [#469](https://github.com/GangeWang/AI-Room-Native/issues/469) 帶下載標記或特殊屬性的檔案，刪除時會卡住整輪驗收。需核對原件、資料流與屬性，保留硬連結及自訂權限的保護。
- [#470](https://github.com/GangeWang/AI-Room-Native/issues/470) Core 直接匯入 WinSDK，Claude 首輪在 Mac 驗到架構測試失敗。相關檔案未動，不能放寬測試。
- [#471](https://github.com/GangeWang/AI-Room-Native/issues/471) 長路徑副本移入資源回收筒失敗。失敗必須保留資料和位置，不可永久刪除。

三張單均待決策。本 PR 供獨立審查，不關閉 #391、#465、#466 或上述 Core 追蹤項目。
