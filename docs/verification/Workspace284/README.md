# B2 · #284 規劃 14C　工作目錄、工作副本與寫回

Codex 於 2026-12-18 從 #376 合併點 `b16994116581acf3eb3b805980250f5172e88651` 驗證 0.6.0 候選。執行 `git rev-parse HEAD:macos` 可核對原始碼樹 `ca9465c8d193a8c5302f9709f5af335a499400cf`。本頁列本輪實際執行項目。GitHub Actions 與他人驗收另計。

[逐名測試](cases.tsv) · [25 項反向驗證](reverse.tsv) · [建置診斷](builds.txt) · [獨立重播腳本](../../../macos/Scripts/test-workspace.sh)

## 三平台結果

| 原生環境 | 工作副本 | AIROOMFiles | 附件交易 | 整體結果 |
|---|---|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Swift 6.4 | 13/13 | Debug、Release 各 24/24 | 9/9，跨程序鎖通過 | 預設全量 1,310 通過、17 既有跳過、0 失敗。無畫面 267/267，Release 專項 115/115 |
| Linux x86_64，Swift 6.4.3 | 13/13 | 24/24 | 9/9，跨程序鎖通過 | 46 個獨立案例通過。完整 Core 仍缺 SpeechPlaying 和 CoreGraphics |
| Windows x86_64 MSVC，NTFS，Swift 6.4.3 | 13/13 | 23/23 | 9/9，跨程序鎖通過 | 45 個獨立案例通過。完整 Core 仍先停在 AccountQuota.swift 第 2 行缺 CoreFoundation |

Windows 少一項是 POSIX 模式位元案例，只在 Mac、Linux 編入。Windows 另在路徑案例檢查反斜線、磁碟代號、資料流分隔符號、保留裝置名稱及尾端句點或空格。未測 ReFS、網路磁碟、特殊 ACL、斷電、外部磁碟或在所有檔案系統強制啟用替代寫入路徑。

兩台非 Mac 候選核對同一份 284 檔 SHA-256 清單，包含主套件清單、Core、Presentation、兩個獨立套件、共用測試、測資與重播工具。在各自的原生環境建置。兩邊都解到 swift-crypto 3.15.1、swift-asn1 1.8.1。WinSDK 仍有先前的 wchar_t 警告，未關閉診斷。兩版均核對目標圖，Linux 另查共用測試匯入。非 Mac 的完整 Core 兩版皆未編過，只能確認目前顯示的錯誤相同，後續錯誤仍有待解除前置相依後確認。

## 實際案例

[工作區重播的 13 項測試](../../../macos/Tests/AIROOMCoreTests/WorkspaceReplayTests.swift)直接使用 WorkspaceStaging、WorkspaceDirectory、FileLockTable、PrivacyGuard 和 AIROOMFiles。獨立套件用 AIROOMCrypto 正式 SHA-256 實作組裝摘要，CLI 環境和提示詞入口若意外被呼叫就會失敗。它不會啟動模型或讀取正式資料。

- 副本、隱私與限額。使用含中文與空格的資料夾，驗證 baseline、work 與來源互相獨立。`.env`、`.build` 未複製，普通 `build` 保留。合成的測試內容第一次排除，依摘要放行後可複製，改動位元組後再度排除。驗證複製首檔後取消、超過三位元組上限、來源與儲存位置互相包含、同名被排除檔案不能遭寫回。
- 衝突、快照與回復。一起修改 a、刪除 b、新增 nested/added。提交回呼內確認三項都已套用，讓回呼拋錯，核對三項與原始基準均還原。重試成功後不再有差異。另驗較晚路徑有衝突時不動較早路徑、回復前出現新的外部修改時保留新內容及紀錄、快照完成後來源再改動時仍使用已保存的版本、依反序回復兩筆並再次確認無事可做。
- 目錄和工具讀取。父層為符號連結時拒絕讀取、寫回及建立副本。Mac、Linux 將原目錄改名，在舊路徑重建同名目錄，讀取仍取得原內容。Windows 要求持有期間無法改名。以 `a🍵尾` 測 UTF-8 分頁位移，核對目錄游標的位元組順序、過濾 .git 及拒絕上一層路徑。回復紀錄獨佔建立，紀錄存在時不能丟棄副本。
- [獨立檔案套件](../../../macos/Packages/AIROOMFiles/Tests/AIROOMFilesTests/WorkspaceFilesTests.swift)新增路徑、最後一個位元組與長度不同的 131,073 位元組檔、同名換檔與改名身分、連結和特殊項目、獨佔安裝與衝突後清理、讀取位移及 POSIX 權限保留。原有 17 項也一併重跑。

## 重跑方式

從 macos 目錄執行。以下各批有重疊，不可相加。[逐名表](cases.tsv)的橫線代表該批未執行。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 6
bash Scripts/test-headless.sh
swift test -c release -j 6 --filter 'WorkspaceReplayTests|WorkspaceFilesTests|DeskWorkspaceTests|ReviewFixesTests|RoundtableFolderTests|CommandWorktreeReaderTests|CommandWorktreeTests|PrivacyGuardTests|ArchitectureBudgetTests|SecurityTests|^AIROOMCoreTests.CoreTests/'
swift test --package-path Packages/AIROOMFiles
swift test -c release --package-path Packages/AIROOMFiles
swift test --package-path Packages/AIROOMCrypto
bash Scripts/test-workspace.sh
bash Scripts/test-material.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

- full 與 headless 共 1,594 個具名結果。和 [#376 的 1,568 項](../Material284/cases.tsv)、[A 段的 1,508 項](../ABaseline/cases.tsv)逐名比對，原案例皆同名同結果。[五份測資](../ABaseline/baseline.json)雜湊未變。兩批各增 13 個工作流程案例。
- base 是 #376 合併點的隔離副本，pre 是初次拆分後的候選。對以上 Release 篩選條件改跑 Debug，兩版均為 102/102，含 95 個 Core 與 7 個架構案例。把本批 WorkspaceReplayTests.swift 單獨放入舊版，執行 `swift test --filter WorkspaceReplayTests`，old13 為 13/13。最終 Release 重跑 115/115。
- leaf、leaf-release 為獨立檔案測試，crypto 獨立加密 3/3。外部客戶端的 Core 選檔、雜湊、Apple 儲存、129 鍵雙語和兩種引用方式在 Debug、Release 皆通過。
- 預設跳過沿用 12 項外部工具、模型、發行和指揮室整合，1 項雙 VTS，4 項真實 ZCode 帳號。未另外啟用這些服務。未登入真人鑰匙圈、替換正式安裝版或切換 Windows .NET 核心。

Linux 原生執行下列指令。主套件的目標圖與最後一行在合併點和候選皆執行。

```sh
swift package describe --type json
bash Scripts/test-workspace.sh
swift test --package-path Packages/AIROOMFiles -j 4
bash Scripts/test-material.sh
swift build --target AIROOMFiles -j 4
swift build --target AIROOMCore -j 4 -Xswiftc -no-color-diagnostics
```

Windows 用兩個腳本的 `--stage` 選項從相同原始碼產生新的純來源目錄，再傳送到 Windows 的空白暫存目錄。核對壓縮檔 SHA-256 才解開。先在 Mac 的 macos 目錄執行以下兩行，目的地取尚未存在的路徑。

```sh
bash Scripts/test-workspace.sh --stage /path/to/Workspace
bash Scripts/test-material.sh --stage /path/to/Replay
```

在 Windows 將 Workspace、Replay 與主套件的 Package.swift 放在同層，執行以下命令。兩版均執行主套件描述和最後一行。

```powershell
swift test --package-path Workspace -j 6
swift test --package-path Replay -j 6
swift run --package-path Replay MaterialLockCheck
swift package describe --type json
swift test --package-path Packages/AIROOMFiles -j 6
swift build --target AIROOMFiles -j 6
swift build --target AIROOMCore -j 6
```

## 反向驗證

每次在隔離副本只替換 [reverse.tsv](reverse.tsv) 的一列。反斜線 n 代表換行。逐項記錄原文、改動、指定測試、失敗原因、首個錯誤摘要及還原結果。移除機器識別碼和隨機暫存名稱。25/25 均確認是指定測試失敗。

```sh
swift test -j 5 --package-path Packages/AIROOMFiles
swift test -j 5 --filter 'WorkspaceReplayTests|DeskWorkspaceTests|ReviewFixesTests|RoundtableFolderTests'
```

- Mac 先執行上述兩批。R01–R06、R09 在第一行加上 `--filter 類名/方法名`，其餘 Mac 案例改用第二行並替換篩選條件。涵蓋檔案識別、分段讀取、權限、根目錄固定、衝突後清理、分頁、回復順序、快照、提交與清理失敗、內容放行和容量限制。R01–R24 每次都立即還原，最後重跑 24/24 和 68/68。與原先 92 個結果相同，整批重跑前後核對 433 份來源雜湊。
- Windows 初版只用 FILE_READ_ATTRIBUTES 開啟目錄，NTFS 允許目錄改名，讀取器失去原目錄。補入 FILE_LIST_DIRECTORY 並保持不分享刪除權。先重跑 12 個案例，再加內容放行測試，乾淨環境重播 13/13。R25 另在隔離的 Workspace 套件還原成只讀屬性，執行 `swift test --package-path Workspace -j 6 --filter WorkspaceReplayTests/testReaderKeepsTheOriginalRootOrPreventsRenamingIt`。目錄改名的 XCTAssertThrowsError 確實失敗。重新放入候選檔案並驗 SHA-256。變異前、還原後各跑 13/13。Linux 執行正常版，未另外做變異。

## OBS 本機錄影

依[實機流程](../CLIEvents214/README.md)，在核對 433 份來源的隔離副本加入本機 LiveOBSRecordingCheck，使用 QA 場景、一次性連線、暫存資料與 CLI 替身。第一次開啟 OBS 33.0.3 時 Metal 初始化失敗。確認未錄影、未推流、無監聽後，核對啟動時間、PID 及測試埠。介面沒有回應，正常終止逾時才強制結束這個測試程序。重啟選正常模式，未修改圖形設定，初次失敗的根因未確認。

由候選 WorkbenchModel 控制，合成輸入 Cold Start QA277，背景和字幕出現。工位與直播同時執行時連續中止兩次，各工作取消一次。錄影啟停各一次，無推流。原 OBS 場景集合和設定檔還原、OBS 關閉、正式主檔 SHA-256 未變。下列命令驗得 5.184 秒、1920 × 1080、H.264／AAC，全片解碼成功。影片只留本機，SHA-256 為 `e6433f779c899642c4e57f1940baaa9bb83989684ba9489a36b22abde6bf7aa4`。

```sh
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv
ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -
```

## 結構自審與交接

- SRP 與 DIP。原先 WorkspaceDirectory 在同一個類別決定交易順序並直接操作 POSIX 描述符。現在 [Core](../../../macos/Sources/AIROOMCore/WorkspaceDirectory.swift)保留衝突分類、分頁、交易與復原順序，[工作副本](../../../macos/Sources/AIROOMCore/WorkspaceStaging.swift)保留隱私、上限、取消和快照交換策略。檔案操作交給可注入的 WorkspaceCopies 和按平台編譯的 WorkspaceRoot。取捨是仍依賴本機套件的具體型別，未引入通用 FileManager 協定。
- 對照 #376 及 A 段 `06b37de`。Mac、Linux 保留相對於開啟目錄的操作、拒絕連結、寫前重新比對及獨佔安裝。Windows 用目錄控制代碼防止改名，拒絕重解析點，工作區復原比對使用磁碟編號與完整 FILE_ID_INFO。DeskRecovery 只改記憶體中的檔案身分，保留內容摘要、存檔和原本的復原紀錄格式。#377 是附件交易的另一套身分格式，未修改。
- 核對 I4、I12 的儲存與工作守門、I14 預算、I18 專案刪除與 I19 附件提交。未動 UI、工作啟動權限、刪除或附件交易。其他不變量以累積差異及既有測試核對，完整複驗留 #308。
- 使用工作副本不會限制外部工具的系統權限。未驗證所有競爭時序或所有掛載方式。#284 後續仍有垃圾桶、專案刪除及復原回執，#371 分開追蹤。#286 仍待非 Mac 整體 Core 建置及驗收。
