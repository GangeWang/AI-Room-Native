# 規劃 18 第 4A 批　Core 通知與直播回合

Codex 於 2026-12-20 在 #399 合併點 `f67bf104f89334d98f8f270b7034cac1d4ccd649` 的獨立工作樹驗證。Refs #286。

[逐案結果](cases.tsv) · [十組反向驗證](reverse.tsv) · [環境檢查及錄影摘要](checks.txt) · [規劃 18](../../HANDOFF_CORE_STEP18.md)

## 這一批的範圍

查過 #286、最初的 TODO 整理提交 `baa6cfe`、交接及現行程式，能定位的是變更前通知同時走單一回呼和訂閱的兩條路。沒有找到同一存檔需要刪除的重複寫入，也沒有找到作者對「雙寫」的另一份定義。依交接先處理可確認的重複入口，保留存檔、備份、還原和成員變更後回呼。

- `ArchiveState`、`ActivityState` 現在都只呼叫訂閱者。寫入前按照註冊順序同步通知。傳送中註冊者下一次才會收到，取消即時生效，釋放訂閱物件就釋放回呼。成員變更後才呼叫 `onMembersChange`。
- **外部原始碼要調整**。用 `let token = state.observeWillChange { ... }` 取代指定 `onWillChange`。訂閱期間保留 token，結束時 `token.cancel()` 或釋放。兩種 state 的 API 和 token 已公開。工作站的 `observeWillChange` 仍回傳取消閉包。原先需要優先處理的回呼要先註冊，沒有額外的優先槽。
- `LiveAgentSession` 實作者及原本呼叫 `AgentSession.sendAndWait` 的程式改用 `sendAndAwaitTurn`。直播收到 `.completed` 或 `.failed` 都算已結束回合，不重送。收到 `.notSent` 或 `.completionUnconfirmed` 依原行為回報逾時，結束輪播。先交還發言權並檢查使用者是否停止，再處理回合結果。期限維持 240 秒。指揮室仍自行判斷結果。
- 保留執行、平台及舞台各型別別名，將其註解改為正式 Core 介面。移除 Claude 在 #399 提到的 `DeskStore.loadAfterLaunch`。唯一的單元測試呼叫端改在組裝時指定載入草稿，呼叫既有協調器。正式啟動仍由 `WorkstationHost` 處理。
- 新增兩個直播測試，分別模擬終態錯誤和未送出，另測兩位成員啟動前已存的文字草稿。舊案例名稱保留以便逐名比對。名含 `LegacyCallback` 或 `SingleCallback` 的案例現在以獨立訂閱驗證原本的順序、取消、舊值和 App 橋接，沒有保留舊入口。

## 實測和修正

| 執行環境 | 結果 |
|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Apple Swift 6.4 | #399 1,385 通過、17 跳過。改版全量兩輪各 1,388 通過、17 跳過。既有 1,402 項結果逐名一致。 |
| 同一台 Mac 的隔離副本 | 無畫面 324/324，Release 專項 135/135。舊無畫面 322 項相同。A 段 `06b37de` 的 1,508 筆結果與 5 份固定測資 SHA-256 相同。相依圖和架構預算通過。 |
| Mac 外部客戶端及 CLI | Debug 和 Release 各執行一次訂閱、取消、別名和既有的 129 個鍵 × 2 種語言，皆通過。兩支獨立程式建置和六組本機協定交握通過。 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1 | 兩輪全量各 967 通過、9 跳過。比對 3b 紀錄，原有 974 項完全相同。依賴圖及 Release Core 建置通過。 |
| Windows x86_64，NTFS，Swift 6.4.3，Git 2.55.0.windows.3 | 共用目標及測試編譯通過。修正測試路徑後兩次定向測試各 44/44。 |

第一輪 Mac 篩選按檔名漏選部分類別，先跑 101 項，之後依實際 XCTest 類別名稱擴充至 135 項。首輪外部客戶端在兩種建置模式都遇到 `ActorIsolatedCall`，測試程式從同步入口呼叫主 actor。改用 `await MainActor.run` 後，兩種模式重跑通過。既有未用回傳值等編譯警告仍在。

Windows 的 #399 基準有 4/42 項失敗，加入兩個新回合案例後 6/44 項失敗。兩組測試寫死 Unix 路徑 `/usr/bin/true` 和 `/bin/sh`，找不到時收到 `missingBody` 並改走一般直播。用執行中的測試程式 `CommandLine.arguments[0]` 作為真實可執行檔路徑，仍經過正式檢查，注入的假 session 不啟動它。這一改只在測試目標。Mac 先確認 14 項直播測試成功，再重跑完整驗證。沒有調整 Windows 正式宿主或放寬執行檔檢查。

[案例表](cases.tsv) 的 `base` 是 Mac 合併點，`focus` 是初次篩選，`verified/*`、`rev/*` 和 `checked-*` 是修正測試環境前的結果。`original-windows-host` 是回測 #399。`path-check` 是 Mac 路徑測試。最終版看 `final/*`、`revised-linux-tests`、`final-windows-host` 和 `obs/launch2`。橫線表示該批未選，跳過另標 skipped。跨平台比較只取各自共用的案例。

## 重跑

從 macos 目錄執行。先在乾淨的 #399 副本跑 Mac 全量做比對。Linux 與 Windows 各使用獨立的目錄，包含套件描述與鎖定檔、共用 Sources、Packages、Scripts、Tests，排除 Apple 和 App 專用目標與建置目錄。依交接表格的版本核對測試名稱、結果和鎖定檔。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'StateObservationTests|QuotaAndStateTests|ActivityStateTests|LiveShowEngineTests|AgentSessionTests|AgentSessionReplyTests|LiveBodyToolTests|LiveAgentPlanTests|CommandLinkTests|CommandToolServerTests|DeskStoreTests|SharedStateBridgeTests|BackupPresentationTests|LiveStoreTests|WorkstationHostTests|DeskReplayTests|ArchitectureBudgetTests'
for mode in debug release; do
  bash Scripts/test-swiftpm-consumers.sh "$mode"
  bash Scripts/test-companions.sh "$mode"
done
python3 ../docs/verification/Execution285/companions.py debug release
```

Linux 在共用套件根目錄執行下列指令。

```bash
python3 Scripts/check-core-graph.py
swift test -j 5
swift build -j 5 -c release --target AIROOMCore
```

Windows 在 NTFS 暫存目錄用 PowerShell 執行下列指令。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift build --build-tests -j 8
swift test --skip-build --filter "WorkstationHostTests|DeskReplayTests|ActivityStateTests|StateObservationTests|LiveShowEngineTests|QuotaAndStateTests"
```

### 反向驗證

兩次都在另一個隔離副本先用上面的 135 項篩選式跑 Debug。依 [reverse.tsv](reverse.tsv) 的原文、暫改欄，每次只套一列，再執行 `swift test -j 4 --filter '類別/方法'`。要求指定名稱的 XCTest 確實失敗，編譯失敗及零測試都不算。每一列結束立即還原檔案。R06 把 `.failed` 從第一個 case 移到第二個 case，表中一列記錄這兩處。R07、R08 因沒有逾時事件觸發 `XCTFail("Missing timeout")`。兩輪各 10/10 命中，還原後各 135/135 通過。最終比對 486 份 Mac 檔案及兩台遠端各 340 份共用檔，來源與工作樹內容相同。

### OBS 本機錄影

在獨立副本依 [Media285 的設定](../Media285/README.md#mac-裝置驗證) 將 [LiveOBSRecordingCheck.swift](../Media285/LiveOBSRecordingCheck.swift) 加到 Tests/AIROOMNativeTests，執行 `swift build --build-tests -j 3`。確認沒有其他 OBS、直播、錄影及埠衝突，啟動 OBS 33.0.3，用暫時密碼與 4467 埠，提供 QA 路徑和環境變數，再執行 `AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck`。

兩次皆用合成回覆 `Cold Start QA277` 經 WorkbenchModel 啟動一般直播並控制 OBS。驗背景和字幕、兩次全部中止、工位與直播各取消一次、錄影各開始和停止一次。恢復原本的設定檔與場景後關閉本次程序。正式加密存檔雜湊未變。ffprobe 確認兩段分別為 5.250 秒和 5.184 秒，1920 × 1080 H.264、AAC，`ffmpeg -v error -xerror -i "$movie" -map 0 -f null -` 完整解碼成功。影片留本機。此項使用一般直播，AI 骨架回合是以可控替身另測。

## 累積檢查和 SOLID

對照 `06b37de` 至 #399 的既有紀錄、累積差異與本批逐檔差異。以下為程式檢查搭配上述回歸測試。個別不變量沒有逐一做破壞測試，實際反向驗證限表列十項。

| 不變量 | 本批檢查 |
|---|---|
| I1–I4 | ArchiveState 仍先通知，再改記憶體狀態，storageAvailable 的 didSet 仍清除 memoryOnly。儲存判斷與持久化方法未變。 |
| I5–I9、I15、候選 I22 | 工作站的等待確認、重查 canRestore、取消延遲草稿、還原前備份與採用順序未改。工作站和工位皆沿用同一協調器。驗證忙碌、OBS 收尾及等待確認的還原測試。 |
| I10–I13、I20、候選 I23 | 此批不改畫面與按鈕權限，會話送出、房間 ID 選取和失效處理仍由既有服務負責。LoungeSelection 的變更通知仍在 willSet。 |
| I14 | 架構測試通過，WorkbenchModel 上限維持 40 個函式、28 個實例 var、2 個 @Published。未新增 UI 相依。 |
| I16–I19、I21 | 此批不改憑證解讀、續接、專案移除、圓桌附件時序和 ZCode 轉交。核對既有測資與離線測試，未以線上帳號驗證。 |
| 候選 I24 | 先解除發言權再判斷取消。失敗終態會結束該回合，無完成回覆的兩種結果都結束輪播。既有 StopAll 測試和兩次實錄均驗證重複停止只有一組取消動作。 |

- **S**　由 WillChangeObservers 維護單一訂閱序列，回合結果由直播端判斷，測試啟動細節只在測試組裝。
- **O**　增加觀察者不用改共用狀態或取代另一個觀察者。
- **L**　正式 session 和直播替身使用相同四種回合結果，分別驗證終態與未完成時的處理。這批沒有更改協定外的回合傳送和計費。
- **I**　不再維護第二種回合等待 API。外部程式若實作 LiveAgentSession 要遷移，舊的單一槽也已移除。
- **D**　直播使用注入的 session、身體連線及舞台。Core 訂閱不依賴 Combine 或 SwiftUI。公開取消物件增加了要長期維護的介面，換得套件外呼叫端可控制各自的訂閱生命週期。

## 留待後續

- Mac 預設跳過 17 項，包含 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、真實 ZCode 4。Linux 的 9 項為其中的 Antigravity、工作樹沙箱、外部模型目錄、線上發行。這些需另開環境或外部服務，沿用基準，沒有新增跳過。
- 本批無新遠端 CI 或他人簽核。未做 Windows 全量、.NET 宿主、ReFS、真實模型、VTS、正式直播或正式安裝版替換。Windows 的結果只涵蓋共用 Swift 測試。
- **4B**　先在 App 直接觀察各 Store，確認獨立頁面都收到變更，再移除 WorkbenchModel 的屬性與合併轉送。盤點直接使用 WorkbenchModel 的 SwiftUI 觀察屬性有 13 個檔案共 26 處。需另查設定、更新、帳號、模型目錄及還原可用狀態，核對工位、茶歇室、圓桌、排程、專案、指揮室、直播和設定八頁的實機刷新。這次 OBS 錄影未涵蓋這八頁。
- **4C**　依平台拆分 Workstation.swift 的 LoginScript 和 AIROOMProcesses 的 ExecutableDiscovery，確認家目錄及環境變數的來源。Mac 保持既有操作，Linux 走可用路徑或明確拒絕，Windows 宿主留 #386。PR 5 再做兩個宿主的交付驗收及封存。
