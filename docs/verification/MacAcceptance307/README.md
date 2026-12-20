# B 段 Mac 正式版驗收（#307）

Codex 於 2026-12-20（Asia/Taipei）實測。已測到安裝版備份還原、取消、確認選字後只在記憶體編輯、重試還原、確認覆蓋、退出與重開、本機直播錄影及四個可用執行器。[Claude 複審](https://github.com/GangeWang/AI-Room-Native/pull/412#issuecomment-7890360580)已補齊兩項交叉驗證。依 [#307](https://github.com/GangeWang/AI-Room-Native/issues/307) 的逐項驗收條件，1024 的結果已齊備。

## #412 複審結論

- **沒有工作台提醒時的 ⌘Q**。柑橘在只留於記憶體的草稿上親自用注音、ABC 各按一次，兩次都有退出警告。Claude 另外在注音下送虛擬鍵碼 12 搭配 Command，及從 App 選單退出，均看到警告，取消後草稿仍在。原本 XCUITest 的 `typeKey("q")` 為何未見警告仍屬推論。Claude 沒有重跑這一種送鍵方式。
- **OBS 設定**。Claude 用 #410 留下的摘要交叉比對，找到 `basic/scenes/AI_Room_QA_Voice_65.json` 裡「AI Room 主題」來源的 `inputSettings.text` 鍵順序不同。兩份皆為 24,570 bytes，經 `jq -S` 排序後 SHA-256 一致，未見設定值差異。哪次寫入重排鍵仍未定位。Claude 逐檔記錄的兩次重錄均為 12/12 相同，錄影長 13.333 和 12.784 秒，未推流，均能完整解碼。
- **獨立複驗**。Claude 的 Mac 全量、無畫面、定向案例和四個執行器結果與下表相同。還原另跑一輪，從 App 建立新存檔並用半形草稿。重新建置的 41 個檔案中 37 個與安裝版相同，差異在三個執行檔和 CodeResources。版本、簽章團隊與符號表一致。下方 Codex 的 41/41 是同一次封裝前後的比較。
- **另案 [#413](https://github.com/GangeWang/AI-Room-Native/issues/413)**。工作台資訊提醒仍顯示時會擋住退出。這個前提和第一項不同。[修復與補驗](../MacQuit413/README.md) 另列版本及證據。

## Codex 初驗原始觀察

- **注音下的 ⌘Q**。在有未存草稿、已完成組字的同一個 1024 視窗，XCUITest 以系統注音派送一次 ⌘Q，之後取樣 20 次都沒看到警告。切成 ASCII 鍵盤再送，第一次取樣即看到「要結束 AIROOM 嗎？」及記憶體變更將遺失的警告。另一輪從 App 選單退出也有警告。兩次取消都保住草稿，輸入來源還原。這是自動化觀察，本輪未用實體鍵盤在兩種輸入來源交叉確認。未定位成產品缺陷。[逐次結果](quit.tsv) 包含第一個警告斷言失敗的紀錄。
- **第一次錄影後的設定差異**。OBS 場景集合與設定檔選取回到原值，WebSocket 設定雜湊不變。12 份檔案中首輪 11 份雜湊相同，檢查程式只留下總數，沒有留下可回溯的首次逐檔清單，無法確定哪一檔改變。第二輪另存逐檔摘要，重錄前後 12/12 相同。第二輪基準取自第一輪結束後，不能據此證明第一輪的差異已回復。沒有手動覆寫 OBS 設定。後續應在每次啟動 OBS 之前留存逐檔摘要，再依差異檢查對應設定。

[重跑步驟與判定條件](Rerun.md) 包含重建測試輸入、兩項觀察的對照方法及隔離限制。原始日誌、設定、錄影與加密存檔只留本機。

## 版本與範圍

- [PR #410](https://github.com/GangeWang/AI-Room-Native/pull/410) 合併點 [eae06e0](https://github.com/GangeWang/AI-Room-Native/commit/eae06e0af607225c64ec36f539264ab5722acfe6)，macos 樹 `fe651eeaf2f057cf7a84af047c14a29d0c488d91`，和已通過 CI 的 `23528a5` 相同。已核對 501 份輸入。macOS 27.3（26C62）arm64，Apple Swift 6.4。正式安裝路徑為 `/Applications/AI Room Native.app`，0.6.0（1024）。
- 在乾淨 main 的 macos 目錄執行 `./Scripts/package-app.sh`，比對提交、版號、簽章與 AIROOMNative、airoom-body、airoom-command 三個 arm64 程式。原 937 先正常退出，以 `./Scripts/install-app.sh` 將舊版保留在垃圾桶。安裝前後 41 份檔案逐一比對相同，驗收後再次通過 `codesign --verify --deep --strict`。原正式加密存檔 SHA-256 從退出 937 前至結束均相同。最終 1024 已安裝，沒有留下執行中的測試 App 或 OBS。
- 本輪由 Codex 操作，安裝版 UI 是 XCUITest 自動化。[#410 的 CI 及文件重跑](https://github.com/GangeWang/AI-Room-Native/blob/23528a5832f6f9ed02c1f586078cf1cefc7515b3/docs/verification/AccountProbes407/README.md)、Claude 的前一輪複審、#308 不變量逐條核對和 #372 舊版鑰匙圈相容性不列入本次實機通過。未測公開推流、VTS、真人鍵盤、Windows .NET 宿主或 ReFS。
- 另已在 [#411](https://github.com/GangeWang/AI-Room-Native/issues/411) 及 TODO 追蹤直接讀取家目錄的隔離邊界。這次初次同時覆寫 HOME 與 CFFIXED_USER_HOME 時，加密停在 SecItemAdd。只結束該次測試程序，沒有重置系統鑰匙圈。改回前一輪的單一 CFFIXED_USER_HOME 方式後正常加密。這個啟動差異不能用來判定 #411 的讀取行為。

## 實際操作與證據

### 備份、還原和結束

重跑時先以新的隔離目錄和合成存檔測試，切勿把損壞檔案步驟套用到正式資料。每次只啟動一個正式安裝版程序，先驗證 Foundation 的 Application Support 路徑位於獨立 CFFIXED_USER_HOME，再驗 PID、執行檔、焦點和正式存檔摘要。透過 XCUITest 附加既有實例。首次啟用 UI 自動化逾時，沒有執行畫面操作。使用者完成系統認證後重試通過。

1. 只放兩個本機替身與第一工位草稿 `seed307`，關閉排程、自動閒聊、VTS 和 OBS。啟動時確認合成 JSON 轉成 AIROOM1 加密主檔。從「設定與連接 → 資料與備份 → 立即備份」建立手動備份，記錄摘要，正常退出。
2. 只在測試目錄將原主檔另存，再放入 24 bytes 的 `SYNTHETIC-UNREADABLE-279`。重開出現停止寫入警告。首次導覽被該警告擋住，舊腳本也少了按「預覽」的步驟。核對警告後點確定、驗手動備份停用、選唯一手動備份預覽並恢復，選先備份目前資料，遇到無法驗證警告按「取消」。
3. 編輯草稿 `draft307`。第一輪看到全形文字時仍在組字，另兩輪均確認選字並切換頁面後驗證 `ｄｒａｆｔ３０７` 保留，顯示只在記憶體，主檔內容仍是原 24 bytes。第二輪從選單結束，第三輪以快捷鍵做對照。兩次出現警告後都取消，草稿仍在。XCUITest 的輸入來源已還原。
4. 再次選手動備份，確認繼續覆蓋。三輪都看到資料替換成功，讀回 `seed307`。退出並重開後相同，記憶體限制已解除。每輪的 3,233 bytes 手動備份雜湊均不變，兩份不可讀資料安全副本皆保留原樣。[三輪結果](recovery.tsv)

### 四個工位和 Core 執行器

[逐執行器結果](executors.tsv) 包含完整代碼。在僅含合成檔案 `sample.txt` 的獨立工作區，正式版各工位預填 `Synthetic local test. Please reply with only <code>. Do not open files or use tools.`，只在成員名稱和草稿符合預期時送出。Claude Code、Codex、DeepSeek、Gemini（Antigravity）均只出現一則指定代碼，草稿清空。重開後四則都在，Gemini 末尾有一個 LF，符合允收條件。

另在同源隔離測試目標，以唯讀工作區從 CLIProcessRunner 送 `Synthetic acceptance check. Use no tools. Reply with only <code>.`。四組去除首尾空白後完全相符。ZCode 沒有適用訂閱，未用正式帳號。ZCodeTests 和 ZCodeResumeTests 離線 33 項通過、4 項真實服務測試跳過。

### 正式版 OBS

- 使用 OBS 33.0.3 及既有 QA 設定與場景，兩位本機替身、主題 QA236。停用 VTS、語音及推流。確認沒有既有 OBS、錄影或推流，先啟用驗證、核對專用目錄與空閒埠，僅使用一次性密碼。OBS 的參數可能留在日誌，監聽不限於本機介面，避免上傳原始日誌。
- 由安裝版直播間按「開始直播」，確認切到節目場景、背景已載入、字幕更新、錄影中。按「停止直播」，確認 OFF AIR。每次 OBS 啟停各一筆，未有 Streaming Start。原始場景與設定選取還原、OBS 已結束、4455 與 4467 均關閉。
- [兩段檔案摘要](recordings.tsv) 含時間、編碼與 SHA-256。兩次皆為 1920×1080 H.264、AAC，分別 11.484 秒與 11.434 秒。每段用 ffprobe 核對軌道，並以 `ffmpeg -v error -xerror -nostdin -i 檔名.mkv -map 0 -f null -` 全片解碼，交接前再次檢查成功。影片只留本機。12 份設定的差異見本頁開頭。

## 測試數與範圍

| 驗證 | 通過 | 跳過 | 失敗 | 核對依據 |
| --- | ---: | ---: | ---: | --- |
| 乾淨副本 Mac 全量 | 1,422 | 17 | 0 | [案例表](../AccountProbes407/cases.tsv) 的 `verified/mac` |
| 同版無畫面套件 | 368 | 0 | 0 | 同表的 `verified/headless` |
| 隔離副本定向 | 144 | 4 | 0 | [本次 148 筆](cases.tsv)，含流程 106、ZCode 離線 33、真實 CLI 4、合成資料建置 1 筆通過 |

- 前兩列在整理 PR 時重新執行，已將本機 XCTest 的案例名稱及結果逐筆和 #410 表中相應欄位比對，全部相同。Core 相依圖檢查通過。這些套件有重疊，分列且不加總。表內不含安裝版 UI、錄影或退出警告斷言。
- 全量未開啟實際服務，跳過的 17 筆含 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型清單 2、VTS 1、線上更新 1、ZCode 4。定向跳過的是同 4 筆 ZCode。四次 Core 真實回覆與四個正式工位分開驗，沒有取代這些跳過的測試。
- **文件重跑**　從 `git archive` 另開副本，依 [重跑步驟](Rerun.md) 加入 3 份 Swift 範本，建置成功。合成輸入 1 筆、流程 106 筆、ZCode 37 筆的名稱和結果均與本次 [案例表](cases.tsv) 相同。公開版抽出共用前置步驟後，10 個 UI 片段逐一組回，和原片段比對只差空白，全部通過 `swiftc -frontend -parse`。這次整理文件未再操作 GUI、呼叫付費帳號或新錄影，已重驗兩段原片的 SHA-256、軌道與全片解碼。
- **反向驗證的界線**　只在隔離存檔注入不可讀資料，確認禁止寫入、取消後主檔不變，重試並確認後恢復，重開仍讀到原草稿。這次沒有修改產品或刻意改壞程式碼。未做程式變異測試。
- **#412 靜態檢查與 SOLID**　當時的變更限於 TODO、驗收紀錄和獨立測試範本。範本不接入正式建置，Core、平台邊界、公開介面、WorkbenchModel 與存檔格式均未變動。[#412 的 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/50644991775) 已通過。
