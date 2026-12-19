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

## 建議步驟

每一步一個 PR，合了再開下一個。重構和修錯分開。

1. **盤點（只寫文件）：**
   - 列出 AIROOMNative 每個 Store 裡除了顯示以外還有哪些邏輯，逐項標「搬到 Core」或「留在 UI」。
   - 標出「雙寫」「替代入口」「UI 物件依賴」的候選，附檔案和行號。
   - 先把這張表交給擁有者看，再動程式。
2. **補無畫面入口：**
   - 照 `HeadlessDeskHost` 的做法，替房間／圓桌／排程、專案、直播和全部中止補 Core 入口。可以擴充成一個工作站宿主，也可以分區塊各做一個，選一種並說明理由。
   - 入口不得匯入 AIROOMNative 或 Apple 轉接器；check-core-graph.py 和架構預算會擋。
   - 直播用現有的舞台替身（`PortableMediaTests` 和 `Scripts/test-media.sh` 的 MediaReplay 重播），不接真實 VTS 或 OBS。
3. **兩個宿主跑同一份情境：**
   - Mac App 和無畫面端從同一份固定資料跑：啟動 → 還原 → 工位 → 房間、圓桌、排程 → 專案 → 直播 → 全部中止 → 結束。
   - 比對存檔、取消和事件。
   - 寫下比較方法，凍結測資並記錄雜湊。
4. **移除過渡期程式：** 無畫面入口涵蓋之後，再拿掉步驟 1 標出的雙寫和替代入口。存檔格式和現有操作行為不變。
5. **定建置方式（#374）：** 提交 `Package.resolved`，或在文件記下驗證時的版本；AIROOMFiles 改用 `condition: .when(platforms: [.linux])` 或維持原樣並寫明理由。
6. **整理證據：**
   - 交給 #306–#308（以及 #235–#237 的對照）用：候選版本、測資雜湊、重跑指令、Mac 全量和無畫面結果。
   - 舊資料和冷啟動要實測。本機錄影比照規劃 17 的 OBS 做法。
   - 沒測到的分開列出，例如 Windows、ReFS（#382）、真實模型、VTS 實例、正式推流。

## 每個 PR 都要做到

- 動工前在 #286 留言認領，格式照 TODO.md 開頭的規則。
- 累積差異對 `06b37de` 檢查不變量 I1–I24，並寫 SOLID 逐條檢查。
- 測試：
  - 不刪斷言、不新增跳過。
  - Mac 全量、無畫面重播和 Linux CI 都要過，結果和 main 逐名比對，名稱不能消失，結果不能退步。
  - 架構預算只能加嚴。
- 存檔格式和現有操作行為不變。必要的修錯另外開 PR。
- PR 寫 `Refs #286`，只有最後一個把規劃 18 全部做完的 PR 才寫 `Closes #286`，並在同一個 PR 把 TODO 的 #286 移到「已完成」。
- #306 依 A 段基線文件的安排，仍對 be706a6 做整串審查；要不要改成 06b37de 等擁有者決定，這裡先不動。

## 建議先讀

- [#286 原文](https://github.com/GangeWang/AI-Room-Native/issues/286)和 TODO.md 的 #286 項目（含規劃 17 的驗證紀錄）
- [HeadlessDesk.md](verification/HeadlessDesk.md)、[AppCore215.md](verification/AppCore215.md)、[LaunchSequence.md](verification/LaunchSequence.md)、[HANDOFF_MAC.md](HANDOFF_MAC.md)
- [規劃 17 實測紀錄](verification/Core286/README.md)、[A 段基線](verification/ABaseline/README.md)
- [invariants.md](../invariants.md)
