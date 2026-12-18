# B2 · #284 規劃 14D 與 #371　垃圾桶、專案刪除與復原回執

Codex 於 2026-12-18 從 #378 合併點 `ae564e621ebf89d0e9bacaa85f3962a5f43e498f` 驗證 0.6.0 候選。用 `git rev-parse HEAD:macos` 核對原始碼樹 `ae55d09d9ea37512a443ba21f0fdd3edd5992e9a`。以下是本輪親自執行的結果。雲端 CI 與其他審查人的驗證另計。

[逐名結果](cases.tsv) · [27 項反向驗證](reverse.tsv) · [平台編譯與鎖測試](builds.txt) · [Mac 垃圾桶往返](MacTrashRoundTrip.swift) · [跨版本測試](ReceiptExchangeTests.swift)

## 三平台實測

| 原生環境 | 工作區與回執 | AIROOMFiles | 附件交易 | 完整 Core |
|---|---|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Swift 6.4 | 23/23 | Debug、Release 各 29/29 | 9/9，程序鎖通過 | 全量 1,320 通過、17 既有跳過、0 失敗。無畫面 277/277，Release 專項 165/165 |
| Linux x86_64，Swift 6.4.3，tmpfs | 23/23 | 29/29 | 9/9，程序鎖通過 | 獨立測試共 61 項通過。完整 Core 兩版都缺 SpeechPlaying 與 CoreGraphics |
| Windows x86_64 MSVC，Swift 6.4.3，NTFS | 23/23 | 28/28 | 9/9，程序鎖通過 | 獨立測試共 60 項通過。完整 Core 兩版都先停在 AccountQuota.swift 第 2 行缺 CoreFoundation |

**真正的系統垃圾桶只在 Mac 驗證。** 另外兩台使用原生檔案系統，把合成資料搬至隔離目錄再放回。未提供宿主垃圾桶服務時，確認內建入口回報 featureUnsupported，原檔仍在。未接 Windows 資源回收筒或 Linux 桌面垃圾桶，也未改動 Windows .NET 應用程式。Windows 少一項 POSIX 模式測試，該項只編入 Mac、Linux。

候選兩台非 Mac 主機的來源清單共 291 份，SHA-256 一致。原生工具鏈都解到 swift-crypto 3.15.1、swift-asn1 1.8.1。兩版都檢查 SwiftPM 目標圖，Linux 另查共用測試匯入。Windows 保留舊有 WinSDK wchar_t 警告。初版的 Windows 重播已寫完 22 項成功日誌，但 SSH 未返回，另行取回比對遠端雜湊後結束該等待連線。表中數字來自最終版完整重跑。非 Mac 的整體編譯皆未通過，不能推斷後面沒有其他阻擋。

## 實測案例

- [專案回執與工位復原](../../../macos/Tests/AIROOMCoreTests/TrashReplayTests.swift)以合成專案和房間驗證。把副本移出後可清除提示，仍不可還原。同路徑複製一份時兩種操作都應拒絕。把原來那份移回才可驗證，復原後專案暫停、房間正確，草稿位元組一致。
- 兩份同名專案同時中斷。清除一張只影響指定回執，另一張回執、目錄與已搬移的草稿都保留。重複清除已不存在的回執可安全返回。新確認與舊確認分別比對密封資料摘要。損壞、其他專案的回執、符號連結、目錄查詢失敗，以及建立時間被改一奈秒，都不能當成原目錄或確定不存在。
- 工位人工復原以兩個快照和一份 write-back.json 測試。第一筆完成後把回復紀錄換成內容相同的新檔，應停止後續搬移。另讓第二筆失敗，確認列出剩下的快照與回復紀錄，重試時只移剩餘資料，紀錄最後才移走。
- [協調器整合測試](../../../macos/Tests/AIROOMCoreTests/ProjectFlowCoordinatorTests.swift)核對可寫守門、存檔失敗不搬移、移動前磁碟已移除專案、搬移失敗寫回原狀及寫回也失敗的警告。#371 用必須提供的保護服務，測試替身的 open 明確拋出 fileNoSuchFile。確認解密被呼叫一次、錯誤傳出，回執未變且仍會列出。
- [平台測試](../../../macos/Packages/AIROOMFiles/Tests/AIROOMFilesTests/RecoveryFilesTests.swift)驗證建立資料後與改名後的身分、同名複本、普通檔與懸空連結、快照列舉、連結目標、檔名與位元組比較，以及服務不可用時沒有永久刪除。
- [獨立重播](../../../macos/Scripts/test-workspace.sh)直接編入正式 ProjectDeletionJournal、DeskRecovery、DeskWorkspace、StateProtector 和工作副本來源。這個小套件以精簡的資料型別提供專案、房間、成員和存檔欄位，使用正式 SHA-256 與合成測試金鑰。Mac 全量、無畫面和跨版測試使用完整產品資料型別。測試金鑰只驗證流程，沒有存取使用者登入鑰匙圈。

## 重跑方式

從 macos 目錄執行。[逐名表](cases.tsv)各批會重疊，橫線表示該批未執行。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'ProjectDeletionTests|ProjectFlowCoordinatorTests|ProjectStorageTests|ProjectStoresTests|DeskWorkspaceTests|ProtectedWriteTests|StorageBoundaryTests|CommandWorktreeTests|CommandWorktreeGitTests|CommandRoomDeliveryTests|ArchitectureBudgetTests|ProjectRecoveryTests|TrashReplayTests'
swift test --package-path Packages/AIROOMFiles
swift test -c release --package-path Packages/AIROOMFiles
swift test --package-path Packages/AIROOMCrypto
bash Scripts/test-workspace.sh
bash Scripts/test-material.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

- full 與 headless 共 1,614 個具名結果，包含 [#378 的 1,594 項](../Workspace284/cases.tsv)和 [A 段的 1,508 項](../ABaseline/cases.tsv)，同名同結果。[五份基準測資](../ABaseline/baseline.json) SHA-256 未變。兩批各增加 10 個回執測試。
- base 與 pre 以 Release 專項的篩選條件在 #378 及初次拆分後改跑 Debug 各 155/155。old9、current9 是新增的不需新注入介面的九案，放入舊版及新版測試目標各 9/9。初次測資沒有標示目錄 URL，且假設還原的房間一定在第一筆，兩版均失敗。修正目錄標記並按專案 ID 核對房間後重跑。new 再加第十案，注入目錄查詢失敗。最終 Release 165/165。
- 外部 SwiftPM 客戶端在 Debug、Release 都注入可回復搬移，建立一份保留快照，丟棄工位後確認宿主收到正確目的地。既有選檔、雜湊、Apple 儲存和 129 鍵雙語兩種引用也通過。獨立加密 3/3。
- 沿用 12 項外部 CLI、發行與指揮室整合、1 項雙 VTS 和 4 項真實 ZCode 帳號的預設跳過。沒有以測試替身通過抵消真實帳號跳過。

Linux 從相同目錄執行以下命令。第一和最後一行也在合併點副本執行。

```sh
swift package describe --type json
bash Scripts/test-workspace.sh
swift test --package-path Packages/AIROOMFiles -j 4
bash Scripts/test-material.sh
swift build --target AIROOMFiles -j 4
swift build --target AIROOMCore -j 4 -Xswiftc -no-color-diagnostics
```

Windows 用上述兩個腳本的 `--stage` 選項在 Mac 準備純來源副本，分別命名為 Workspace、Replay。與主套件一起傳送，核對壓縮檔 SHA-256 後解開。從與兩個副本同層的主套件執行，兩版都驗目標圖及最後一行。

```powershell
swift test --package-path Workspace -j 6
swift test --package-path Replay -j 6
swift run --package-path Replay MaterialLockCheck
swift package describe --type json
swift test --package-path Packages/AIROOMFiles -j 6
swift build --target AIROOMFiles -j 6
swift build --target AIROOMCore -j 6
```

## Mac 真實垃圾桶與新舊回執

以下從儲存庫根目錄執行，需要能讀取 #378 合併點。先建立兩份隔離副本。這兩份額外測試不會加入一般 CI。實測時沿用本輪已核對雜湊的候選和舊版測試副本。

```sh
set -e
qa="$(mktemp -d)"
mkdir "$qa/old" "$qa/new"
git archive ae564e621ebf89d0e9bacaa85f3962a5f43e498f macos | tar xf - -C "$qa/old"
git archive HEAD macos | tar xf - -C "$qa/new"
proof=docs/verification/Trash284
cp "$proof/MacTrashRoundTrip.swift" "$qa/new/macos/Tests/AIROOMCoreTests/"
for copy in old new; do
    cp "$proof/ReceiptExchangeTests.swift" "$qa/$copy/macos/Tests/AIROOMCoreTests/"
    swift build --package-path "$qa/$copy/macos" --build-tests
done
bash "$proof/exchange.sh" "$qa/old/macos" "$qa/new/macos"
swift test --package-path "$qa/new/macos" --skip-build --filter MacTrashRoundTrip
```

- [exchange.sh](exchange.sh)讓兩版各寫一次含專案與房間的密封回執，再交給另一版讀。兩個方向都列出 EXCHANGE_OK，各有一筆寫入測試、一筆讀取測試，並核對讀取前後回執位元組相同。這裡用完整資料模型和 BackupTestProtector，不以密文在兩次寫入後相等為條件。
- [MacTrashRoundTrip.swift](MacTrashRoundTrip.swift)透過正式的 SystemTrash 移動含 UUID 與合成草稿的測試資料夾。只使用 macOS 回傳的目的地，核對目錄身分和專屬測試內容才移回。移出期間找不到副本、不能直接還原。原目錄放回後驗證通過、專案以暫停狀態還原，原始測試檔與未採用的草稿逐位元組相同。沒有列舉或清空使用者垃圾桶。初版及最終候選各執行一次，逐名表列最後一次。

## 反向驗證

[逐項變異](reverse.tsv)列出每次替換的唯一原文、改動、目標測試、失敗原因、首個錯誤摘要和還原結果。以 macos 為相對路徑，反斜線 n 表示換行。每次只改一處並確認指定 XCTest 失敗。移除個人路徑與隨機識別碼。27/27 命中。

```sh
swift test -j 5 --package-path Packages/AIROOMFiles
swift test -j 5 --filter 'TrashReplayTests|ProjectFlowCoordinatorTests|DeskWorkspaceTests|ProtectedWriteTests'
```

- Mac 先執行以上兩批。R01–R05 在第一行加上 `--filter 類名/方法名`，R06–R25 替換第二行的篩選條件。逐次還原，最後整批重跑 29/29 與 77/77，和起始結果一致，重跑前後 440 份檔案雜湊一致。
- Linux 與 Windows 另開乾淨的 AIROOMFiles 來源副本。先跑 `swift test --filter RecoveryFilesTests`，各 5/5。分別依 R26、R27 改動後，執行 `swift test --filter RecoveryFilesTests/testLinkFileAndDanglingLinkCannotProveMissingDirectory`。Linux 把非目錄錯誤當成不存在、Windows 取消目錄類型檢查時，原本應拋錯的斷言都失敗。重放原始檔並核對 SHA-256，重跑完整套件分別為 29/29 和 28/28。Linux 首次封裝時本機封存指標在尾端，尚未送出即失敗，重設指標後重跑成功。

## OBS 本機錄影

依[實機流程](../CLIEvents214/README.md)在同一原始碼的隔離副本加入本機 LiveOBSRecordingCheck，由候選 WorkbenchModel 使用 QA 場景、暫存資料與 CLI 替身控制 OBS 33.0.3。第一次啟動時 Metal 初始化失敗，核對時間、PID、測試埠、無錄影與無推流，正常終止逾時才強制結束這個測試實體。重啟選正常模式，未修改圖形設定。首次失敗的根因尚未確認。

合成輸入 Cold Start QA277，背景與字幕都有出現。工位與直播同時執行時連續中止兩次，各工作只取消一次。錄影啟停各一次，沒有推流。原設定與場景集合還原，OBS 已關閉，正式加密主檔雜湊不變。查得 5.250 秒、1920 × 1080、H.264／AAC，全片解碼成功。影片僅留本機，SHA-256 為 `e52651bbef753dd50ecd32f5fb49d5c0d2fbfd7970db1da964d4e1fd1a22924f`。

```sh
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv
ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -
```

## 結構與後續

- SRP 與 DIP。原本專案、工位及指揮室分別呼叫平台垃圾桶，回執直接讀取 Mac stat。現在由 AIROOMFiles 的 SystemTrash、DirectoryIdentity、WorkspaceSnapshots 處理。Core 保留清理順序、復原決策、原四個身分欄位與編碼。既有搬移回呼保留，工位公開可注入的入口，目錄身分也可單獨替換。取捨是加入 Linux 專用的 C 介面，沒有把所有檔案操作擴成單一協定。
- Mac 保留 lstat 的裝置、inode、建立秒數和奈秒。Linux 的 Swift Glibc 沒有匯出 statx，透過 C 讀取並核對類型、inode 和建立時間。不支援建立時間時明確失敗。Windows 使用 FILE_ID_INFO，舊格式無法無損表示的高位非零時拒絕，不截短。未測 ReFS、其他掛載方式、真實斷電、系統垃圾桶授權拒絕或每一種外部並行改動。
- 核對 #378 與自 A 段 `06b37de` 起的累積變更。I18 先存移除後狀態再搬副本，搬移失敗回存舊資料，成功才更新記憶體。I4、I12 的工作與儲存守門、I19 附件提交不變。I14 預算檢查通過。完整不變量核驗仍留 #308。
- 本批與 [13 儲存](../Storage284/README.md)、[13 加密](../Crypto284/README.md)、[14A 選檔](../Files284/README.md)、[14B 附件](../Material284/README.md)、[14C 工作副本](../Workspace284/README.md)合併構成 #284 的驗證紀錄。#239 跨平台匯出、#372 登入鑰匙圈、#374 相依版本與 #377 附件的 ReFS 身分另追蹤。#285 接續處理外部程序與媒體。#286 仍待完整跨平台編譯和交付驗收。
