# 規劃 18 第 4B 批　App 直接觀察 Store 與 X4

Codex 於 2026-12-20 驗證，基準為 #400 合併點 `be05708a1d749421674f2b2a35d9ce283404227f`。Refs #286。

[逐案結果](cases.tsv) · [反向驗證逐項清單](reverse.tsv) · [建置、實機與輸入核對](checks.txt) · [SwiftUI 視窗測試](StoreRefreshCheck.swift) · [Claude 的 X4](https://github.com/GangeWang/AI-Room-Native/pull/400#issuecomment-7879053660)

## 初審後的修正

[複審版驗證與重跑](review/README.md) 涵蓋 Swift 6.3.3 初始化器修正、圖片快取拆分、三個新增測試及 Y1–Y4。以下為初版 `48d6b3a` 的紀錄。OBS 收尾會立即觸發還原按鈕更新，這是 4B 帶來的刷新時機改善，還原資格仍由 Core 判斷。

## 變更與審查重點

- WorkbenchModel 移除資料轉接屬性和向整個工作台廣播子物件變更的程式。保留導覽用的 `focusedMember` 與 `settingsRequest`。架構預算從 40 個函式、28 個實例 var、2 個 @Published 收緊至 30、2、2。
- 視窗和選單各為一個 SwiftUI 根，經 `workbenchEnvironment` 取得同一組 Store。主選單命令直接觀察語言、更新、還原和活動狀態，選單圖示觀察活動。畫面直接讀取 ArchiveStore、AgentActivity、WorkbenchStatus、AccountQuotaStore 及各房間的 Store。頭像和立繪跟隨存檔，還原時清除快取。
- [WorkbenchStores.swift](../../../macos/Sources/AIROOMNative/WorkbenchStores.swift) 的 ServiceStore 在組裝時各接一次帳號、模型目錄及版本更新服務的既有回呼。AttentionSource 直接觀察存檔、帳號和專案裁決。WorkstationStore 觀察載入、待確認還原、提案和工作狀態，OBS 只在 `showInProgress` 改變時觸發。還原資格仍使用 Core 的 `WorkstationHost.canRestore`。
- 這次沒有更動 Core 正式程式、資料格式或訂閱公開 API。4C 處理平台分支。封存前再評估 #400 的取消 API 一致性和舊測試名對照，保留 #286 至第 5 批。

## X4 和反向驗證

[LiveShowEngineTests](../../../macos/Tests/AIROOMCoreTests/LiveShowEngineTests.swift) 新增 `testStoppingDuringBodyTurnDoesNotReportTimeout`。單人骨架場次選用「Fixture 乙」。讓測試 session 暫停在回合中，等拿到發言權後呼叫 `engine.stop()`。session 以 `.completionUnconfirmed` 恢復。核對發言權歸還、只有一個 240 秒等待、零已完成回合、沒有字幕和助理發言、沒有逾時回報、session 和 hub 關閉且直播只收尾一次。測試無須真的等待 240 秒。

在隔離副本只拿掉 `LiveBodyShow` 交還發言權和 switch 之間的停止檢查，保留迴圈開頭的檢查。Mac、Linux 和 Windows 都由新案例抓到 `turnTimedOut(name: "Fixture 乙", seconds: 240)`。恢復後三平台各 15/15 項 LiveShowEngineTests 通過。這驗證了 Claude 提醒的測試缺口。正式程式原有的停止檢查持續保留。

Mac 另對最終版執行 X4 和 B01–B07。逐項暫改測試副本中的一處，跑 `swift test -j 4 --filter '類別/方法'`，確認指定案例的斷言失敗，立即逐檔復原。結果 8/8 命中，前後各 47/47 通過。每一筆改動、斷言和還原見 [reverse.tsv](reverse.tsv)。47 項篩選式如下。

```bash
swift test -j 4 --filter 'WorkbenchSharedStateTests|WorkbenchHostBindingTests|MemberLifeStoreTests|LiveShowEngineTests|SharedStateBridgeTests|ArchitectureBudgetTests'
```

## Codex 實測

| 環境 | 結果 |
|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Swift 6.4 | 重新跑 #400，1,388 通過、17 跳過。4B 為 1,391 通過、17 跳過、0 失敗，既有 1,405 項逐名相同。 |
| 同一台 Mac | 獨立無畫面 325/325，Release 定向 243/243。架構、相依圖、SwiftPM 外部消費端及兩支 companion 的 Debug 和 Release、六組交握通過。 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1 | 全量 968 通過、9 跳過，0 失敗。相依圖與 Release Core 建置通過。 |
| Windows x86_64，NTFS，Swift 6.4.3，Git 2.55.0.windows.3 | 共用測試全部建置成功。定向 45/45 通過，含 X4。未跑 Windows 全量。 |

對照 [4A 逐案紀錄](../CoreCleanup286/cases.tsv)，無畫面、Linux 全量和 Windows 定向各增加 X4，舊結果不變。Mac 全量另增兩項，分別驗證工作及 OBS 收尾時的還原通知，以及三種服務只通知自己讀者。帳號使用直接觸發回呼，模型目錄使用假 runner，更新使用 dismiss。Mac 487 份套件檔逐一比對，兩台遠端各 340 份共用檔相同。鎖定檔未改。

第一輪定向測試編譯抓到 SuspendedWorkflowTests 三個圓桌案例仍讀舊屬性，改由 archiveStore 讀取後 241 項通過。新增兩項通知測試後再跑 28 項，最後重跑全量。案例表中的 `base` 為 Mac 合併版，`focus2` 與 `servicecheck` 是中間驗證，`verified/*`、`checked-linux-tests`、`checked-windows-host` 為本輪版本，`x4-remove` 及 `negative-*` 的失敗為刻意移除檢查。橫線是該批未選，跳過另記 skipped。

### 重跑

在 macos 目錄依序執行。兩台遠端在各自的臨時套件根目錄建置共用目標，使用同一份 Package.swift、Package.resolved、共用來源、套件、測試與腳本。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'Workbench|RecoveryTests|StateObservationTests|LiveShowEngineTests|LiveStoreTests|SharedStateBridgeTests|MemberLifeStoreTests|ArchitectureBudgetTests|DeskReplayTests|QuitConfirmationTests|DeskInputTests|EditorInteractionTests|CompositionShortcutTests|LegacyDiscussionDraftTests|SuspendedWorkflowTests|ProjectStoresTests|ServiceStoreTests|StoreObservationTests'
for mode in debug release; do
  bash Scripts/test-swiftpm-consumers.sh "$mode"
  bash Scripts/test-companions.sh "$mode"
done
python3 ../docs/verification/Execution285/companions.py debug release
```

Linux 執行 `python3 Scripts/check-core-graph.py`、`swift test -j 5`、`swift build -j 5 -c release --target AIROOMCore`。Windows 使用 PowerShell。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift build --build-tests -j 8
swift test --skip-build --filter "WorkstationHostTests|DeskReplayTests|ActivityStateTests|StateObservationTests|LiveShowEngineTests|QuotaAndStateTests"
```

三平台 X4 單獨執行 `swift test -j 5 --filter LiveShowEngineTests/testStoppingDuringBodyTurnDoesNotReportTimeout`。還原後以 `swift test -j 5 --filter LiveShowEngineTests` 比對整組。

## Mac 實機視窗與 OBS

使用登入中的 Mac 測試工作階段，直接在 NSWindow 裝載正式 SwiftUI 畫面。每一頁維持同一個 NSHostingView，透過偏好設定由繁中改為英文，等待 550 毫秒並擷取前後畫面。檢查語言、視窗尺寸、掛載物件相同、圖像有變、導覽未發通知。逐張看過最終候選的 32 張圖，再以相同資料及視窗大小對照合併版。測試副本使用暫存存檔與合成成員資料，未換裝 /Applications。

| 頁面 | 實際目視核對 |
|---|---|
| 工位 | Claude 的 QA-4B 訊息保留，工位標題、模型選項和送出按鈕改變語言。 |
| 茶歇室 | QA Lounge 話題及兩位成員保留，會議、手舉、歡迎文字與送出按鈕更新。 |
| 圓桌 | 圓桌標題、新議題和空白說明更新。 |
| 排程 | 新增排程、種類、觸發和暫停標示更新。 |
| 專案 | 新專案和空白專案說明更新。 |
| 指揮室 | 新指揮室和交給指揮官的說明更新。 |
| 直播 | 未開播時的主題、節奏、啟動和主持人插話區更新。 |
| 設定 | 稱呼 QA 保留，介面語言、頁籤和 CLI 區更新。 |

另驗成員、用量與額度、待辦、更新面板、選單內容與首頁。切換 Claude 的忙碌旗標，選單從 Idle 變 Working，Stop All 啟用，首頁工作數從 0 到 1。復原後變更 `settingsRequest` 一次，確認首頁進入設定。選單以 StudioMenuBar 視圖裝載，沒有點擊系統狀態列或送出鍵盤事件。

初次驗八頁及首頁。第二次加入其他面板時測試視窗隨短面板縮小，後面的首頁截圖被裁切。最終版將每個測試頁固定在 1090 × 720。與 #400 相比 29/32 組 PNG 完全一致。工位中英文圖各差 134 像素，限時間區域。忙碌首頁差 99 像素，位置與狀態點、工作計數動畫相符。兩版截圖的側欄文字皆偏暗，無法僅憑這些視窗快取斷定正式 App 也有相同顯示問題。像素變化僅供檢視，語意以畫面和狀態斷言共同核對。

於乾淨的測試副本從 repo 根目錄重跑畫面測試。使用下方指令會顯示測試視窗，32 張截圖保留在本機臨時目錄。

```bash
cp docs/verification/WorkbenchStores286/StoreRefreshCheck.swift macos/Tests/AIROOMNativeTests/
cd macos
export AIROOM_VIEW_QA="$(mktemp -d)"
swift test -j 5 --filter StoreRefreshCheck
```

OBS 33.0.3 使用另一個副本。依 [Media285 隔離設定](../Media285/README.md#mac-裝置驗證) 在 macos/Tests/AIROOMNativeTests 加入 [LiveOBSRecordingCheck.swift](../Media285/LiveOBSRecordingCheck.swift)，在 macos 執行 `swift build --build-tests -j 3`。確認無既有 OBS 作業後，以 4467 埠和臨時密碼啟動 OBS，設定專用 QA 環境變數。執行 `AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck`。

合成回覆 Cold Start QA277 經 AI Room 啟停錄影，字幕與背景更新。呼叫兩次全部中止，工位和直播工作各取消一次。ffprobe 確認 1920 × 1080 H.264、AAC、5.205 秒，`ffmpeg -v error -xerror -i "$movie" -map 0 -f null -` 完整解碼成功。確認無推流，原設定、場景與正式存檔雜湊未變，僅關閉本次開的 OBS。影片與截圖只留本機。實錄走一般直播，X4 使用骨架回合替身。

## 累積自查及限制

對照 `06b37de` 到 #400 的紀錄、累積差異與 4B 逐檔變更。以下為程式審查和回歸測試結論。反向驗證僅涵蓋表列項目。

- **I1–I4、I10–I13**　ArchiveStore、設定輸入、按鈕與待確認遮罩讀同一份狀態。繼續使用原本的編輯與持久化判斷。未增加寫入入口。
- **I5–I9、I15、候選 I22**　載入和還原仍由原 host 判斷。檢查還原中重入、提案、工作、OBS 收尾、還原前草稿，以及兩位成員的備份與重載。新訂閱不介入還原流程。
- **I14**　架構預算測試與 AGENTS.md 同步收緊。Core 正式目標沒有新增相依，沒有引入 UI 框架。
- **I16–I21、候選 I23**　憑證、續接、專案刪除、圓桌附件、茶歇室派送、ZCode 及房間 ID 的正式處理路徑不變，核對既有離線結果。
- **候選 I24**　檢查正常逾時與停止後未確認的區別，另驗重複停止、直播收尾及取消。移除停止判斷時的誤報已能由 X4 抓出。

**SOLID**　S 將顯示更新交給擁有資料的 Store，工作台負責組裝與導覽。O 共用 ServiceStore 接三個既有服務，新增觀察者無須再覆寫服務回呼。L 以正式組裝及替身核對 OBS、直播和成員更新的可觀察順序。I 區分導覽、服務和還原狀態，不再轉送所有子物件通知。D 將 OBSController 注入工作台指定初始化入口，正式組裝使用原控制器，測試可傳入 TestOBS。代價是每個獨立 SwiftUI 根都必須提供它需要的環境物件，現由共用入口設定。

Mac 沿用 17 項跳過，Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、真實 ZCode 4。Linux 沿用其中的 Antigravity、工作樹沙箱、外部模型目錄和線上發行，共 9 項。這些需另行啟用外部服務或特定環境。未跑真實模型、VTS、公開直播、Windows 全量、.NET 及 ReFS。未做全機滑鼠鍵盤操作或正式安裝版換版。這份紀錄只列 Codex 實測，不包含 4B 的遠端 CI 或他人複審。
