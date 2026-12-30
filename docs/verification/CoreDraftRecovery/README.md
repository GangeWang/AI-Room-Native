# 工位草稿與中斷回覆驗收

［驗證 Codex 2026-12-30 20:18 +08:00］我在 [main 522c9fe6](https://github.com/GangeWang/AI-Room-Native/commit/522c9fe646056619213a3f8d98d1ec177d9da18c) 上驗證 [0eec4c75](https://github.com/GangeWang/AI-Room-Native/commit/0eec4c75ffd65d147426159b92efafa17f06769d)。[20 個程式與測試檔案的雜湊](inputs.tsv)對應這次送審內容。文件以外的 CI 識別碼為 `bd53b6eb5adccc753df347c79c2516762cd45301`。

## #493　備份要帶走畫面已接受的修改

- [工位測試](../../../cli/Tests/AIROOMHostTests/DeskBackupTests.swift)先讓 Host 顯示「目的端原稿 💾」，再清空文字。攔住 800 毫秒的計時器，在兩個時間點各自呼叫 `settings.backUp` 或 `settings.export`。新資料夾還原及匯入後都讀到這次的值，來源仍是「第一行甲 😸」加換行與「沒送出的 café」。
- [Core 測試](../../../core/Tests/AIROOMCoreTests/ManualBackupDraftTests.swift)確認有待存文字時只覆蓋相關草稿和附件。保留磁碟較新的標題、排序與其他話題。已從磁碟移除的話題另存為封存，不搶目前工位。也驗過尚無主檔、舊存檔遷移、無編輯時逐位元組備份、壞主檔及缺附件拒絕覆寫、補回附件重試。
- 本機存檔失敗時，仍可將可讀的完整記憶體版本連同後續清空及附件匯出至可寫目的地。目的地拒寫就報錯。備份成功不清除未存檔警告，真正存檔成功才清除。測試用注入的寫入失敗及不可寫條件，沒有刻意填滿磁碟。
- 自審另抓到一條既有路徑。計時器已把草稿存進記憶體、清空待存清單，磁碟寫入卻失敗。恢復可寫後直接還原，安全備份原本讀到 `["old", "erase"]`。若第二位成員又清空草稿再匯入，原本讀到 `["old", ""]`。這兩種情況在 main 都能重現。修正後依序為 `["unsaved", "erase"]` 及 `["unsaved", ""]`。只在記憶體編輯的內容仍不寫入，等待確認時仍以已凍結的資料為準。
- 採用 Claude 交接提到的本機寫入失敗案例。直接取得快照能保留最新磁碟欄位，也不會為了製作副本而取消自動存檔。上次存檔失敗時則優先保留本次未能存下的整份記憶體版本。可攜檔含附件位元組，本機備份沿用既有材料參照。

## #482　把沒寫完的回覆留給使用者核對

重新啟動、備份還原、可攜匯入及 0.7.0 舊檔重播均確認進行中的助理回覆改為中斷，連封存話題也涵蓋。只改狀態，原文、草稿、附件與原有識別碼保留。標準執行中提示改顯示雙語中斷說明，有半段文字就顯示原文及標記。已完成而恰巧與提示同文時保留原文。進行中的請求不因一般畫面更新被中止。

[下一次請求及記憶測試](../../../core/Tests/AIROOMCoreTests/DeskEngineTests.swift)對照 `KEEP-OWNER`、`KEEP-LEGACY`、`KEEP-ANSWER` 和 `DROP-HALF`、`DROP-ERROR`、`DROP-RUNNING`。新提問、續談失敗備援及記憶提議都只保留前三者。最後一筆是未確認回覆時，即使 session ID 與訊息 ID 相符也不續談。只有半段回覆時不能提議記憶。Mac 與 Linux 採用 Windows 已有的歷史過濾及復原規則，既有缺少 delivery 的舊訊息維持相容。儲存格式和公開函式簽名不變。

## 實際操作

| 平台 | 案例與結果 |
|---|---|
| macOS 27.3 (26C62) arm64，Apple Swift 6.4 | [正式輸入框測試](../../../macos/Tests/AIROOMNativeTests/DraftPersistenceTests.swift)掛載 ChatView，用 NSTextView 輸入含換行及表情的草稿、全選刪除。在原計時器仍有效時讀回兩種備份，再等計時器自行存檔。另用[視窗案例](mac/BatchOneWindowTests.swift)渲染 900 × 860 中英文工位，我逐張確認半段文字、提示、草稿和續談狀態。這是 AppKit 元件及 SwiftUI 視窗測試，沒有用硬體鍵盤。 |
| Windows 11 x64，Swift 6.4.4，.NET SDK 10.0.405，NTFS | [複驗程式](windows/Probe.cs)啟動真實 HostClient 及當次 Debug airoom-host.exe。來源與接收端用獨立的受保護測試資料夾。改字與清空後各自立即匯出、再隔 2,200 毫秒匯出，分次匯入全新資料夾並重開。另做立即本機備份、還原、安全備份再還原及重開。核對 UUID、附件 ID 與原始位元組、最後文字、中斷原文、續談及記憶狀態。[最終版計時及結果](windows/result.txt)列出從呼叫 desk.draft 到確認與操作完成的毫秒數。改字、清空後的立即匯出分別在 111、106 毫秒完成，即時備份為 59、46 毫秒。四項都早於 800 毫秒。沒有操作前景 WinUI 選檔視窗。 |
| Linux x86_64，Swift 6.4.3 | 在另一台實機建置、執行 Swift 套件、重播及獨立無畫面測試。用 file 及 readelf 驗 ELF 連結，檢查排除 Apple UI、音訊及影像框架。 |
| OBS Studio 33.0.3 | [實錄程式](mac/LiveOBSRecordingCheck.swift)讓 AI Room 在專用場景開始本機錄影，確認字幕、注入 997 Hz 測試音、全部中止，核對工位與直播工作取消以及錄影停止。[ffprobe 與解碼](obsSignalDrafts-measurement.json)確認 H.264 1920 × 1080、AAC 48 kHz 雙聲道、5.317 秒、318 幀，訊號 997.06 Hz。先前版本另錄 5.184 秒。關閉本次啟動的 OBS，[12 份設定雜湊均還原](obsSignalDrafts-restoration.txt)。不對外推流，影片留在本機。 |

## 全量和對照

| 最終全量 | 通過 | 跳過 | 失敗 | 較 #519 新增 |
|---|---:|---:|---:|---:|
| macOS | 2,457 | 17 | 0 | 22 |
| Linux，單獨執行 | 1,900 | 9 | 0 | 21 |
| Windows | 3,068 | 9 | 0 | 17 |
| 合計 | **7,425** | **35** | **0** | **60** |

[套件計數](suites.tsv)涵蓋三平台根套件、AIROOMFiles、AIROOMCrypto，以及 Windows Client、檢查器及舊版離線測試。與 [#519 首次清單](../CoreProjects474/cases.tsv)及[複驗增補](../CoreProjects474/review/added.tsv)對照，原來 7,400 筆的通過或跳過狀態全數維持。[三個 Windows 測試改名](windows-rename.tsv)後在三平台共用，[各組對照](compared.tsv)列出依名稱及結果排序的雜湊。[本次新增的執行項目](added.tsv)按平台逐項列出。

- **Windows [#522](https://github.com/GangeWang/AI-Room-Native/issues/522)**　Windows 首輪 .NET Client 174 過、6 敗。五個模擬 Host 等待超過五秒，另一個模擬 VTS 連線被重設。本輪未改 Windows 程式或逾時，修正版重跑全部 180 項通過。兩輪原因待查，另列 #522。 [六筆測試名稱、前後時間與結果](client-rechecks.tsv)。同機觀察到高負載，因果未確認。
- **Linux #496**　Linux 在同機另有建置或驗證時兩次全量各只失敗 #496。main 全量同樣只失敗該例。單跑各 20 次，main 重現 1 次、候選版重現 3 次。候選版整組 13 項皆過，其他工作結束後不改程式再跑全量通過。 [重跑明細](linux-496.tsv)與[原單的同機比較](https://github.com/GangeWang/AI-Room-Native/issues/496#issuecomment-8219716924)。在同一台機器有其他編譯或驗證時，兩版原有的 1,839 個 Linux 根套件測試結果按名稱逐一對照相符。沒有改變茶歇室停用條件或測試。樣本不足以判定發生率有沒有變化。
- [跳過的 35 項](skips.tsv)與 #519 相同，涉及真實 CLI、模型、雙 VTS 或查詢發版紀錄。舊 .NET 測試另在探索前排除 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests` 三個外部服務類別，未計入通過或跳過。沒有消耗外部模型額度、修改正式資料或安裝測試版。
- [Mac 及 Linux 額外檢查](checks.tsv)包含依賴、鎖檔、架構、舊檔重播、檔案與媒體、獨立套件及 Release。Mac 無畫面 727 項、Linux 724 項，另跑 Linux 29 項重播。單獨重跑與補充操作未重複計入上表。[Mac 編譯警告](mac-warnings.tsv)與 main 同位置同訊息，本輪修改的檔案沒有新增警告。
- [Windows 分組](windows-groups.tsv)按探索結果核對聯集和交集，所有項目恰執行一次。[四核心紀錄](affinity.tsv)含子程序抽樣數。10 個工作共核對 3,711 筆子程序紀錄。在同一組四個實體核心內啟動工作，Windows Job Object 使用遮罩 255，執行緒 0–7 對應 0/1、2/3、4/5、6/7 四對。Swift、.NET 及封裝平行度不超過 4。用[本機封裝](package.json)比對 611 個檔案的 ZIP 與解壓內容、授權及 Host 啟動，再以[四份舊資料](migration.json)檢查搬遷、重試與原檔。封裝只用於驗證。
- [回歸紀錄](regressions.tsv)區分原始 main、初版和安全備份補強前。原程式配首批 30 項測試時 17 項失敗，原版另只套用最終 13 項草稿測試時 9 項失敗，兩組有重疊。初版也抓到 Host 仍用 session ID 判斷續談。所有曾失敗的項目在[最後一次 119 項指定測試](focus.tsv)通過。
- [逐項反向驗證](review-reverse.tsv)列出每次更動、目標測試、預期錯誤原因、實際斷言、還原及日誌雜湊。[整組對照](reverse-controls.tsv)保留未修改、未啟用及還原結果。每平台 22 個改動，涵蓋 16 個不同測試。只認指定測試實際失敗，編譯失敗或零測試都不計。Mac 和 Linux 每次只改一處並還原原始位元組，逐次重跑，再整組重跑。Mac 也另跑相同的條件版，22 次都攔下，未額外計數。Windows 在隔離目錄編譯同一份條件版，先不啟用，再逐一只啟用一個，最後還原所有檔並重新編譯。R08、R22 共用一處條件。這些條件未進入產品。

## 重跑方式

1. 在獨立副本從根目錄執行下列命令。Mac 使用 6 個工作，Linux 使用 5 個。Windows 的限核及分組另列。手動重現原問題時在 `522c9fe6` 只放入本次 `ManualBackupDraftTests.swift`，以 `--filter ManualBackupDraftTests` 跑測試。另可用 [focus.tsv](focus.tsv) 選取指定案例。

```sh
swift test list -j 6
swift test --skip-build -j 6
swift test --package-path core/Packages/AIROOMFiles -j 5
swift test --package-path core/Packages/AIROOMCrypto -j 4
swift build -c release --target AIROOMCore -j 6
python3 core/Scripts/check-core-graph.py
for part in workspace material execution media; do bash "core/Scripts/test-$part.sh"; done
```

2. Mac 另跑 `bash core/Scripts/test-headless.sh`、`bash macos/Scripts/test-companions.sh`、`bash core/Scripts/test-swiftpm-consumers.sh` 及其 `release` 參數，並執行 `swift build -c release --product AIROOMNative -j 6`。Linux 用[與 #519 相同的 ELF 版本](../CoreProjects474/linux-headless.sh)執行測試。兩平台都用 `core/Scripts/check-replay-cases.sh` 核對測試探索。
3. 視窗與 OBS 案例限測試副本，將 [mac](mac) 的 Swift 檔複製到 `macos/Tests/AIROOMNativeTests`。將 `QA_WINDOW_OUT` 設為空的暫存資料夾，再執行 `swift test --filter BatchOneWindowTests`。OBS 依 [Media285](../Media285) 準備獨立 QA 設定檔、場景與暫存 WebSocket 連線。另把 `AIROOM_OBS_TEST_WAV` 指到 800 毫秒、997 Hz 的本機測試音檔。確認沒有其他錄影、推流或播放後執行 `swift test --filter LiveOBSRecordingCheck`，結束後核對還原。
4. Windows 先依當台主機的實體核心與 SMT 配對綁定整個程序樹，再跑 `windows/Scripts/test_checker.py` 和 `windows/Scripts/test_windows.py --base fb6e65e7d70e119b3038f528bb0620f41a1fc008 --scratch <建置目錄> --logs <紀錄目錄> --offline`。本輪使用獨立的既有 checkout 疊上 76 個核對過雜湊的檔案，舊基準僅用於檢查允許跳過的項目。本次建置和執行測試的啟動器把 Swift 工作數限制到 `-j 4`，.NET 設 `DOTNET_PROCESSOR_COUNT=4` 和 `-maxcpucount:4`，關閉共用編譯和節點重用。根套件按分組表的篩選式跑 `swift test --skip-build -j 4 --filter`，WindowsFileTreeTests 使用同卷 TEMP，其餘用跨卷 TEMP。執行 [#519 的舊版測試和封裝步驟](../CoreProjects474/README.md#重跑)時也把 `-Jobs` 限為 4。
5. 在 Windows 使用本輪的 `src` 工作目錄，將 [windows](windows) 下的 `Probe.cs` 和 `Probe.csproj` 複製到 `src` 同層空目錄。該測試會核對本機的四核心遮罩 255。在同一個受限工作內用 `dotnet build Probe.csproj -maxcpucount:4 -p:UseSharedCompilation=false -nodeReuse:false`，再以 `dotnet bin/Debug/net10.0-windows/Probe.dll <airoom-host.exe絕對路徑>` 執行。用空白的測試 TEMP 與 Swift 6.4.4 執行階段，程式會自行建立、移除專用資料夾。
6. 在可捨棄的副本依反向表替換唯一的 `original` 片段，以換行符號展開 `\n`。只跑 `swift test --filter '測試類別/方法$'`，要求對應斷言失敗，再還原重跑。Windows 可用表內條件版本，在 RoomEntryPresentation 加入測試用 `import Foundation`，一次只設定一個 `AIROOM_B2_CHECK`（R01 至 R22）。每輪確認程式檔的 SHA-256 已還原，勿在產品內保留條件。

## 自審與分工

`ChatDraftBook` 持有輸入與排程，`BackupCenter` 決定取得哪份草稿，`BackupDrafts` 合併資料，`LocalStateStore` 處理磁碟與材料鎖。舊檔遷移沿用已取得的鎖。`StateRecovery` 負責收尾，顯示層只決定文案和控制項，沒有增加 UI 對存檔細節的依賴。測試替身沿用既有注入點，無新增 UI 框架依賴或公開協定。

本紀錄只計入 Codex 本輪執行。Claude 的本機交接提供先前調查和建議，Windows 換核端的獨立複驗、Claude 審查及 GitHub CI 分開記錄。#496、#520、#521、#522 保持開放。
