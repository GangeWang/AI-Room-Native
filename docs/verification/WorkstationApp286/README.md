# 規劃 18 第 3b 批　Mac 使用 WorkstationHost

Codex 於 2026-12-20 在本機驗證。基準為已合併的 PR #398（3a）`2569c36b81822e3b3bd9fa985e6856f0faf5b67c`。此處只記錄 3b 實作及實測，不代簽後續總驗收。

[逐名結果](cases.tsv) · [反向驗證](reverse.tsv) · [編譯、連結及 OBS 紀錄](checks.txt) · [Core 公開入口](../WorkstationHost.md)

## 改動和先後順序

[WorkbenchModel](../../../macos/Sources/AIROOMNative/WorkbenchModel.swift) 把畫面已持有的 ArchiveState、ActivityState 和 ArchiveStore 輸入草稿交給 [WorkstationHost](../../../macos/Sources/AIROOMCore/WorkstationHost.swift)。公開無畫面建構式及 Mac 的套件內建構式進入同一段組裝和載入流程。各 Store 綁定同一批工作物件。單獨建立 Store 的測試便利入口移到 [StoreFixtures.swift](../../../macos/Tests/AIROOMNativeTests/StoreFixtures.swift)。

| 時點 | 與 3a 的 Mac 行為對照 |
|---|---|
| 載入 | 單次背景讀取。成功才接受資料，失敗先停寫再顯示原訊息。補齊空房間、選第一間茶歇室、標記未完成的工作、復原指揮室、準備可寫的工作目錄、載入草稿及中斷回合，最後按原條件保存。 |
| 背景工作 | 允許背景工作且可儲存才啟動排程。每次先處理專案額度，再跑排程。開窗時 Mac 先檢查更新，Core 再做每日開場。允許背景工作時，即使解密失敗，仍依序更新模型目錄、安裝呼叫觀察者、探測帳號。最後標記載入完成。 |
| 還原 | 共用 BackupCenter 檢查忙碌、OBS 收尾及記憶提案。保留尚未儲存的草稿及附件作為安全副本。成功後重載指揮室、準備工作目錄、重選茶歇室。Mac 依序清掉茶歇編輯、舊專案草稿、成員編輯狀態、圓桌與專案選取、圖片快取，讓舊工位輸入目標失效。Core 再載入工位、保存，按原條件啟動背景工作。未驗證的副本仍須確認，可取消並在記憶體工作。 |
| 全部中止 | Core 保留工位、茶歇室（含圖片）、圓桌、舊專案、新專案、直播的順序。逐一重查是否執行中。最後即使工作站閒置也要收尾指揮室和待存項目。結束提醒由 host.quitReason 判斷。 |
| 呈現 | [WorkbenchPresentation](../../../macos/Sources/AIROOMNative/WorkbenchPresentation.swift) 依當下的語言處理狀態、進度及通知。指揮室升級選取專案，茶歇室與排程共用目前話題。直播及排練共用延遲建立的舞台與同一個 OBS 導播，保留原 App 尋找 airoom-body 的路徑邏輯。 |

## 回歸和修正

初版全量唯一失敗是 `MemberLifeStoreTests.testProposalDeduplicatesWaitsForApprovalAndBlocksRestoreWhileRunning`。原本由 App 的 @Published 發送變更前通知。改用 host.canRestore 後，通知發生時 Core 已經修改提案集合，第一筆讀到 false，最後讀到 true，與舊行為相反。

修正後由 MemberLifeEngine 在 willSet 通知工作站，didSet 再向成員畫面提供新集合。移除 WorkbenchModel 對同一事件的第二次轉送。原有測試及斷言未改，36 項專測通過。反向 R11 抽掉這個通知，同一案例再度失敗。完整重跑通過。

本輪新增 [6 項 Mac 接線測試](../../../macos/Tests/AIROOMNativeTests/WorkbenchHostBindingTests.swift)，驗證房間和工位是否共用物件、排程跟隨目前話題、還原換代順序、升級專案和進度清除、通知與狀態的去向，以及回呼仍在時工作站與畫面能否釋放。

## 實測

| 環境 | 結果 |
|---|---|
| Mac arm64，macOS 27.3（26C62），Apple Swift 6.4 | 合併基準 1,379 通過、17 跳過。初版 1,384 通過、17 跳過、1 失敗。最終版 1,385 通過、17 跳過、0 失敗。原本 1,396 個名稱與結果逐一相同。 |
| 同一台 Mac | 無畫面 322/322、Release 專項 208/208。相依圖、架構預算、SwiftPM 外部客戶端及兩支 CLI 的 Debug 和 Release、六組本機交握通過。 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1 | 原生全量 965 通過、9 跳過、0 失敗。相依圖及 Release Core 建置通過。 |
| Windows 11 x86_64，NTFS，Swift 6.4.3，Git 2.55.0.windows.3 | 建置共用測試目標。WorkstationHostTests 12/12、DeskReplayTests 5/5。只重跑這兩組，未驗 Windows 換核。 |

Mac 基準與最終版分開建置，另用獨立副本執行反向驗證和 OBS。最終 486 個 macos 檔案逐檔比對，OBS 副本另加一個測試入口。兩台非 Mac 主機收到相同的 340 個共用來源、測試、腳本和鎖定檔。先用空白目錄建置初版，再傳送修正版並重跑。Package.resolved 保持相同。

`cases.tsv` 以測試名稱為單位，`base` 是 3a，`final/mac` 是第一次全量，`verified/mac` 是修正後的最終全量。非 Mac 的 `host-*` 是初版，`checked-*` 是修正版。`rev/start` 和 `rev/restored` 是反向操作前後的同一批。各批有重複案例，請勿加總，短橫線代表該批未跑。

## 重跑方式

從儲存庫的 macos 目錄執行。Mac 基準及候選都先跑全量，其他步驟用候選版。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
focus='WorkbenchHostBindingTests|WorkbenchSharedStateTests|WorkbenchStopAllTests|WorkbenchCLIInjectionTests|WorkbenchSettingsTests|WorkstationHostTests|DeskReplayTests|ArchitectureBudgetTests|SharedStateBridgeTests|RecoveryTests|RoomPresentationTests|ProjectOutputCompatibilityTests|MemberPresentationTests|BackupPresentationTests|LiveOutputCompatibilityTests|LiveStoreTests|CommandRoomStoreTests|EditorInteractionTests|MemberLifeStoreTests|SmallEngineTests'
swift test -j 6 -c release --filter "$focus"
for cfg in debug release; do
    bash Scripts/test-swiftpm-consumers.sh "$cfg"
    bash Scripts/test-companions.sh "$cfg"
done
python3 ../docs/verification/Execution285/companions.py debug release
git diff --exit-code -- Package.resolved
```

Mac 反向操作在隔離副本先執行 `swift test -j 4 --filter "$focus"`，依 [reverse.tsv](reverse.tsv) 每次只修改一處，執行 `swift test -j 5 --filter '類別/方法'`。須指定的測試出現斷言失敗才算命中，單純編譯失敗不計。逐項回復後再做下一項，最後比對檔案 SHA-256 及重跑全組。15 次都命中，還原後 208/208。表內的 `\n` 表示換行。

Linux 原生環境執行以下命令。

```sh
python3 Scripts/check-core-graph.py
swift test -j 5
swift build -j 5 -c release --target AIROOMCore
```

Windows 原生工具鏈在 PowerShell 執行以下命令。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift build --build-tests -j 8
swift test --skip-build --filter "WorkstationHostTests|DeskReplayTests"
```

## OBS 本機錄影

使用 [LiveOBSRecordingCheck.swift](../Media285/LiveOBSRecordingCheck.swift) 和[既有隔離設定](../Media285/README.md#mac-裝置驗證)。在空白副本將測試檔放到 macos/Tests/AIROOMNativeTests/，從 macos 執行 `swift build --build-tests -j 3`。確認沒有既有錄影及推流，啟動 OBS 33.0.3，以暫時密碼及本機 4467 埠連線。提供原驗收使用的四個專用環境變數後執行 `AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck`。

用合成回覆 Cold Start QA277 經 WorkbenchModel 啟動和中止。舞台背景與字幕更新，工位和直播工作各取消一次，兩次全部中止只產生一次錄影開始和一次停止。無對外推流。ffprobe 確認 H.264 1920 × 1080、AAC、5.250 秒。`ffmpeg -v error -xerror -i "$movie" -map 0 -f null -` 完整解碼成功。切回原設定和場景集合後關閉本輪 OBS，原加密存檔雜湊未變。影片留本機，摘要見 checks.txt。

## 自查和範圍

- SRP、DIP。Core 管理房間及生命週期。App 才處理舞台實作和畫面狀態。正式房間建構不依賴 SwiftUI，原本單獨建立 Store 的測試替身保留在測試目標。
- OCP、ISP、LSP。沿用既有引擎、取消、通知和注入介面。只加套件內需要的回呼，既有公開建構方式保留。選擇以同一份選取狀態及弱參照輸出配接，代價是仍要維護畫面轉送與呈現順序。
- WorkbenchModel 的函式上限由 42 降至 40，@Published 由 3 降至 2，實例 var 保持 28。比較 #398，沒有新增持久化欄位、檔案格式或寫入入口，A 段 1,508 筆測試結果相同，5 份固定測資的 SHA-256 亦相同。編譯仍見既有的未用回傳值等警告。
- 17 項預設跳過為 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、真實 ZCode 4。Linux 的 9 項是其中的 Antigravity、工作樹沙箱、外部模型目錄和線上發行。
- 本文僅列 Codex 本機與兩台實機的測試，沒有新的 GitHub Actions 或他人簽核。未換裝正式 App，未跑真實模型、VTS 實例、公開直播、Windows 全量或 .NET 端。畫面轉接屬性、平台分支及逐頁人工操作屬第 4 批，最終封存屬第 5 批。
