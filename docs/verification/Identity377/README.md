# #377 Windows 附件回復時的檔案身分

Codex 於 2026-12-18 從 #379 合併點 `c8046f17257ea5241cfac6876bb6194b9c69f5a7` 驗證。候選版 `git rev-parse HEAD:macos` 為 `a8aa6d070cc485a831da69ca2f9dc2f3c3e7e8c4`。下列結果由我實跑，CI 和其他審查者另計。

[逐名結果](cases.tsv) · [21 次反向驗證](reverse.tsv) · [原生編譯與程序鎖](builds.txt)

**Windows 實機是 NTFS。** 沒有可用的 ReFS 卷。高位碰撞以受控識別碼搭配真實的暫存目錄、硬連結、替換檔和復原操作驗證。沒有在 ReFS 觀察到實際碰撞，亦未建立或格式化測試磁碟。

## 修正與相容性

- [Microsoft 對舊索引的說明](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/ns-fileapi-by_handle_file_information)指出 ReFS 上 64 位元的檔案編號不保證唯一。[FILE_ID_INFO](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_id_info) 提供磁碟區序號與檔案識別碼。附件回復現在同時核對類別、64 位元磁碟區序號與識別碼的 16 個位元組。讀不到身分便回報錯誤，保留未清完的交易供重試。
- 只有 POSIX 和可證實舊索引相等、識別碼高半為零的 NTFS 目錄沿用數字 `directory`。其他 Windows 目錄在 `airoom-material-v1` 寫入 `wideDirectory` 的 volume、low、high，省略舊欄位。舊版解碼器需要數字，因此會跳過新格式。新讀者遇到同時含兩種身分、缺少必要欄位、目錄不符或舊編號無法證實的紀錄，均不清理。這可能留下待人工確認的暫存目錄和連結。
- 正式存檔、專案刪除回執與主檔提交順序不變。既有專案回執只能容納一個 UInt64，遇到無法表示的識別碼仍明確拒絕。這項修正沒有處理其他程序恰好在比對後、移除前再次換檔的情況。

## 實測

| 平台 | AIROOMFiles | 附件交易 | 工作區與專案刪除 | 其他 |
|---|---|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Swift 6.4 | Debug、Release 各 32/32 | 15/15 | 23/23 | 全量 1,326 通過、17 跳過、0 失敗，無畫面 283/283，Release 專項 113/113 |
| Windows 11 Pro x86_64 MSVC，Swift 6.4.3，NTFS | 32/32 | 15/15 | 23/23 | 檔案目標建置成功，完整 Core 兩版皆先缺 CoreFoundation |
| Linux x86_64，Swift 6.4.3，tmpfs | 32/32 | 15/15 | 23/23 | 檔案目標建置成功，完整 Core 兩版皆缺 SpeechPlaying 與 CoreGraphics |

- 三台程序鎖都通過。第二個寫入者先受阻，第一個未清理就離開後可進入。Windows 多一個原生 WinSDK 測試，少一個 POSIX 模式測試。非 Mac 兩台各 70 項獨立測試通過，原始碼清單 293 份 SHA-256 相同，swift-crypto 3.15.1、swift-asn1 1.8.1。兩版都檢查套件目標圖，Linux 另查匯入。WinSDK 的 wchar_t 警告在基線也存在。完整 Core 兩版均退出 1，這只能比較目前看得到的阻擋，後續編譯仍由 #286 追蹤。
- Mac 的 full 與 headless 共 1,626 個具名結果，涵蓋 [A 段 1,508 項](../ABaseline/cases.tsv)及 [#379 的 1,614 項](../Trash284/cases.tsv)，逐名逐結果一致。兩批各增加六案。[五份測資](../ABaseline/baseline.json)雜湊一致。表內各批可能重疊，`-` 表示該批未執行。
- 17 項既有跳過為 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、線上版本 1、雙 VTS 1 與 ZCode 4。本輪未啟用外部帳號、連線和雙 VTS 整合，未重裝正式 App。
- Mac 基線與加入新交易測試前的 Debug 專項各 107/107，候選交易測試 15/15。Release 專項同篩選條件 113/113。AIROOMCrypto 3/3。外部 SwiftPM 客戶端 Debug、Release 均通過兩種引用的 129 鍵雙語、雜湊、檔案、可回復搬移及 Apple 儲存。
- Mac 跨版使用 [14B 的腳本](../Material284/compatibility.sh)和 `6ea99b6`。兩版互相接回中斷交易，以三個合成位元組、state.aesgcm 或 state.json、提交前或提交後交叉測試。提交前撤回新連結，提交後保留，八種組合全過。這裡只驗證檔名和交易流程。

### 測試輸入與結果

[檔案套件](../../../macos/Packages/AIROOMFiles/Tests/AIROOMFilesTests/WindowsFileIDTests.swift)逐一翻轉 16 個位元組，各自都讓身分不同。長度 0、8、15、17 均被拒絕。驗證高位非零的專案回執無法輸出，ReFS、exFAT、未知磁碟或索引不符時均不能靠舊數字清理。Windows 實機建立目錄及內容為 1、2、3 的「實測.dat」，另開控制代碼直接詢問 WinSDK，兩者序號及 16 個位元組都一致。環境變數要求實際查到 NTFS。

[六個交易測試](../../../macos/Tests/AIROOMCoreTests/MaterialTransactionTests.swift)以暫存附件 1、狀態 2、替換檔 9 測試。低半同為 42，只改高半或只改磁碟區序號高位，兩案都保留 9。分別改目錄高半、低半或磁碟區時保留回執和連結，改回完全相同才清理。另驗高半為零仍不能以不可信的舊編號清理、混合與缺欄位的回執不清理、查詢拋錯保留一筆待回復項目且重試成功。上述預期與實際相符。

## 重跑

從儲存庫根目錄執行。base 欄用合併點的獨立副本執行第一個 Debug 篩選，pre 為加入六案前的對照。trial 是 MaterialTransactionTests。重跑跨版腳本需包含舊 commit。

```sh
bash docs/verification/Material284/compatibility.sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='MaterialTransactionTests|FilePublicationTests|InterruptedMaterialTests|ProtectedWriteTests|StorageBoundaryTests|ArchitectureBudgetTests|DeskWorkspaceTests|TrashReplayTests|ProjectFlowCoordinatorTests'
swift test -j 6 --filter "$focus"
swift test -j 6 --filter MaterialTransactionTests
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter "$focus"
swift test --package-path Packages/AIROOMFiles
swift test -c release --package-path Packages/AIROOMFiles
swift test --package-path Packages/AIROOMCrypto
bash Scripts/test-material.sh
bash Scripts/test-workspace.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

Linux 從 macos 目錄依序跑下列命令，兩版都查目標圖及最後一行。

```sh
bash Scripts/test-workspace.sh
swift test --package-path Packages/AIROOMFiles -j 4
bash Scripts/test-material.sh
swift package describe --type json
swift build --target AIROOMFiles -j 4
swift build --target AIROOMCore -j 4 -Xswiftc -no-color-diagnostics
```

Windows 先在 Mac 的 macos 目錄跑 `bash Scripts/test-workspace.sh --stage Workspace`、`bash Scripts/test-material.sh --stage Replay`。將兩份純原始碼與主套件放到 Windows 的隔離目錄，核對封裝雜湊後解開。從主套件目錄用新 PowerShell 工作階段執行。兩版都查目標圖和最後一行。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:SWIFTPM_ENABLE_DETERMINISTIC_RESOLUTION = '1'
swift test --package-path Workspace -j 6
swift test --package-path Replay -j 6
swift run --package-path Replay MaterialLockCheck
swift package describe --type json
swift test --package-path Packages/AIROOMFiles -j 6
swift build --target AIROOMFiles -j 6
swift build --target AIROOMCore -j 6
```

**#286 待補測**。在已有 ReFS 的主機開獨立 PowerShell 工作階段，先把 TMP 和 TEMP 指到該卷上可寫的測試目錄，把 AIROOM_TEST_FILESYSTEM 設成 ReFS。跑 `swift test --package-path Replay/AIROOMFiles --filter WindowsFileIDTests`、`swift test --package-path Replay` 與 `swift run --package-path Replay MaterialLockCheck`。應查得 ReFS、識別碼一致、目錄拒收舊數字，並驗證硬連結、交易復原與程序鎖。若該卷不支援操作，記下環境及錯誤。結束該工作階段便不保留環境變數。

## 反向驗證

在隔離副本逐列套用[反向表](reverse.tsv)的單一替換，路徑以 macos 為基準。每次執行 `swift test --filter '類別/方法'`，檔案套件另加 `--package-path Packages/AIROOMFiles`。要求指定案例出現表列斷言失敗，編譯失敗不算。每次還原原文後才改下一處。R10 至 R16 的 260 表示原應保留的檔案已消失，已移除本機路徑及 UUID。

- Mac R01–R09 改序號、識別碼、長度與舊格式守門，R10–R19 改檔案比對、暫存回執、錯誤與清理。19 次均如表失敗。前後逐份核對 442 個來源雜湊，AIROOMFiles 32 項及 `swift test -j 5 --filter 'MaterialTransactionTests|FilePublicationTests|InterruptedMaterialTests|ProtectedWriteTests|StorageBoundaryTests'` 的 37 項前後均 69/69。
- Linux R20 先通過三個識別碼測試，截短磁碟區序號使指定測試失敗。Windows R21 先通過四個測試，翻轉實際序號最高位，獨立查詢比對失敗。兩台還原檔案並核對雜湊，完整檔案套件各 32/32。

## OBS 本機錄影

依[OBS 流程](../CLIEvents214/README.md)，在隔離副本加入本機 LiveOBSRecordingCheck。第一次啟動 OBS 33.0.3 遇到 Metal 初始化失敗，核對測試實體沒有輸出，正常結束逾時才強制退出該實體。重開選正常模式，未改圖形設定。啟動失敗原因未確定。

候選 WorkbenchModel 接 CLI 替身輸入 `Cold Start QA277`，由 AI Room 控制真實 OBS。背景、字幕均出現，連續中止兩次，工位與直播各取消一次。錄影啟停各一次，沒有推流。OBS 關閉、原設定與場景集合還原，正式加密主檔雜湊不變。錄得 MKV 5.205 秒、1920 × 1080、H.264／AAC，整段解碼通過。影片留在本機，SHA-256 為 `d1256e6649c990dfc4bd6c101a3c47b5d02247cc451237f280780177c3a05bd9`。

```sh
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv
ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -
```

## 靜態複查

對照 #379 和 A 段 `06b37de` 的附件交易路徑。SRP 與 DIP 方面，WinSDK 查詢及解碼由 AIROOMFiles 集中處理，Core 決定是否可清理，查詢可單獨注入，預設仍走正式服務。保留原 Entry 建構方式，代價是公開高半和舊格式相容標記。沒有新增 UI 匯入，也沒有擴大宿主協定。I14 預算測試通過。I19 仍先建立不覆蓋既有檔案的連結，主檔是否已提交決定要否回復。本次未重新驗收所有不變量，完整核驗留 #308。#380 的跨平台交叉編譯問題另案處理。
