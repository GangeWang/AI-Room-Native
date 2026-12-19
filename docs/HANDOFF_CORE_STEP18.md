# #286 規劃 18 交接：替換呼叫端、封存基準和交付驗收

［新增 Claude 2026-12-19 18:09 +08:00］給下一位接 [#286](https://github.com/GangeWang/AI-Room-Native/issues/286) 的工作者。這份只是計畫，沒有改程式。內容依 #286 的規劃 18 原文、擁有者的決定和 main [`2a90076`](https://github.com/GangeWang/AI-Room-Native/commit/2a9007636391260e2eab79b32c6824454b476c66) 的程式整理。「現況」一節是讀程式看到的，動工前請自己再確認一次。

## 範圍

B 段只做到「Core 能獨立運行」。這是擁有者 2026-12-19 定的：

- **在範圍內：** 規劃 18 的兩項（見下面原文），以及 B 段結束時的 [#306](https://github.com/GangeWang/AI-Room-Native/issues/306)、[#307](https://github.com/GangeWang/AI-Room-Native/issues/307)、[#308](https://github.com/GangeWang/AI-Room-Native/issues/308) 三張總驗收要用的證據。
- **不在範圍內：**
  - Windows 宿主。#386–#389 由 [Windows 換核總表 #391](https://github.com/GangeWang/AI-Room-Native/issues/391) 另外排。
  - 「等外部協助」那一段（GLM、Kimi、額度少的帳號）。
  - ZCode 只做離線檢查。
- **總驗收不代簽：** #306–#308 由實際驗收的人各自簽。這一批只整理證據，不替人簽。

#286 規劃 18 原文：

> - 用第二個無 UI 呼叫端跑完整情境，移除過渡期的雙寫、替代入口和 UI 物件依賴。凍結可重跑測資與比較方法，整理 #235–#237 所需的版本和證據。
> - 從無 UI 的乾淨目標完成啟動到結束。兩個宿主各自比對 03 的固定資料、取消與事件。驗舊資料、冷啟動和本機影片，將未能實測的部分留在報告。
>
> 注意事項：完成共用邊界後再評估 Windows 接法。三張總驗收仍分別由實際驗收者簽核，這一批不代簽。

## 現況（main `2a90076`）

### 已經有的

- **規劃 17 完成（#390）：**
  - Core 可以在 Linux 獨立建置。
  - Linux CI 會跑完整的 `swift test`，結果必須通過（948 通過，9 項外部服務跳過）。
  - `Scripts/check-core-graph.py` 在 Mac、Linux 和無畫面重播都會檢查正式產品和測試的相依圖。
- **無畫面呼叫端只有工位：** [`HeadlessDeskHost`](../macos/Sources/AIROOMCore/HeadlessDeskHost.swift) 涵蓋載入、草稿、送出、停止、還原和還原確認。
  - Mac 端用 [`MacReplayHost`](../macos/Tests/AIROOMNativeTests/MacReplayHost.swift)，無畫面端用 [`CoreReplayHost`](../macos/Tests/HeadlessReplayTests/CoreReplayHost.swift)。
  - 兩者跑同一份 [`DeskReplayTests`](../macos/Tests/AIROOMNativeTests/DeskReplayTests.swift) 和[固定資料](../macos/Tests/Fixtures/desk-replay.json)。
  - 接入方式見 [HeadlessDesk.md](verification/HeadlessDesk.md)。
- **App 端不直接寫存檔：**
  - [`SharedStateBridgeTests`](../macos/Tests/AIROOMNativeTests/SharedStateBridgeTests.swift) 確認 `WorkbenchModel.archive`、`ArchiveStore.archive` 和各種執行中狀態在 App 端都是唯讀。
  - 存檔寫入點都在 Core：ArchiveState 73/75/79/129、LaunchSequence:45、BackupCenter:58/77/86/87（不變量 I2）。
- **對照基準：**
  - [A 段基線](verification/ABaseline/README.md)（`06b37de`），共 1,508 個測試名稱。
  - [規劃 17 的逐名對照](verification/Core286/cases.tsv)。

### 還沒有的（推論，動工前確認）

- **房間、圓桌、排程、專案、直播、全部中止沒有無畫面入口：** 這些流程目前靠 AIROOMNative 的 `LoungeStore`、`RoundtableStore`、`AutomationStore`、`ProjectFlowStore`、`LiveStore`、`CommandRoomStore` 組裝 Core 服務，測試也在 `AIROOMNativeTests`。所以「第二個無 UI 呼叫端跑完整情境」目前只做到工位。
- **`WorkbenchModel` 還有轉送：** 它把子物件的 `objectWillChange` 轉給舊畫面（`WorkbenchModel.swift` 約 143 行的註解寫「while these property bridges exist」）。這屬於 UI 端，要不要算進「過渡期替代入口」，請在盤點時判斷。
- **非 Mac 建置設定還沒定（[#374](https://github.com/GangeWang/AI-Room-Native/issues/374)，#380 已併入）：**
  - repo 沒有 `Package.resolved`，非 Mac 的 swift-asn1 版本沒鎖。
  - `AIROOMFiles/Package.swift` 用 `#if os(Linux)` 判斷的是建置機器，不是目標平台。
  - 規劃 18 決定建置方式時一起處理。
- **規劃 03 的 16 點固定基準只在 Mac 重播過：** `DeskReplayTests` 和 `FakeCLIRunner` 放在只在 Mac 建置的 `AIROOMNativeTests`；`test-headless.sh` 把它們複製到臨時套件，靠 `otool` 和 `.xctest/Contents/MacOS` 檢查，只能在 Mac 跑。兩個宿主都在同一台 Mac 跑，Linux 沒有重播過。
- **「過渡期雙寫」的原意還沒確認：** 沒找到同一份資料寫到兩個地方的存檔路徑，只找到雙重通知（`ArchiveState`、`ActivityState` 的單一槽 `onWillChange`，`WillChangeObservers.send(legacy:)` 每次先叫它再叫訂閱者）和替代入口（`ExecutionServices.swift`、`PlatformServices.swift` 的 `public typealias` 再匯出、只剩直播身體在用的 `AgentSession.sendAndWait`）。把這兩樣當成「雙寫」是推論，PR 4 動工前要先確認原意。

## 建議步驟

［調整 Claude 2026-12-19 18:30 +08:00：依規劃 thread 的實作計畫（已關閉的 #393，`docs/plans/Core286-Plan18.md`）改成 6 個 PR，和擁有者看過的拆法一致。］每一步一個 PR，合了再開下一個。重構和修錯分開。

1. **PR 1　建置鎖版本（修建置設定，不改程式行為）：**
   - 依決定 1 處理 #374。#380（已併入 #374）改成目標無條件宣告、相依寫 `.when(platforms: [.linux])`，C 檔用 `#ifdef __linux__` 包起來。
   - Linux CI 加 AIROOMCore 的 Release 建置。
   - 驗收：Linux Debug、Release 都過，全量結果不變；Mac 建置後 `git status` 乾淨。
2. **PR 2　03 固定基準變成跨平台的正式測試（只動測試）：**
   - 共用案例和 `FakeCLIRunner` 搬到 Linux 也會建置的測試目標，Mac 用 `MacReplayHost`、Core 用 `CoreReplayHost`，同一份 `desk-replay.json`。
   - Linux CI 跑 Core 宿主的重播；`test-headless.sh` 保留 Mac 的連結檢查。
   - 搬目標會改測試全名，要附舊名對新名的對照表，或保留原名。
3. **PR 3a　Core 新增完整工作站入口（新型別，不動 App）：**
   - 組好存檔、工作狀態、工位、茶歇室、圓桌、新舊專案、指揮室、直播和排程；外部服務全部注入（執行器、存檔、舞台和 OBS、時鐘、家目錄、環境變數）。
   - 用測試替身從啟動跑到結束：開題、送出、停下、全部中止、還原與確認、取消後只在記憶體、結束提醒。Mac 和 Linux CI 都跑。
   - 入口不得匯入 AIROOMNative 或 Apple 轉接器；直播用現有的舞台替身，不接真實 VTS 或 OBS。
4. **PR 3b　App 改用同一個入口（重構，行為不變）：**
   - `WorkbenchModel` 透過 3a 的型別取得各房間，`WorkbenchLaunchSteps`、`WorkbenchRestoreHost` 只留 App 自己的部分。
   - 啟動、還原重載、全部中止的順序逐行對照 main；Mac 全量逐名不變，OBS 本機錄影一次。
5. **PR 4　拿掉過渡期留下的東西（重構）：**
   - 動工前先確認「過渡期雙寫」的原意（見現況）。
   - 拿掉 `onWillChange` 單一槽和 `send(legacy:)`；依決定 3、4、5 處理 App 轉接屬性、型別別名和 `LoginScript`；`sendAndWait` 的呼叫端改用 `sendAndAwaitTurn`。
   - SwiftUI 畫面靠 `objectWillChange` 更新，轉接拿錯單元測試抓不到，要在 Mac 實機看一輪。
6. **PR 5　交付驗收和封存（只加文件和測資）：**
   - 兩個宿主在 Mac 和 Linux 各自重播 16 點、取消和事件；舊存檔在 Linux 讀得回；冷啟動；Mac OBS 本機錄影；SwiftPM 外部消費端 Debug、Release。
   - 封存版本、測資 SHA-256、重跑步驟、未驗項目和兩個宿主的行為差異表，整理 #235–#237 和 #306–#308 要用的證據。
   - 這個 PR 寫 `Closes #286`，之後才進 #306–#308。沒測到的分開列出，例如 Windows、ReFS（#382）、真實模型、VTS 實例、正式推流。

## 待柑橘決定

［新增 Claude 2026-12-19 18:30 +08:00］以下六點擁有者還沒回覆，「建議」欄是規劃 thread 的意見，不是定案。接手前先看擁有者的回覆。

| # | 問題 | 選項 | 建議 |
| --- | --- | --- | --- |
| 1 | swift-asn1 怎麼鎖（#374） | A 提交 `macos/Package.resolved`；B 只在驗證文件記版本；C 在 AIROOMCrypto 的套件設定寫死 swift-asn1 版本 | A。Linux、Windows 每次拿到一樣的版本。PR 1 要先實測 Mac 建置會不會改寫這個檔；會的話改用 C |
| 2 | 第二個呼叫端做成什麼 | A 只做 Core 的公開入口加跨平台測試；B 另外做一個 Linux 可執行的 CLI | A。B 段範圍是 Core 能獨立運行，CLI 是新產品，等 B 段結束再決定 |
| 3 | App 的轉接屬性拿多少 | A 全拿掉，畫面直接觀察各 Store；B 只拿 PR 3b 之後沒人用的，其餘記進 Mac 端 TODO | B。轉接只在 App 內，不影響 Core 獨立；全拿掉要改很多畫面 |
| 4 | Core 重新匯出的型別別名 | A 保留，改寫成正式公開介面並拿掉「過渡」說法；B 刪掉，外部客戶端改 import 子模組 | A。刪掉會打破外部客戶端（`test-swiftpm-consumers.sh` 刻意驗這點），對 Core 獨立沒幫助 |
| 5 | Core 裡只適用 Mac 的寫法 | A 只把 `LoginScript` 搬到 Mac 宿主，`/Applications` 查找留著並記進 TODO；B 全部搬走；C 都不動 | A。`LoginScript` 只有 App 在用，搬走小又安全；查找路徑在 Linux 找不到會正確拒絕 |
| 6 | #306 的整串審查對哪個基準 | A 改成 06b37de；B 維持 be706a6（A 段基線文件和 TODO「B．獨立交付 Core」段的調整行目前的寫法） | A。**這是新的決定，不是照之前的話。** 2026-12-18 改用 06b37de 時，TODO 刻意寫「#306 的整串審查仍對 be706a6」。若選 A，TODO 那一行和 A 段基線文件要跟著改 |

## 每個 PR 都要做到

- 動工前在 #286 留言認領，格式照 TODO.md 開頭的規則。
- 累積差異對 `06b37de` 檢查不變量 I1–I24，並寫 SOLID 逐條檢查。
- 測試：
  - 不刪斷言、不新增跳過。
  - Mac 全量、無畫面重播和 Linux CI 都要過，結果和 main 逐名比對，名稱不能消失，結果不能退步。
  - 架構預算只能加嚴。
- 存檔格式和現有操作行為不變。必要的修錯另外開 PR。
- PR 寫 `Refs #286`，只有最後一個把規劃 18 全部做完的 PR 才寫 `Closes #286`，並在同一個 PR 把 TODO 的 #286 移到「已完成」。
- #306 的基準照「待柑橘決定」第 6 點的結果；在擁有者決定之前，仍依 A 段基線文件對 be706a6。

## 建議先讀

- [#286 原文](https://github.com/GangeWang/AI-Room-Native/issues/286)和 TODO.md 的 #286 項目（含規劃 17 的驗證紀錄）
- [HeadlessDesk.md](verification/HeadlessDesk.md)、[AppCore215.md](verification/AppCore215.md)、[LaunchSequence.md](verification/LaunchSequence.md)、[HANDOFF_MAC.md](HANDOFF_MAC.md)
- [規劃 17 實測紀錄](verification/Core286/README.md)、[A 段基線](verification/ABaseline/README.md)
- [invariants.md](../invariants.md)
