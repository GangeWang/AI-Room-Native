# Core 第二批作者驗證

［驗證 Codex 2026-12-30 16:47 +08:00］本次整合 #474、#477、#478 與 #495。產品程式提交為 [59c027c5](https://github.com/GangeWang/AI-Room-Native/commit/59c027c5d12e94a2ceaa59e701af5b50acf637ee)，對齊 main `9dbe1a8c`。測試副本從 `fb6e65e7` 建立，其後 main 只更新了 #501 的 TODO。已核對 [57 個檔案](inputs.tsv)和排除文件後的 CI 內容識別碼 `16be45e56cf9f3dd4a4b701c95814aece36c9284`。兩次主線快照的程式沒有差異。

[4b8ec511](https://github.com/GangeWang/AI-Room-Native/commit/4b8ec511d749c7a18e5e91adf42a0352b9845fd3) 只將兩個新測試的 JSON 設定改為共用 JsonSerializerOptions.Web，消除兩項 CA1869。更新後的內容識別碼為 `8150421a69e0afd43262312b62d3bfe453958837`。重建桌面並用實際宿主重跑[全部 180 項用戶端測試](client-retest.tsv)和 16 組桌面反向驗證。兩個版本的測試名、結果及刻意改錯時失敗的案例相同。下表用更新後的用戶端紀錄，其他項目沿用 59c027c5 的相同來源，不重複計數。

## 全量測試

| 平台 | 通過 | 跳過 | 失敗 | 本批新增 | 實際環境 |
|---|---:|---:|---:|---:|---|
| Mac | 2,423 | 17 | 0 | 44 | macOS 27.3 arm64、Xcode 27.0、Apple Swift 6.4 |
| Linux | 1,867 | 9 | 0 | 40 | Linux x86_64、Swift 6.4.3 |
| Windows | 3,039 | 9 | 0 | 48 | Windows 11 26300 x64、NTFS、Swift 6.4.4、.NET SDK 10.0.405 |
| **合計** | **7,329** | **35** | **0** | **132** |  |

對照 [#513 第四輪](../CoreWindowsPaths501/review4/cases.tsv)的 7,232 筆具名結果，以平台、套件與測試名三者一起比對。原有測試全部保留，35 筆跳過逐名相同。[全量清單](cases.tsv)另有[分組統計與日誌雜湊](suites.tsv)、[新增案例](added.tsv)、[跳過原因及程式行號](skips.tsv)。

- 三平台統計涵蓋根 Swift 套件、AIROOMCrypto、AIROOMFiles。Windows 另外納入新桌面用戶端、測試檢查器與舊 .NET Core 的離線案例。轉接層、重播、邊界、反向及額外重跑分開記，不加回全量數。
- 未啟用會存取真實模型、登入狀態、外站發版紀錄與雙 VTS 的測試。舊 .NET Core 另依專案離線條件排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests、RoundtableLiveTests。這三個類別不在全量分母中。
- [Mac 和 Linux 共 41 個步驟](mac-linux.tsv)還包含架構、模組邊界、重播、檔案與程序、媒體及 Release。無畫面驗收另跑 Mac 702、Linux 699 項，均通過。Mac 原生程式及外部 SwiftPM 消費者 Debug／Release 已建置。另將 [中間提交單獨建置](intermediate.tsv)，依賴更新 7 項及副本修正 78 項通過。
- 這份文件只記錄作者自測，GitHub Actions 與 Claude 複審以 PR 上的紀錄為準。未做實際公開直播、真實登入、使用者正式專案的完整 GUI 驗收或發版。

## #477 和 #478 的新舊版對照

在 Mac 上對基準及候選樹各加入相同合成測試，三個案例在基準確實失敗，候選版全部通過。[對照輸出](comparison.tsv)保存兩次執行結果及原始日誌雜湊。

| 輸入 | 基準 | 候選版 |
|---|---|---|
| 只有 sample.txt 被修改，移走工作副本後退回要求補 other.txt，尚未答覆 | 累積寫檔兩次，sample.txt 還是原稿，專案卻顯示完成 | 維持待驗收，寫檔次數仍是一次。另測明確選重跑，累積寫檔三次，驗收後兩份成果都在 |
| 原有 1,000 個檔案，兩任務各從初始副本新增 700 個 | 合入 2,400 個檔案後讀取失敗，顯示 0 且不能驗收 | 擋下第二次合入並保留它的副本。清單仍列 700 筆新增，驗收後有 1,700 檔 |
| 原始檔 1 byte，兩任務各增加 128 MiB | 超限 1 byte 仍合入，清單顯示 0 且不能驗收 | 第二項留在任務副本，第一項可驗收，合計 134,217,729 bytes |

[三平台 15 個實量案例](measured.tsv)包含上述兩個超限輸入、2,000 與 2,001 檔、剛好 256 MiB。每一項都用實際資料夾、預設限制和正式寫回流程。正好到上限可通過，多一檔或多一位元組會拒絕該次合入。

正式測試另含舊存檔、原始資料夾已經寫回、檔案同長但內容不同、取消、切換頁面、過期答覆、存檔失敗、重新啟動流程後接續、中斷合入、失敗後補充，以及監測到外部異動時只退回該任務。Mac 對話框測試透過 AppKit 傳送合成按鍵，涵蓋 Return、數字 Enter 和 Escape。Windows 由 Host 的命令測試及 .NET 的確認流程測試覆蓋，未將它們計為 WinUI 真人點擊。

## #474 相容性、打包與 #495 排程

- Swift Crypto 由 3.15.1 固定到 5.4.0，Swift ASN.1 保持 1.8.1。Mac 使用系統 CryptoKit。Linux 和 Windows 使用相同修訂，根鎖檔及子套件版本已核對。[版本與授權來源](check-deps.log)及[18 次合成資料互讀](interop.tsv)可逐項比對。每個平台讀回三端分別以新舊版產生的資料，內容都等於「AI Room 相容測試 474」。ZCode 僅使用測試資料，未讀取真實登入資訊。
- #486 已處理 Windows NuGet，這一批重驗還原和打包，不再改 NuGet 版本。本機 x64 測試包版本 0.7.1，解壓後核對 611 份檔案，授權與檔案內容相符，未見 NU1603。 [封裝檢查](package.json)含 ZIP 雜湊、解壓後逐檔核對及授權文字。[四個遷移案例](migration.json)均能用舊程式庫讀原始資料，保留中斷內容，重試不覆寫，且可讀回新編輯。只建立隔離測試包，未安裝或上傳成品。第一次封裝因 SSH 的 PATH 未含 pwsh.exe 而未啟動。從已註冊的套件確認 PowerShell 7.7.0，僅在本批子程序指定路徑，重新執行後通過。封裝測試有執行宿主，沒有開啟 WinUI 視窗。
- Mac 透過 Ruby 和實際 YAML 檢查 16 組路徑。原流程漏掉[四個 Host 路徑](trigger-prior.log)，[候選規則](trigger.log)符合所有案例。原本的 main push、核心、鎖檔、Mac、工作流程與共用腳本保留，Windows 專用執行檔、XAML 和說明文件沒有因此被加入。
- Mac 和 Linux 的內容沿用腳本各通過 41 項。[Mac](event-cases.log)及 [Linux](scope-linux.log)都用獨立 Git 倉庫及模擬 gh。Linux 沒有 Ruby，YAML 解析只在 Mac 做。這份 PR 也修改 Core，不能只靠它證實只改 cli/ 時的 GitHub 實際排程。

## 反向驗證

共 234 組。下面列的是刻意改動、預期偵測、實際失敗和還原後結果。未啟動或只發生編譯錯誤的執行一律不計。

| 範圍 | 組數 | 操作和證據 |
|---|---:|---|
| 專案與宿主 | 193 | [逐案差異及斷言](review-reverse.tsv)，[原始與還原整組對照](reverse-controls.tsv)。Mac 69、Linux 62、Windows 62。每次只觸發一項，確認具名案例失敗，還原後整組各 41、37、37 項通過 |
| Windows 桌面決策 | 16 | [10 個換機決策與 6 個讀取狀態改動](desktop-reverse.tsv)，逐項核對成功、失敗、還原三份 TRX，共 [186 筆結果](desktop-cases.tsv) |
| 合成舊資料及平台處理 | 6 | [三平台各兩項](compatibility.tsv)，替換測試標記或測試家目錄，非 Mac 則把「不支援」改成其他錯誤。還原後原測試均通過 |
| 工作流程 | 12 | [逐一回退十處 checkout，再各移除一個觸發條件](actions.tsv)，版本檢查或對應路徑判斷失敗，還原後 18 項檢查全過 |
| 內容沿用 | 6 | [Mac 和 Linux 各三組](tested-reuse.tsv)，依次錯把 Host、Host 測試排除，或把文件算成程式。每組都抓到內容鍵和文件移除後清單不符，還原後各 41 項通過 |
| 打包通知 | 1 | [只在授權資料副本還原舊修訂](notices.tsv)，通知檔檢查拒絕舊修訂，復原後再次通過 |

Mac 和 Linux 在獨立副本按表中 original → mutation 替換一次，以指定測試篩選並核對失敗的名稱與原因，接著還原、比對 SHA-256、重跑該案例，最後驗完整組。表內換行記為 `\n`。Windows 的測試副本一次編譯有條件的變體，先確認不啟用開關時全部通過，再用環境變數 AIROOM_B2_CHECK 一次啟用一個 ID，每次僅執行指定測試。相同位置的項目共用變體，一個程序只選一個值。還原全部來源和雜湊後重新編譯並跑整組。程式庫本身沒有這些測試開關。

## Windows 中斷、失敗及重測

1. 初稿有兩個測試仍假設舊目錄。改用程式取得的實際目錄後，[Windows 重點測試](windows-interim.tsv)中 b2final 的 195 項全過。
2. 首輪全量執行時主機滿載，已停止後續排程，完整記錄只取得 225 項，其中 218 通過、4 跳過、3 失敗。指揮室等 10 秒仍未完成，子代理測試缺少稍後的中斷回覆，模型清單耗時 12.376 秒超過 8 秒。高負載與失敗同時出現，無法判定是哪個應用程式造成。
3. 初次 Windows 反向測試直接啟動測試程式，回傳 0xC0000135，沒有實際執行失敗注入。當次的原始、未開啟變更和還原對照各 37 項通過。後續改用 SwiftPM 啟動，從頭驗證。
4. 本次依授權從前段 4 核 8 緒改成 8 核 16 緒，完整重跑時維持原測試時限和斷言。[五個失敗案例前後對照](windows-rechecked.tsv)及[資源限制與子程序取樣](affinity.tsv)分列。每次執行都將子程序納入同一個 Windows Job Object，工具平行度依次為 4、8。本輪 [Windows 16 個驗收步驟](windows-steps.tsv)皆成功，4,971 筆子程序取樣均符合本輪設定。


## Mac OBS 實錄

使用 OBS Studio 33.0.3、隔離的 QA 場景、合成成員和 997 Hz 測試訊號。由 AI Room 的 WorkbenchModel 啟動本機錄影，確認場景切換與字幕接收，執行全部中止，檢查直播與工位工作均已取消、錄影停止。每次執行前檢查沒有進行中的輸出。未推流，未開啟真實帳號或變更系統音量。

第一次啟動 OBS 在 Qt 和 CoreText 載入字型時崩潰，接著遇到非正常結束提示。只備份移開當次測試產生的兩個空白啟動標記後，完成下列兩次錄影。以 ffprobe 計幀並用 ffmpeg 完整解碼 H.264 與 AAC 雙聲道 48 kHz。兩次都恢復原設定檔與場景，關閉測試所啟動的 OBS 後比對 12 份設定，SHA-256 均與錄製前一致。原影片只保留在本機。

| 場次 | 影像 | 實測音訊 | 紀錄 |
|---|---|---|---|
| 第一輪 | 1920×1080，310 幀，5.184 秒 | 997.06 Hz | [媒體](obsSignalB2Run-measurement.json) · [還原](obsSignalB2Run-restoration.txt) |
| Windows 恢復後補錄 | 1920×1080，316 幀，5.317 秒 | 996.97 Hz | [媒體](obsSignalB2Resume-measurement.json) · [還原](obsSignalB2Resume-restoration.txt) |

## 重跑

在新建的測試副本執行。下列命令從根目錄開始，先跑原始套件，額外的驗收檔案最後才複製到另一份隔離副本。GitHub CI 會移除文件，產品與正式測試均不讀取此資料夾。

```bash
set -eu
qa="$PWD/docs/verification/CoreProjects474"
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
jobs=5
if [ "$(uname -s)" = Darwin ]; then jobs=6; fi
list=$(mktemp)
swift test list -j "$jobs" > "$list"
swift test --skip-build -j "$jobs"
swift test --package-path core/Packages/AIROOMFiles -j 5
swift test --package-path core/Packages/AIROOMCrypto -j 4
python3 core/Scripts/check-core-graph.py
bash core/Scripts/check-replay-cases.sh "$list" AIROOMCoreTests
bash core/Scripts/test-workspace.sh
bash core/Scripts/test-material.sh
bash core/Scripts/test-execution.sh
bash core/Scripts/test-media.sh
swift build -c release --target AIROOMCore -j "$jobs"
bash .github/scripts/test-tested.sh
python3 -B "$qa/scope-break.py"
if [ "$(uname -s)" = Darwin ]; then
  ruby "$qa/check-trigger.rb"
  swift test --skip-build --filter ArchitectureBudgetTests
  bash core/Scripts/test-headless.sh
  bash macos/Scripts/test-companions.sh
  bash core/Scripts/test-swiftpm-consumers.sh
  bash core/Scripts/test-swiftpm-consumers.sh release
  swift build -c release --product AIROOMNative -j 6
else
  bash "$qa/linux-headless.sh"
fi
git diff --exit-code -- Package.resolved
```

Mac 與 Linux 的測試副本另有 SHA-256 清單，前後比對來源及 Package.resolved。Linux 使用 [ELF 檢查版](linux-headless.sh)保留原來的無畫面案例清單和相依圖檢查，以 file 和 readelf 核對 Linux 執行檔與動態依賴，取代原腳本結尾的 Mac XCTest bundle 檢查。

額外驗收時，將 qa 指向本報告資料夾的絕對路徑。重現舊行為只跑第一個篩選，基準與候選版使用同樣的程式。第二和第三個篩選在修正版分別跑容量與互讀。用 Windows 主機時指定隔離的 SwiftPM 建置目錄和該次允許的工作數。

```bash
cp "$qa/Transfer477.swift" "$qa/Scale478.swift" core/Tests/AIROOMCoreTests/
swift test -j 5 --disable-automatic-resolution --filter 'Transfer477|Scale478/testCombined'
swift test -j 5 --disable-automatic-resolution --filter Scale478
cp "$qa/Matrix474.swift" core/Packages/AIROOMCrypto/Tests/AIROOMCryptoTests/
swift test --package-path core/Packages/AIROOMCrypto -j 4 --filter Matrix474
```

Windows 在獨立 NTFS 資料夾執行以下流程。使用已快取的 SwiftPM checkouts 和 NuGet，先驗證候選檔案雜湊，讓臨時副本索引中的 Package.resolved 與候選版相同，再由原測試腳本在最後檢查是否漂移。

1. 執行 `python -B -X utf8 -m unittest discover -s windows/Scripts -p test_checker.py -v`。以 `windows/Scripts/test_windows.py --base fb6e65e7d70e119b3038f528bb0620f41a1fc008 --scratch <建置目錄> --logs <空目錄> --offline` 驗證。實測透過本機控制程式限制平行度並將根套件拆成 [14 組](windows-groups.tsv)，避免 Windows 命令列長度限制，保留原本的檢查器、時限與斷言。測試程式放在 E 槽，檔案樹組 TEMP 在 E，其他組在 C。先用 `swift test list` 取得名稱，再用各組篩選規則執行 `swift test --skip-build -j 8 --filter <規則>`，核對無重疊及遺漏。
2. 用 `dotnet test windows/AIROOMCore.Tests/AIROOMCore.Tests.csproj -c Debug --filter "FullyQualifiedName!~ZCodeAppServerLiveTests&FullyQualifiedName!~ProjectFlowLiveTests&FullyQualifiedName!~RoundtableLiveTests"` 重跑舊版離線案例。以 `dotnet build windows/AIROOMDesktop/AIROOMDesktop.csproj -c Release -p:Platform=x64` 核對桌面編譯。離線來源設成本機 NuGet 快取，停用編譯伺服器重用。
3. 使用 PowerShell 7 和 windows/Scripts 下的 New-DesktopPackage.ps1，傳入獨立的 -ScratchPath、空白的 -Destination、-Jobs 8 和套件快取 -NuGetSource。解壓後跑 Test-DesktopPackage.ps1，比對每個檔案與授權雜湊。將舊版 AIROOMCore.csproj 編譯到隔離目錄，用 Test-DesktopMigration.ps1 的 -HostPath、-ScratchPath、-LegacyCore 參數帶入解壓的宿主、測試目錄及舊程式庫。
4. 反向驗證限拋棄式副本。從表格讀取單一替換和預期失敗項目，Swift 用 `swift test --filter '類別/方法$'`。C# 用 `dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj -c Release`，篩選 RoundReopeningTests 或 RoundFileStatusTests。先驗原版，變更後確認失敗名稱，再還原來源及重跑。

## 自審與相容性

- Core 將報告比對、確認與重新開啟集中於 ProjectRoundReopening。Host 保留一次性答覆，Mac 與 WinUI 處理對話框和呈現。沒有把 UI 框架引進 Core。檔案清單、目錄身分及交易仍由既有工作區元件處理，未引進第二套寫回機制。
- 檢查 #504 的縮短路徑與回收區行為。只讀取清單、預覽與詢問缺失副本時，會保留已移走專案的原位置。實際開始工作才建立副本。#477 新欄位可缺省，舊存檔無法證明已寫回時須由使用者確認。
- #478 的兩個公開 Swift `roundChanges` 現在會拋出錯誤。倉庫內呼叫端已調整，自行使用這兩個 API 的外部程式需補上錯誤處理，未驗證倉庫以外的呼叫端。
- 49 個有原始碼行數限制的變更檔符合 800／1,200 行上限，歷史超限清單及 WorkbenchModel 成員基準未變。[Mac 編譯警告](mac-build-warnings.tsv)記錄基準與候選版出現的訊息，既有 Sendable 與輔助使用介面棄用警告仍在。

- 舊版 .NET 的編譯仍列出既有的可空性、舊 API 和分析器警告。這批沒有改動那兩個舊版專案。新桌面端的最終建置為零警告、零錯誤，兩項新增測試警告已消除。
