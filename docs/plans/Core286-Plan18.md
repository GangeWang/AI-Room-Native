# #286 規劃 18 實作計畫　替換呼叫端、封存基準和交付驗收

Claude 於台灣時間 2026-12-19 撰寫，依據 main [a1a7590](https://github.com/GangeWang/AI-Room-Native/commit/a1a7590)（#390 規劃 17 合併點）。之後合併的 #392 只改 TODO.md，程式相同。**本頁只是計畫，沒有改程式、沒有建置或跑測試。** 第 4 節的六個決定點尚待柑橘決定，接手前先看柑橘的回覆，建議不等於定案。

規劃 18 的定義見 [#286](https://github.com/GangeWang/AI-Room-Native/issues/286)：

> 用第二個無 UI 呼叫端跑完整情境，移除過渡期的雙寫、替代入口和 UI 物件依賴。凍結可重跑測資與比較方法，整理 #235–#237 所需的版本和證據。
> 從無 UI 的乾淨目標完成啟動到結束。兩個宿主各自比對 03 的固定資料、取消與事件。驗舊資料、冷啟動和本機影片，將未能實測的部分留在報告。

B 段範圍依柑橘 2026-12-19 的決定只到 Core 獨立運行。Windows 宿主能力 #386–#389 和換核留在 [#391](https://github.com/GangeWang/AI-Room-Native/issues/391)，不放進本計畫。

## 1. 結論

建議拆成 6 個 PR，依序進行：建置鎖版本 → 03 基準變成跨平台正式測試 → Core 提供完整工作站入口（3a 新增、3b App 改用）→ 拿掉過渡殘留 → 交付驗收與封存。

兩個主要缺口都讀程式碼確認過：

- **03 的 16 點固定基準只在 Mac 重播過。** 兩個宿主（Mac App、無畫面）都在同一台 Mac 跑，Linux、Windows 從沒重播過。
- **第二個無畫面呼叫端只有工位。** 茶歇室、圓桌、專案、指揮室、直播的組裝，以及全部中止、還原後重載的順序，都只寫在 App 的 `WorkbenchModel`。套件外的呼叫端沒辦法從啟動跑到結束。

## 2. 盤點

每一項標明來源。「讀程式碼」指在 `a1a7590` 讀過原始碼或設定檔；「推論」指沒有實測或沒找到明確依據。

| 項目 | 現況 | 來源 |
| --- | --- | --- |
| 03 固定基準的重播 | [DeskReplayTests](../../macos/Tests/AIROOMNativeTests/DeskReplayTests.swift) 和 `FakeCLIRunner` 在只有 Mac 才建置的 `AIROOMNativeTests`。[test-headless.sh](../../macos/Scripts/test-headless.sh) 把它們複製到臨時套件，再用 `otool` 和 `.xctest/Contents/MacOS` 檢查，只能在 Mac 跑。[Core286 逐名結果](../verification/Core286/cases.tsv)中兩組 `DeskReplayTests` 只出現在 Mac 欄位 | 讀程式碼和 cases.tsv |
| 第二個無畫面呼叫端 | 只有 [HeadlessDeskHost](../../macos/Sources/AIROOMCore/HeadlessDeskHost.swift)（草稿、送出、停下、還原）。`LoungeSession`、`ProjectSession`、`LiveSession` 的建構式是 `package`，套件外建不起來 | 讀程式碼 |
| 啟動、還原、全部中止的組裝 | App 的 `WorkbenchLaunchSteps`、`WorkbenchRestoreHost`、`stopAll` 和 `HeadlessDeskHost.Recovery` 各寫一份。共用規則在 Core（`LaunchSequence`、`Workstation.stopAll`、`Workstation.canRestore`），但重載哪些房間、按什麼順序只在 App | 讀程式碼 |
| 雙重通知 | `ArchiveState`、`ActivityState` 留著單一槽的 `onWillChange`，[WillChangeObservers](../../macos/Sources/AIROOMCore/WillChangeObservers.swift) 的 `send(legacy:)` 每次先叫它再叫訂閱者。正式程式已不設定它，只剩測試在用 | 讀程式碼 |
| App 的屬性轉接 | [WorkbenchModel](../../macos/Sources/AIROOMNative/WorkbenchModel.swift) 註解寫「舊畫面還在觀察工作台，轉接存在期間同步轉送子物件的變更通知」：`Merge4` 轉送，加上 `archive`、`storage`、`busyAgents` 等轉接屬性 | 讀程式碼；只在 App |
| 替代入口 | [ExecutionServices.swift](../../macos/Sources/AIROOMCore/ExecutionServices.swift) 用 `public typealias` 把 Git、傳輸、指令線路型別再匯出一次，註解寫「讓既有宿主不用改 import」；`PlatformServices.swift` 對雜湊和檔案授權也一樣。[test-swiftpm-consumers.sh](../../macos/Scripts/test-swiftpm-consumers.sh) 刻意驗外部客戶端用 `AIROOMCore.GitRunning` 不必多 import。`AgentSession.sendAndWait` 是相容用包裝，只剩直播身體一個呼叫者 | 讀程式碼 |
| 「過渡期雙寫」的字面意思 | 沒找到同一份資料寫到兩個地方的存檔路徑。找到 `LiveStore.saveLiveStage` 由 App 直接呼叫 `archiveStore.persist()`，沒經過 Core 的設定入口 | 讀程式碼；它是不是 #286 原意屬於**推論**，見 3.5 |
| Core 直接依賴 | 只 import Foundation、Dispatch、FoundationNetworking 和本套件模組，沒有 UI 物件（`ObservableObject`、`@Published` 都不在 Core） | 讀程式碼 |
| Core 間接的 Mac 專屬假設 | `LoginScript`（Terminal `.command`、zsh、`open -a`，唯一呼叫者是 App）；`/Applications/*.app` 的執行檔查找；`NSHomeDirectory()` 和 `ProcessInfo` 環境變數寫成靜態函式預設值，沒有注入。在 Linux 找不到會拒絕，不擋建置 | 讀程式碼；影響屬於推論 |
| 建置可重現 | 沒有 `Package.resolved`，swift-crypto 鎖 3.15.1，swift-asn1 沒鎖（#374）。AIROOMFiles 用 `#if os(Linux)` 判斷建置機器，交叉編譯會漏（#380）。Linux CI 只建 Debug，非 Mac 的 Release 是 Codex 手動跑 | 讀程式碼和 CI 設定 |
| Windows | 80 個失敗由 #386–#389 追蹤，依柑橘決定留在 #391 | Core286 紀錄 |

## 3. PR 拆分

一次一個 PR，合了再開下一個。照 [AGENTS.md](../../AGENTS.md)：重構和修錯分開，新功能拆新型別，外部依賴可注入，每輪附 SOLID 逐條和新錯誤檢查。動工前依 [TODO.md](../../TODO.md) 開頭的認領規則在 #286 留言認領。

共通驗收：累積差異對 `06b37de`；測試名單對 [A 段基線](../verification/ABaseline/cases.tsv)和 Core286 的 `last-full`，名稱不能消失、結果不能退步；舊存檔測資仍讀得回；架構、行數和 `WorkbenchModel` 成員預算只能加嚴。

### 3.1　PR 1　建置鎖版本（修建置設定，不改程式行為）

- **範圍：** 依決定 1 處理 #374。#380 改成目標無條件宣告、相依寫 `.when(platforms: [.linux])`，C 檔用 `#ifdef __linux__` 包起來。Linux CI 加 AIROOMCore 的 Release 建置。
- **主要檔案：** `macos/Package.resolved`（若提交）、`macos/Packages/AIROOMFiles/Package.swift` 和 `CFileBirth`、`.github/workflows/core-linux.yml`。
- **驗收：** Linux CI 的 Debug、Release 都過，全量 957 項結果不變；Mac 全量和無畫面重播不變；Mac 建置後 `git status` 乾淨。
- **風險：** Mac 不抓遠端套件，SwiftPM 可能改寫或刪掉 resolved 檔。本頁沒有實測，要先試。
- **不變量：** 不涉及存檔；I14 預算不變。

### 3.2　PR 2　03 固定基準變成跨平台的正式測試（只動測試）

- **範圍：** 共用案例和 `FakeCLIRunner` 搬到 Linux 也會建置的測試目標。Mac 那份用 `MacReplayHost`，Core 那份用 `CoreReplayHost`，同一份案例程式碼、同一份 `desk-replay.json`，不再靠腳本複製出第二份。`test-headless.sh` 保留 Mac 的連結檢查；Linux CI 跑 Core 宿主的重播。
- **主要檔案：** `Tests/AIROOMNativeTests/DeskReplayTests.swift`、`FakeCLIRunner.swift`、`Tests/HeadlessReplayTests/CoreReplayHost.swift`、`Package.swift` 的測試目標、`Scripts/test-headless.sh`、兩個 workflow。
- **驗收：** Mac 兩個宿主各 5/5；Linux CI 的 Core 宿主 5/5；`desk-replay.json` 的 SHA-256 仍是 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`；把第 5 筆 calls 改錯時，三處都只有指定案例失敗，還原後通過。
- **風險：** 搬目標會讓測試全名改變，和 A 段基線的逐名清單對不上。要附舊名對新名的對照表，或保留原名。
- **不變量：** I5、I6、I8、I9、I15。產品程式應完全不變。

### 3.3　PR 3a　Core 新增完整工作站的組裝入口（新功能型別，不動 App）

- **範圍：** 在 Core 新增一個公開型別（名字由實作者定），組好存檔、工作狀態、工位、茶歇室、圓桌、新舊專案、指揮室、直播和排程。外部服務全部注入：執行器、存檔、舞台和 OBS、時鐘、家目錄和環境變數。提供啟動、全部中止、還原（要求、確認、取消）、結束提醒和變更通知。
- **主要檔案：** `AIROOMCore` 新檔，參考 `HeadlessDeskHost`、`LaunchSequence`、`WorkstationRules`；新的 Core 測試。
- **驗收：** 用測試替身從啟動走到結束：開題、送出、停下、全部中止（指揮室最後收尾仍在）、還原與確認、取消後只在記憶體、結束提醒。Mac 和 Linux CI 都跑。除非呼叫端要求，不啟動帳號查詢和背景排程。
- **風險：** 還原後的重載順序要和 App 的 `WorkbenchRestoreHost` 一致；啟動時背景工作只在可存檔時才開。範圍太大時可以再按房間拆兩次。
- **不變量：** I4、I5、I6、I7、I8、I12、I18。

### 3.4　PR 3b　App 改用同一個組裝（重構，行為不變）

- **範圍：** `WorkbenchModel` 透過 3a 的型別取得各房間。`WorkbenchLaunchSteps`、`WorkbenchRestoreHost` 只留 App 自己的部分：圖片快取、選取狀態、通知、更新提醒、模型清單。`HeadlessDeskHost` 的公開介面保留。
- **主要檔案：** `WorkbenchModel.swift`、各 Store 的建構式。
- **驗收：** Mac 全量逐名不變；Mac 宿主 16 點重播不變；OBS 本機錄影一次；`WorkbenchModel` 成員數只能少（目前 42 個函式、28 個實例屬性、3 個 `@Published`），檔案不超過 800 行。
- **風險：** 最容易改到行為的一步。啟動順序、還原重載順序、全部中止順序都要逐行對照 main。
- **不變量：** I7、I8、I13、I14，加上 3a 那組。

### 3.5　PR 4　拿掉過渡殘留（重構）

- **範圍：** 拿掉 `onWillChange` 單一槽和 `send(legacy:)`，測試改用 `observeWillChange`；拿掉 3b 之後已經沒人用的 App 轉接屬性；依決定 3、4、5 處理其餘轉接屬性、型別別名和 `LoginScript`；`sendAndWait` 的呼叫端改用 `sendAndAwaitTurn`。
- **動工前：** 先確認 #286「過渡期雙寫」的原意。第 2 節只找到雙重通知和替代入口，這是推論。若原意是別的東西，本 PR 範圍要補，並回報給柑橘。
- **主要檔案：** `WillChangeObservers.swift`、`ArchiveState.swift`、`ActivityState.swift`、`WorkbenchModel.swift`、`ExecutionServices.swift`、`Workstation.swift`、`AgentSession.swift`、相關測試。
- **驗收：** Mac、Linux 全量不變。被刪掉的只能是測 legacy 槽本身的斷言，要逐條列出。`test-swiftpm-consumers.sh` 照決定 4 調整後通過；架構預算只加嚴。
- **風險：** SwiftUI 畫面靠 `objectWillChange` 更新，轉接拿錯會讓畫面不刷新，單元測試抓不到，要在 Mac 實機看一輪。
- **不變量：** I3、I10、I11、I14。

### 3.6　PR 5　規劃 18 交付驗收與封存（只加文件和測資）

- **範圍：** 用最後版本在乾淨目錄跑 Mac 和 Linux：兩個宿主各自重播 16 點、取消和事件；0.4.0、0.6.0 舊存檔在 Linux 讀得回；冷啟動（空目錄經 3a 入口跑到結束）；Mac OBS 本機錄影；SwiftPM 外部消費端 Debug、Release；`otool` 連結。封存版本、`macos` 樹、測資 SHA-256、重跑步驟、未驗項目，以及 Mac 宿主和無畫面宿主的行為差異表；整理 #235–#237 要用的版本和證據。Windows 只引用 Core286 的現況，不新跑。
- **驗收：** PR 寫 `Closes #286`（#374、#380 若在 PR 1 修完一起關）。之後才進 #306、#307、#308。
- **不變量：** 逐條列出本 PR 實測對應到哪幾條，供 #308 使用。

## 4. 待柑橘決定

以下六點柑橘還沒回覆，「建議」欄是 Claude 的意見，不是定案。

| # | 問題 | 選項 | 建議 |
| --- | --- | --- | --- |
| 1 | swift-asn1 怎麼鎖（#374） | A 提交 `macos/Package.resolved`；B 只在驗證文件記版本；C 在 AIROOMCrypto 明寫鎖 swift-asn1 | A。Linux、Windows 每次拿到一樣的版本。前提是 PR 1 先確認 Mac 建置不會改寫這個檔，若會改寫就改用 C |
| 2 | 第二個呼叫端做成什麼 | A 只做 Core 的公開組裝入口加跨平台測試；B 另外做一個能在 Linux 執行的 CLI 程式 | A。B 段範圍是「Core 能獨立運行」，CLI 是新產品，等 B 段結束再另外決定 |
| 3 | App 的屬性轉接要拿多少 | A 全拿掉，畫面直接觀察各 Store；B 只拿 3b 之後沒人用的，其餘記進 Mac 端 TODO | B。轉接只在 App 內，不影響 Core 獨立；全拿掉要改很多畫面，風險和 B 段目標不成比例 |
| 4 | Core 再匯出的型別別名 | A 保留，改寫成正式公開介面並拿掉「過渡」說法；B 刪掉，外部客戶端改 import 子模組 | A。刪掉會打破外部客戶端，對 Core 獨立沒有幫助 |
| 5 | Core 裡的 Mac 專屬慣例 | A `LoginScript` 搬到 Mac 宿主，`/Applications` 查找留著並記進 TODO；B 全部搬走；C 都不動 | A。`LoginScript` 只有 App 在用，搬走小又安全；查找路徑在 Linux 找不到會正確拒絕，等 Windows 換核（#386）再處理 |
| 6 | #306 的整串審查對哪個基準 | A 改成 06b37de；B 維持 be706a6 | A。**這是新的決定，不是照之前的話。** 2026-12-18 改用 06b37de 時，TODO「B．獨立交付 Core」段的調整行刻意寫「#306 的整串審查仍對 be706a6」。若改成 A，be706a6 只在判斷「是不是這串造成的」時參考，TODO 那一行要跟著改 |

## 5. 沒查的部分

- 本頁只讀程式碼和文件，沒有建置、沒有跑任何測試。
- 沒逐一讀每個 App Store 有沒有其他繞過 Core 的寫入入口，只用搜尋找了一輪。
- 提交 `Package.resolved` 後 SwiftPM 在 Mac 的行為沒實測。
- 沒讀 #288 技術路線審查原文，「雙寫」的原意靠 #286 的文字推論。
- PR 3a 的型別要包多少房間、怎麼切，要等實作者看完組裝細節再定。
