# #421 複審修正與驗證

Codex，2026-12-22，台灣時間。基底為 [fd02d83](https://github.com/GangeWang/AI-Room-Native/commit/fd02d834457e8e79cb86a5989fdd51af40397012)，受測程式為 [16cdf21](https://github.com/GangeWang/AI-Room-Native/commit/16cdf21047d21a87ac3b0d56d5fdfffa3f5b88ce)，`macos` tree 為 `726c707b088af5676ed59f6141bc79ab32b6f572`。封裝版 0.6.0（1059）。本頁是 Codex 本輪實測，Claude 的前輪資料見[原紀錄](README.md)。

## 修正與取捨

1. **P1，場景不明時可能啟動錯誤畫面**。在 main 60b3968 和 fd02d83 讓音源查詢與切場景逾時、下一步狀態查詢才恢復，兩版都會呼叫錄影與推流的 Start。新版遇到明確拒絕會停止開場輸出。逾時則依 [obs-websocket 的 GetCurrentProgramScene](https://github.com/obsproject/obs-websocket/blob/master/docs/generated/protocol.json) 回讀 `currentProgramSceneName`，同一條連線確認是指定節目場景後才補刷音源。每個未啟動的輸出都在啟動前重新確認。預覽場景、欄位遺失、查詢失敗、其他場景都不能放行。第一項開始後若操作者換場，第二項不會開始。已經開啟的輸出照原有歸屬管理。
2. **P2，停止後仍補查**。於切場景請求暫停時停止，之後才送回成功回覆。舊版對第二次查詢加 350 ms 延遲，兩輪均約 355 ms 才完成收尾。新版沒有查第二次，同一個模擬約 5 ms 結束。同步通知在顯示開播、顯示等待輸出時呼叫停止也能攔住未發送的 Start。已送出但晚回覆的 Start 仍由收播流程追蹤。
3. **P2，新連線繼承舊開場**。在 Core API 上模擬原連線收到延遲回覆前換成第二條連線。修前觀察到第二條連線收到錄影請求。修後從連線開始、切場、音源補刷、輸出狀態查詢、最後讀回場景到各次啟動都使用同一個連線 ID。Mac 在直播期間會停用手動重連，這是 Core 路徑的驗證。
4. **P3，上一場警告留到下一場**。前場逾時後，下一場停用 OBS 會清除過期警告。另以同一連線延後上一場字幕錯誤，確認不會污染下一場。先前尚待確認的錄影或推流停止狀態仍會阻擋新開場，提醒保留。

OBS 場景查詢與啟動是分開的請求。不能保證其他控制器在最後一次查詢和啟動之間不會改動 OBS。為縮短這段時間，程式在狀態查詢後才做最後確認，沒有在查詢失敗時強制切回場景。每個待啟動的輸出多一次查詢，首句仍只等原有的十秒上限。實測預設上限約 10.079 秒。

## 測試與證據

[逐案清單](cases1059.tsv)含 1,531 個不同測試名。橫線代表沒有在該目標執行。定向欄位是重跑結果，不加到全量。

| 目標 | 通過 | 失敗 | 跳過 | 定向通過 |
|---|---:|---:|---:|---:|
| macOS 27.3 arm64，Apple Swift 6.4，Xcode 27.0 | 1,510 | 0 | 17 | 129 |
| Mac 獨立無畫面 | 376 | 0 | 0 | — |
| Linux x86_64，Swift 6.4.3 | 1,045 | 0 | 9 | 69 |
| Windows x64 NTFS，Swift 6.4.3 | 888 | 75 | 76 | 69 |

- 對照 Claude 上一輪公布的總數，三個完整目標各多 14 項通過，無畫面數量相同。另逐名比對 [1050 既有清單](../BPreflightFive/cases1050.tsv)，沒有原案缺少或狀態改變。Windows 全量退出碼 1，75 個失敗仍屬 #386（66）、#387（1）、#388（6）、#389（2）。
- 三端各有 9 個需要額外啟用的 CLI 或連外案例。Mac 另有 3 個指揮與工作室、4 個 ZCode 和 1 個雙 VTS 案例，Windows 另有 67 個依賴固定 Unix Git 路徑的案例。未測真實對外推流、線上模型、雙 VTS、Windows UI 或 ReFS。
- 兩台遠端透過 SSH 在新目錄建置，傳輸封包核對摘要，本機 354 個傳輸項目各自比對來源。Linux release Core、Linux 和 Mac 目標相依圖與重播清單均通過。SwiftPM debug 和 release 外部引用通過，Package.resolved 未變。CI 請以 PR 當前的檢查為準。
- 靜態複查涵蓋程式責任分工、連線與輸出歸屬和失敗分支。Core 沿用 OBSControlClient，可注入替身。Mac 端負責警告文字。OBSWarning 新增 `sceneUnconfirmed`，完整列舉的外部呼叫端需補這一例。OBSShowDirector 664 行，新增測試檔 339 行。架構預算測試通過，沒有改動 WorkbenchModel 或存檔格式。

### 本機錄影

使用 `macos/Scripts/package-app.sh` 封裝及檢查簽章，暫裝正式路徑。Computer Use 在安裝版點選直播間及開始直播，合成兩位成員、40 ms 本機回覆、內建語音、3 輪、每輪間隔 4 秒，主題 QA236。OBS Studio 33.0.3 先開，隔離 QA 設定的 `AI Room 聲音` 指向 `dev.airoom.native`。

- 每次先選空白測試場景 `Scene`。額外的隔離測試工具讓切場請求模擬逾時，但透過真實 OBS 連線查詢節目場景。兩次都讀回 `Scene` 並收到 `sceneUnconfirmed`，嘗試啟動次數均為 0。這一步使用不具真實輸出能力的 Start 替身，沒有凍結 OBS。
- 第一段由 AI Room 直接切到 `AI Room 直播`、開始本機錄影，三輪後自動停止。22.850 秒，非零 PCM 樣本 860,774 / 2,189,184。
- 第二段由 AI Room 測試工具在空白場景先開錄，之後才啟動安裝版。畫面顯示已完成 3 輪時 OBS 計時 38 秒。安裝版退出後仍在錄，最後由原工具停止。51.648 秒，非零 PCM 樣本 861,432 / 4,953,984。
- 兩段都有字幕事件、三段發聲，H.264 1920×1080 與 AAC 48 kHz 雙聲道完整解碼。每段啟停各一次，零推流。見[軌道及雜湊](obs1059.tsv)。驗證用 `ffmpeg -v error -xerror -nostdin -i "$file" -map 0 -f null -` 及 `ffmpeg -nostdin -i "$file" -map 0:a:0 -af silencedetect=n=-45dB:d=1.2 -f null -`，另以 16 位元 PCM 統計非零樣本。
- 兩輪都切回原設定檔及場景集合。與各輪前比較，分別 9/12、11/12 個設定檔逐位元相同。確認差異限於預覽縮放及視窗佈局後還原到最初的 12/12。1024 安裝版的 41 個檔案與簽章核對通過，使用者主檔摘要未變。測試原始錄影與完整設定不入庫。

### 重跑與反向驗證

在受測 commit 的 `macos/` 執行，分別保留各項退出碼及日誌。先在修前確認五個場景測試失敗，P1 修後定向 120 項通過。修正跨場警告後擴充到 127 項。另有兩個同步通知停止案例，先觀察到失敗再修正，最終定向 129 項全過。

```sh
# Mac
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'OBS|LiveShowEngineTests|LiveSessionTests|LivePresentationTests|RecoveryTests|ArchitectureBudgetTests'
swift test -j 5
list="$(mktemp)"
swift test list --skip-build > "$list"
bash Scripts/check-replay-cases.sh "$list" AIROOMCoreTests
python3 Scripts/check-core-graph.py
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh debug
bash Scripts/test-swiftpm-consumers.sh release
git diff --exit-code HEAD -- Package.resolved

# Linux，獨立驗證目錄
swift package clean
swift test -j 5
swift test --skip-build --filter 'OBS|LiveShowEngineTests'
swift test list --skip-build > list.log
python3 Scripts/check-core-graph.py
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift build -j 5 -c release --target AIROOMCore
```

```powershell
# Windows，獨立 NTFS 驗證目錄
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test --skip-build --filter "OBS|LiveShowEngineTests"
swift test list --skip-build
```

[14 組反向驗證](reverse1059.tsv)逐項列出原始檔、原文、刻意修改、測試篩選、失敗原因、斷言數及還原後結果。每次只替換一處，確認指定的單一測試因斷言失敗，還原再跑相同方法。14 組全部先失敗再通過。完成後逐檔比對 Sources 和 Tests。另重跑審查時的六個隔離案例，加入新查詢的回覆，六案均通過。

重跑一組時，從專案根目錄執行 `git archive 16cdf21 macos` 解到新目錄。用 Tab 分隔及 CSV 引號規則讀取表格，再以 JSON 解碼 `original_json` 和 `mutation_json`。先確認原文只出現一次。替換後到副本 `macos/` 執行 `swift test -j 3 --filter '表內的類別/方法'`，確認該方法確實執行且失敗，將檔案還原再執行同一指令。
