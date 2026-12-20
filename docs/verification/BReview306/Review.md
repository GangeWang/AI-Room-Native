# #306 累積差異與 SOLID 審查

## 審查範圍與前半段證據

前半段沿用 [#333 的完整審查](../FullReview-be706a6.md)（`be706a6..53696cb`）及 [#361 的 A 段三方驗收](../MacASignoff/README.md)。#366 修正真人驗收後的兩個輸入問題。[#394 的決定 6](../../HANDOFF_CORE_STEP18.md) 將本次起點固定在 `06b37de`，所有「原有」判定均先查這個起點。

本次讀取 [06b37de 到 9620a07 的差異](https://github.com/GangeWang/AI-Room-Native/compare/06b37de...9620a07)，沿 main 第一父提交追溯 24 個合併點。共 372 個檔案，增加 50,970 行、刪除 3,897 行，其中文件和證據增加 37,990 行。產品部分共 157 個檔案，含 macos/Sources 的 141 個和 Packages 的 16 個。另有 96 個測試與測資檔、11 個工作流程與腳本、6 個建置及版本規格、102 個文件與證據。

[changes.tsv](changes.tsv) 逐檔記錄 Git 狀態、行數、搬移前路徑及接觸該路徑的 PR。下表按責任和合併批次審查，人工對照行為改動、服務組裝與失敗路徑，對搬移及大型結果表另用 Git、逐名和雜湊核對。路徑被列入清單不代表每行都經人工執行。M、L、W 編號對應本次 [35 項反向驗證](reverse.tsv)。

## 逐批審查

| 合併批次 | 本輪核對的行為和實測 | 判斷、限制與後續 |
|---|---|---|
| #367、#368 | 核對 A 基線來源、0.6.0 測資及版本變更。從 06b37de 直接跑到 1,275 項 Mac 測試，另 231 項無畫面。 | #367 增加兩個 0.6.0 案例，故封存清單比起點多兩筆。兩筆都能在候選找到且通過。 |
| #369，CLI 事件 | [事件解析](../../../macos/Sources/AIROOMCore/CLIEvents.swift) 分開處理 Claude 分段、Codex 終態、DeepSeek 會話 ID 和 Antigravity 拒絕條件。核對已收到輸出後不可誤重送。M01、M02。 | 累加和續談測試均過。#395 的位元組比對本輪通過，仍有前輪間歇失敗紀錄。 |
| #370，儲存 | [LocalState](../../../macos/Sources/AIROOMCore/LocalState.swift) 在建目錄前檢查保護服務。舊檔寫入後驗讀成功才移除舊值。Apple 預設和可攜匯出服務由宿主供應。M03、M29、L2、W2。 | 三台的舊檔雙啟動均過。替身無法證明正式裝置讀到原金鑰，保留 #372。 |
| #373、#375，套件與檔案 | 比對封存雜湊、相互獨立的串流、檔案授權釋放和發佈失敗。M04、M31。 | M31 只換測試輸入。套件功能與舊測資相符。移動模組後的匯入差異見下。 |
| #376，附件交易 | [MaterialTransaction](../../../macos/Sources/AIROOMCore/MaterialTransaction.swift) 持鎖處理回復與發佈，確認資料夾身分和來源連結後才移除。M05、M06。另跑 MaterialLockCheck。 | 三台測得第二個寫入者會等第一個結束，之後可接手。複製的標記不能當成原始目錄。 |
| #378，工作副本 | 比對 WorkspaceStaging、WorkspaceDirectory、DeskRecovery 搬移前後的篩選、頁面切分、快照、衝突與還原順序。M07、M08。 | 固定快照與忽略生成檔的案例通過。Windows 完整工作樹處理仍受 #388 限制。 |
| #379、#381，刪除及檔案身分 | 核對刪除回執、移動失敗後的補償、不同目錄替換、卷號與完整檔案編號。M09、M10。 | 實測 Windows NTFS。M10 用合成卷號，沒有實體 ReFS 資料，#382 仍開啟。 |
| #383，外部程序與 Git | 比對 [CLIExecutors](../../../macos/Sources/AIROOMCore/CLIExecutors.swift)、CLIAttempt、PromptProcess、帳號狀態及命令中心。檢查租用釋放、拒絕續談後的完整提示、寫入事件，M11–M13。 | 發現 [#408](https://github.com/GangeWang/AI-Room-Native/issues/408) 的 Mac 長輸出逾時，06b37de 已存在。[複核](Probes.md) 使用一般寫入後，在 Linux 也重現。Windows 原生 CLI 和本機通訊尚未驗收。 |
| #385，舞台、圖片及 PDF | 比對影像讀取上限、旋轉後尺寸、PDF 文字、語音及舞台注入。M14–M16。OBS 透過測試版工作台實際錄影。 | 裝置測試覆蓋 OBS。VTS、真實語音與模型服務沒有在此批重跑。#384 的截斷 PNG 問題仍另列。 |
| #390，獨立建置 | 核對 JSON 數字與布林判別、指揮室和擁有者共用序列執行器。M17、M18。Linux Release Core、依賴圖與獨立套件分開驗。 | Linux 通過。Windows 75 個原有失敗保留逐案紀錄，交給 #386–#389。 |
| #392、#394、#396、#397 | 核對換核工作歸屬、基線決定、相依鎖檔、平台條件、兩份 DeskReplayTests 與 FakeCLIRunner 內容相同。 | 三台的套件鎖檔未改。固定測資沒有因拆分目標重寫。 |
| #398、#399，完整工作站 | [WorkstationHost](../../../macos/Sources/AIROOMCore/WorkstationHost.swift) 與 App 共享草稿、房間和排程選取、還原入口、全部中止、指揮室收尾、通知與專案選取。M19–M21。另以 #398 合併版重跑服務注入探測。 | [#407](https://github.com/GangeWang/AI-Room-Native/issues/407) 讓外部客戶端指定的家目錄與 CLI 實際接到的 HOME 有機會不一致。#398 起即可重現。原有 runner 配對疑慮 #340 仍保留。 |
| #400，單一通知及直播等待 | 核對登記順序、解除訂閱、送出與停止交錯的終態。M22、M23。 | 舊單一回呼與布林等待入口已移除。呼叫端應保留訂閱物件，採用明確回合結果。 |
| #401，Mac 畫面 | 核對 WorkbenchModel 到 Store 的接線，主窗與選單根節點的環境物件，設定、提醒、帳號、額度、頭像快取和 OBS 收尾。M24、M25。 | 觀察測試與環境掛載通過。八頁操作與舊系統視窗轉換不能由模型測試推定，本輪不代替 #307。 |
| #402，平台選擇 | 對照覆寫路徑、Mac 套件查找、環境允許清單和登入腳本。M26、M27。另補測 HOME 有值卻與參數不同的組合。 | M27 只涵蓋沒有 HOME 的退回路徑。#407 在拆分前已存在。#403 的 Linux 暫存目錄清理仍另列。 |
| #404、#406，封存和正式化 | 比對候選與前一版全量，覆核三個入口的 16 點、三版轉存、草稿和取消。M28–M30、L1、W1。 | 正式新增六項均過。無畫面 353 個結果與 #404 擴充清單一致。三份測試清單各改錯六個名稱，18 次都能擋下。 |

## SOLID

| 原則 | 核對結果 | 取捨及意見 |
|---|---|---|
| S 單一職責 | Core 決定狀態、順序和錯誤。檔案、程序、媒體及 Apple 服務各自處理平台操作。WorkbenchPresentation 集中顯示文字。 | WorkstationHost 仍有多項組裝工作，重點是兩個宿主能重用同一批引擎。#408 顯示狀態探測自行組合等待和讀取時，容易漏掉長輸出。 |
| O 開放封閉 | 查找、登入、舞台和廣播可換實作。新增平台仍要在 CLIHost 選擇實作。 | 新增執行器仍要調整 Executor 和明確的路由分支。這能讓編譯器檢查分支齊全，暫無需為單一實作加入註冊系統。 |
| L 替換原則 | 工作站與工位比對同一份預期，Mac、Linux 狀態與重播一致。 | 指定不同家目錄時，經 CLI 與本機檔案探測的前提不一致，見 #407。Windows 回報不支援屬明確限制，不能據此認定它能替代其他宿主。 |
| I 介面隔離 | 查找與登入分離。公開狀態訂閱和多個來源合併的取消閉包由不同層提供。ReplayDesk 只存在測試。 | 工作站仍公開多個引擎，讓使用者直接取用既有能力。外部客戶端要處理新增的帳號狀態與移除的舊 API。 |
| D 依賴反轉 | Core 不匯入 SwiftUI、AppKit、Combine 或 Apple 專用組裝目標。測試、正式 App 和獨立工作站能供應自己的依賴。 | #407 是注入語意的實際缺口。建議明定 home 與 environment 的優先順序，讓查找和狀態探測採用一致值。 |

## 編譯出的公開介面

以同一台 Mac、同一工具鏈從兩個 Debug 模組各自匯出 AIROOMCore 公開符號。按 pathComponents 分組，保留種類和宣告文字。起點 3,856 個唯一路徑，候選 3,428。共有 565 個只在舊圖，137 個只在新圖，75 個同路徑而宣告集合改變。詳細內容見 [api.tsv](api.tsv)。

**這些數字不能解讀成 565 個呼叫損壞。** 51 個原有頂層型別改為別名，成員可能只列在定義模組。工具鏈自動帶入的擴充與多載也會改變圖形。此處核對來源相容性，沒有驗二進位 ABI。

- 匯入 AIROOMAppleStorage 可取得 KeychainStateProtector、LocalStateStore 的 Apple 預設建構方式與可攜匯出的便利入口。Core-only 呼叫端要傳入保護服務，未提供匯出服務時明確拒絕。
- SpeechPlayer、LiveStageDirector、OBSClient、VTubeStudioClient 和 VTubeStudioLauncher 的 Apple 預設建構入口由 AIROOMAppleStage 提供。外部 SwiftPM 客戶端的 Debug、Release 均有編譯檢查。
- ArchiveState、ActivityState 改用 observeWillChange，保留回傳物件直到要取消。AgentSession、LiveAgentSession 改用 sendAndAwaitTurn 及 AgentTurnOutcome。GitHubCLI 仍可無參數建構，LiveBodyHub 的 listener 有預設值。
- OfficialCLIStatus 加入 unsupportedPlatform，窮舉需補分支。非 Mac 的 LoginScript.contents 需處理拋錯。這項差異靠平台程式分支與原機測試核對，Mac 的符號圖不能反映非 Mac 的全部宣告。

I1–I24 既有對照表見 [#404 的交接](../Delivery286/Review.md)。#306 沒有代替 [#308](https://github.com/GangeWang/AI-Room-Native/issues/308) 的最終逐條簽核。
