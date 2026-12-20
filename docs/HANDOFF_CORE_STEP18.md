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
  - Mac 端用 [`MacReplayHost`](../macos/Tests/AIROOMNativeTests/MacReplayHost.swift)，無畫面端用 [`CoreReplayHost`](../macos/Tests/AIROOMCoreTests/CoreReplayHost.swift)（［調整 Claude 2026-12-19 21:44 +08:00］PR 2 起從 `Tests/HeadlessReplayTests/` 搬到這裡）。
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
  - ［調整 ZCode 2026-12-19 22:14 +08:00：這一點由 PR 3a 處理。Core 新增 [`WorkstationHost`](../macos/Sources/AIROOMCore/WorkstationHost.swift)，把組裝、`LaunchSequence`、還原、全部中止和結束提醒搬進 Core；房間的 engine 以 public 屬性露出，工位給一組和 `HeadlessDeskHost` 相同的方法。情境測試 `AIROOMCoreTests.WorkstationHostTests` 用一般的 `import AIROOMCore` 從啟動跑到結束，Mac、Linux、Windows 都會跑。App 自己的組裝還在，PR 3b 改用。說明見 [WorkstationHost.md](verification/WorkstationHost.md)。］
- **`WorkbenchModel` 還有轉送：** 它把子物件的 `objectWillChange` 轉給舊畫面（`WorkbenchModel.swift` 約 143 行的註解寫「while these property bridges exist」）。這屬於 UI 端，要不要算進「過渡期替代入口」，請在盤點時判斷。
- **非 Mac 建置設定還沒定（[#374](https://github.com/GangeWang/AI-Room-Native/issues/374)，#380 已併入）：**
  - repo 沒有 `Package.resolved`，非 Mac 的 swift-asn1 版本沒鎖。
  - `AIROOMFiles/Package.swift` 用 `#if os(Linux)` 判斷的是建置機器，不是目標平台。
  - 規劃 18 決定建置方式時一起處理。
- **規劃 03 的 16 點固定基準只在 Mac 重播過：** `DeskReplayTests` 和 `FakeCLIRunner` 放在只在 Mac 建置的 `AIROOMNativeTests`；`test-headless.sh` 把它們複製到臨時套件，靠 `otool` 和 `.xctest/Contents/MacOS` 檢查，只能在 Mac 跑。兩個宿主都在同一台 Mac 跑，Linux 沒有重播過。
  - ［調整 ZCode 2026-12-19 21:17 +08:00：這一點由 PR 2 處理。共用案例和 `FakeCLIRunner` 現在在 `AIROOMCoreTests` 也有一份逐位元組相同的檔案，`CoreReplayHost` 搬進 `AIROOMCoreTests`，所以 Core 宿主的 16 點重播是正式測試 `AIROOMCoreTests.DeskReplayTests`，Mac、Linux、Windows 的整套 `swift test` 都會建置並執行，Linux CI 另外確認五個名稱有列出來。`test-headless.sh` 只剩 Mac 的連結檢查。三平台的實際結果以 PR 的紀錄為準。］
- **「過渡期雙寫」的原意還沒確認：** 沒找到同一份資料寫到兩個地方的存檔路徑，只找到雙重通知（`ArchiveState`、`ActivityState` 的單一槽 `onWillChange`，`WillChangeObservers.send(legacy:)` 每次先叫它再叫訂閱者）和替代入口（`ExecutionServices.swift`、`PlatformServices.swift` 的 `public typealias` 再匯出、只剩直播身體在用的 `AgentSession.sendAndWait`）。把這兩樣當成「雙寫」是推論，PR 4 動工前要先確認原意。

## 建議步驟

［調整 Claude 2026-12-19 18:30 +08:00：依規劃 thread 的實作計畫（已關閉的 #393，`docs/plans/Core286-Plan18.md`）改成 6 個 PR，和擁有者看過的拆法一致。］每一步一個 PR，合了再開下一個。重構和修錯分開。

1. **PR 1　建置鎖版本（修建置設定，不改程式行為）：**
   - 依決定 1 處理 #374：提交 `Package.resolved`，先實測 Mac 會不會改寫。#380（已併入 #374）改成目標無條件宣告、相依寫 `.when(platforms: [.linux])`，C 檔用 `#ifdef __linux__` 包起來。
   - Linux CI 加 AIROOMCore 的 Release 建置。
   - 驗收：Linux Debug、Release 都過，全量結果不變；Mac 建置後 `git status` 乾淨。
2. **PR 2　03 固定基準變成跨平台的正式測試（只動測試）：**
   - 共用案例和 `FakeCLIRunner` 搬到 Linux 也會建置的測試目標，Mac 用 `MacReplayHost`、Core 用 `CoreReplayHost`，同一份 `desk-replay.json`。
   - Linux CI 跑 Core 宿主的重播；`test-headless.sh` 保留 Mac 的連結檢查。
   - 搬目標會改測試全名，要附舊名對新名的對照表，或保留原名。
   - ［調整 ZCode 2026-12-19 21:17 +08:00：實作時保留原名，所以沒有改名對照表。Mac 宿主的案例離不開 `AIROOMNativeTests`（要 `WorkbenchModel`），而同一個原始檔只能屬於一個目標：用符號連結的話，沒開 symlink 的 Windows checkout 會拿到文字檔；讓測試目標相依另一個測試目標的話，SwiftPM 6.4 可以建置，但相依的那個 bundle 會把對方的測試再跑一次（用小套件實測）。所以 `DeskReplayTests.swift`、`FakeCLIRunner.swift` 在 `AIROOMNativeTests` 和 `AIROOMCoreTests` 各一份，`ArchitectureBudgetTests` 比對兩份逐位元組相同。名稱：`AIROOMNativeTests.DeskReplayTests` 5 個和無畫面套件的 `HeadlessReplayTests.DeskReplayTests` 5 個都不變；新增 `AIROOMCoreTests.DeskReplayTests` 5 個（Mac、Linux、Windows 的整套測試）和 `AIROOMNativeTests.ArchitectureBudgetTests.testSharedDeskReplayFilesAreIdenticalInBothTestTargets`（只在 Mac）。PR 5 的兩個宿主對照用 `AIROOMNativeTests.DeskReplayTests` 和 `AIROOMCoreTests.DeskReplayTests` 這兩組。］
3. **PR 3a　Core 新增完整工作站入口（新型別，不動 App）：**
   - 組好存檔、工作狀態、工位、茶歇室、圓桌、新舊專案、指揮室、直播和排程；外部服務全部注入（執行器、存檔、舞台和 OBS、時鐘、家目錄、環境變數）。
   - 用測試替身從啟動跑到結束：開題、送出、停下、全部中止、還原與確認、取消後只在記憶體、結束提醒。Mac 和 Linux CI 都跑。
   - 入口不得匯入 AIROOMNative 或 Apple 轉接器；直播用現有的舞台替身，不接真實 VTS 或 OBS。
   - ［調整 ZCode 2026-12-19 22:14 +08:00：實作時的決定，給 3b 和審查。(1) 房間的 engine 本來就是 public，直接以屬性露出，不寫轉發 facade（只有一個實作的抽象）；工位的編輯協調器是 package，所以 `WorkstationHost` 給工位一組方法，`DeskComposer`、`WorkstationSettings`、`QuitConfirmation` 改成 public。(2) `LiveSession` 多一個 `show(…)`：直播 engine 可以吃協定型別的舞台和 OBS（`LiveStagePerforming`、`LiveBroadcasting`），排練控制仍要真正的導播；原本的 init 不變，App 不動。(3) `WorkstationServices.runner` 沒有預設值，因為正式的 `CLIProcessRunner()` 在 Apple 轉接器裡；`home`、`environment` 目前只送到啟動時的帳號探測，執行器自己的查找留給 PR 4 的平台介面。(4) 3b 要用的 package 存取：`state`、`activity`、`desk`、`loungeSession`、`projectSession`、`members`；`composer` 參數讓 App 傳自己的 `ArchiveStore`。畫面狀態（圓桌和專案目前看哪一個、各房間草稿、更新提醒、成員圖片）留在 App，App 需要掛鉤時在 3b 加。(5) 並存期間 `WorkbenchModel.canRestore` 和 `WorkstationHost.canRestore` 各算一次，改一個要同時改另一個。］
4. **PR 3b　App 改用同一個入口（重構，行為不變）：**
   - `WorkbenchModel` 透過 3a 的型別取得各房間，`WorkbenchLaunchSteps`、`WorkbenchRestoreHost` 只留 App 自己的部分。
   - 啟動、還原重載、全部中止的順序逐行對照 main；Mac 全量逐名不變，OBS 本機錄影一次。
   - ［補充 Codex 2026-12-20 06:25 +08:00］3b 已在分支 `codex/core-286-app` 實作，基準為 #398 合併點 `2569c36`。Mac 已改由 WorkstationHost 組裝和判斷能否還原，上述「兩邊並存」僅描述 3a。驗證與重跑見 [3b 紀錄](verification/WorkstationApp286/README.md)。
5. **PR 4　拿掉過渡期留下的東西（重構）：**
   - 動工前先確認「過渡期雙寫」的原意（見現況）。
   - 拿掉 `onWillChange` 單一槽和 `send(legacy:)`；App 轉接屬性全部拿掉（決定 3）；型別別名保留並改寫成正式介面（決定 4）；Mac 專屬寫法改成依系統分支（決定 5）；`sendAndWait` 的呼叫端改用 `sendAndAwaitTurn`。
   - SwiftUI 畫面靠 `objectWillChange` 更新，轉接拿錯單元測試抓不到，要在 Mac 實機把各頁看一輪。轉接全拿掉範圍較大，可再拆成「Core 雙重通知和型別別名」「App 轉接屬性」「平台分支」幾個 PR。
   - ［補充 Codex 2026-12-20 09:46 +08:00］#399 合併點 `f67bf10` 後分批處理。4A 移除 Core 雙重通知、直播布林等待和 DeskStore 舊載入入口，保留型別別名。未查到要移除的第二條存檔寫入路徑。外部 API 遷移、Windows 測試替身與逐案驗證見 [4A 紀錄](verification/CoreCleanup286/README.md)。4B 接 App 直接觀察各 Store 和八頁刷新，4C 接各平台登入、查找與環境來源。#286 保留至 PR 5。
   - ［補充 Codex 2026-12-20 11:18 +08:00］4B 以 #400 合併點 `be05708` 為基準，移除 WorkbenchModel 的屬性及變更轉送。X4、八頁實機畫面、三平台和 OBS 結果見 [4B 紀錄](verification/WorkbenchStores286/README.md)。下一批 4C 處理平台分支。封存前評估 #400 提到的取消 API 與舊測試名稱對照。
   - ［補充 Codex 2026-12-20 13:27 +08:00］4C 以 #401 合併點 `393633f` 為基準。已將 CLI 查找、登入指令及家目錄與環境來源按主機分開。Windows 暫時拒絕 CLI 查找與產生登入檔，原生支援留 #386、#389。見 [4C 三平台逐名結果、反向驗證與 OBS 實錄摘要](verification/CLIPlatform286/README.md)。第 5 批再驗兩個宿主、封存證據，並依 4A、4B 交接檢視訂閱取消介面與舊測試名稱對照。
6. **PR 5　交付驗收和封存（只加文件和測資）：**
   - 兩個宿主在 Mac 和 Linux 各自重播 16 點、取消和事件；舊存檔在 Linux 讀得回；冷啟動；Mac OBS 本機錄影；SwiftPM 外部消費端 Debug、Release。
   - 封存版本、測資 SHA-256、重跑步驟、未驗項目和兩個宿主的行為差異表，整理 #235–#237 和 #306–#308 要用的證據。
   - 這個 PR 寫 `Closes #286`，之後才進 #306–#308。沒測到的分開列出，例如 Windows、ReFS（#382）、真實模型、VTS 實例、正式推流。

   - ［驗證 Codex 2026-12-20 14:29 +08:00］第 5 批以 `ed1b22c` 驗交付。見[宿主對照與未驗範圍](verification/Delivery286/README.md)、[重跑步驟](verification/Delivery286/Rerun.md)與[不變量和總驗收交接](verification/Delivery286/Review.md)。App 入口在 Mac 驗，兩種無畫面 Core 入口在 Mac、Linux 和 Windows 的 Swift 測試套件驗。Windows 完整宿主仍由 #391 追蹤。#306–#308 仍須各自驗收。

## 已定案的六點

［調整 Claude 2026-12-19 18:47 +08:00：柑橘 2026-12-19 18:46 回覆，以下六點已定案，取代原本的「待柑橘決定」表。］

| # | 問題 | 柑橘的決定 | 落在哪個 PR |
| --- | --- | --- | --- |
| 1 | swift-asn1 怎麼鎖（#374） | 照建議：提交 `macos/Package.resolved`。PR 1 先實測 Mac 建置會不會改寫或刪掉這個檔；會的話改成在 AIROOMCrypto 的套件設定寫死 swift-asn1 版本 | PR 1 |
| 2 | 第二個呼叫端做成什麼 | 只做 Core 的公開入口加跨平台測試，先做到 Core 獨立。Linux CLI 等 B 段結束再做 | PR 3a |
| 3 | App 的轉接屬性拿多少 | **全部拿掉**，盡量保持 App 乾淨，畫面直接觀察各 Store | PR 4 |
| 4 | Core 重新匯出的型別別名 | 保留，改寫成正式公開介面，拿掉「過渡」說法；`test-swiftpm-consumers.sh` 照樣要過 | PR 4 |
| 5 | Core 裡只適用 Mac 的寫法 | 做成**依系統分支**：偵測在什麼系統下用什麼方法（見下面說明） | PR 4 |
| 6 | #306 的整串審查對哪個基準 | 照 A 段新基線，改成 **06b37de**。06b37de 之前由 #333（be706a6..53696cb 完整審查）和 A 段三方簽核涵蓋，#306 報告要寫明前半段引用這兩份；be706a6 只在判斷「是不是這串造成的」時參考 | #306 |

**第 1 點的實測（PR 1）：**［調整 Claude 2026-12-19 20:26 +08:00］
- Mac 建置不會改寫或刪掉 `macos/Package.resolved`：resolve、全量測試、打包前後雜湊都相同。
- 但只要有這個檔，Mac 就會照釘選把 swift-crypto 和 swift-asn1 下載到 `.build/checkouts`。只下載、不編譯，新環境約多 26 MB。
- 有全域快取時，斷網照樣能建置。沒有快取又斷網時，Mac 建置會失敗。
- 柑橘 2026-12-19 看過後決定照原案提交，理由是用這些 AI 工具時一定有網路。所以 PR 1 沒有改成寫死版本。
- `test-workspace.sh` 這類 CI 自組的臨時套件、單獨測 AIROOMCrypto、外部 SwiftPM 使用者，都不讀這個檔，swift-asn1 在這些地方仍會浮動。

**第 3 點的風險：** SwiftUI 畫面靠 `objectWillChange` 刷新，轉接拿錯時畫面不更新，單元測試抓不到。PR 4 除了 Mac 全量，還要在 Mac 實機把各頁看一輪（工位、茶歇室、圓桌、排程、專案、指揮室、直播、設定），並在 PR 寫下看過哪些頁、怎麼操作。

**第 5 點的做法（柑橘的方向，介面切法由實作者提案）：**
- Core 定一個平台介面，涵蓋登入指令檔（現在的 `LoginScript`）、執行檔查找（現在寫死的 `/Applications/*.app`）、家目錄和環境變數這類只在某個系統成立的寫法。
- 每個平台各一份實作，依目前系統選用。可以用編譯期 `#if os()`，也可以由宿主注入；照 repo 現有的做法，例如 AIROOMFiles 的 `POSIXWorkspaceRoot`（Mac、Linux）和 `WindowsWorkspaceRoot`（Windows）各一份。
- Mac：搬現有的 `LoginScript` 和 `/Applications` 查找，行為不變。
- Linux：寫對應的實作（例如從 `PATH` 找執行檔、Linux 的登入指令檔寫法）；做不到的功能回明確的「不支援」，不可用空實作假裝成功。
- Windows：先回明確的「不支援」，真正的實作留給 #386（掛在 #391）。
- 切法（一個介面還是按功能拆幾個、編譯期還是注入）由實作者在 PR 4 提案，附 SOLID 說明。

## 每個 PR 都要做到

- 動工前在 #286 留言認領，格式照 TODO.md 開頭的規則。
- 累積差異對 `06b37de` 檢查不變量 I1–I24，並寫 SOLID 逐條檢查。
- 測試：
  - 不刪斷言、不新增跳過。
  - Mac 全量、無畫面重播和 Linux CI 都要過，結果和 main 逐名比對，名稱不能消失，結果不能退步。
  - 架構預算只能加嚴。
- 存檔格式和現有操作行為不變。必要的修錯另外開 PR。
- PR 寫 `Refs #286`，只有最後一個把規劃 18 全部做完的 PR 才寫 `Closes #286`，並在同一個 PR 把 TODO 的 #286 移到「已完成」。
- #306 照決定 6 對 06b37de；報告前半段引用 #333 和 A 段三方簽核。

## 建議先讀

- [#286 原文](https://github.com/GangeWang/AI-Room-Native/issues/286)和 TODO.md 的 #286 項目（含規劃 17 的驗證紀錄）
- [HeadlessDesk.md](verification/HeadlessDesk.md)、[AppCore215.md](verification/AppCore215.md)、[LaunchSequence.md](verification/LaunchSequence.md)、[HANDOFF_MAC.md](HANDOFF_MAC.md)
- [規劃 17 實測紀錄](verification/Core286/README.md)、[A 段基線](verification/ABaseline/README.md)
- [invariants.md](../invariants.md)
