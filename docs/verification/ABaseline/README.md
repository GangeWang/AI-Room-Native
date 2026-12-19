# A 段基線（B 段對照用）

**本基線接替 be706a6。** [be706a6](https://github.com/GangeWang/AI-Room-Native/commit/be706a6f25a0de86fd68589e3b4d41ec5d087e0b)（#158 合併點，2026-12-12）是 UI/Core 分離開工前的起點，A 段（替換 Mac UI）的累積差異、測試名單、[不變量](../../../invariants.md)和「既有問題」的判斷都以它為準。A 段在 [#361](https://github.com/GangeWang/AI-Room-Native/pull/361) 三方簽核、[#366](https://github.com/GangeWang/AI-Room-Native/pull/366) 修正驗收時發現的兩個問題後結束，B 段（獨立交付 Core）改以本頁的 06b37de 為準。

## 固定點

| 項目 | 值 |
|---|---|
| 提交 | [06b37de](https://github.com/GangeWang/AI-Room-Native/commit/06b37de4ff12bc829190e61c0458a0e7c4fa8fd2)（#366 合併點） |
| `macos` 樹 | `d5695eb1d3b880cce1ff2e97ebb76e025036f353` |
| `macos/Sources` 樹 | `f738b346d4fd96a1c35a25e1e18500b5425a6629` |
| `macos/Sources/AIROOMCore` 樹 | `4d0281b4ac05d7718fded9a2e9336a7e8aaa253a` |
| 發行版本 | macOS 0.6.0（`VERSION` 由下一個 PR 修改） |
| 主機 | macOS 27.3（26C60）arm64、Xcode 27.0（27A266a）、Swift 6.4 |

同樣的數字也整理在 [baseline.json](baseline.json)，方便程式比對。

本 PR 只加測試、測資和文件，`macos/Sources` 樹不變。0.6.0 的發行提交只改 `VERSION`，也應得到同一個 `macos/Sources` 樹。核對方式：

```bash
git rev-parse <提交>:macos/Sources
```

## 和 be706a6 的分工

- B 段的每個 PR 都拿 `06b37de..head` 的累積差異對照不變量清單，測試結果對照本頁的[逐名清單](cases.tsv)：名稱不可消失，結果不可退步。
- 審查找到既有問題時寫「06b37de 就有」，不再追溯到 be706a6。
- be706a6 起的舊紀錄（[FullReview-be706a6](../FullReview-be706a6.md)、[FinalReview-1722b7b](../FinalReview-1722b7b.md)、invariants.md 的原稿與異動紀錄）保留原樣。
- [#306](https://github.com/GangeWang/AI-Room-Native/issues/306)（B 段做完後對 be706a6 做整串審查）照原計畫保留，用來檢查整個分離工程的累積結果。
  - ［調整 Claude 2026-12-19 18:47 +08:00］柑橘 2026-12-19 決定 #306 改對 06b37de。06b37de 之前由 #333（be706a6..53696cb）和 A 段三方簽核涵蓋，#306 報告前半段引用這兩份；be706a6 只在判斷「是不是這串造成的」時參考。

## 基線內容

### 測試名單

[逐名清單](cases.tsv)共 1,508 個名稱。在本 PR 的工作樹執行：

| 批次 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| 預設全量（`swift test`） | 1,260 | 17 | 0 |
| 獨立無畫面（[test-headless.sh](../../../macos/Scripts/test-headless.sh)） | 231 | 0 | 0 |

- `924` 欄是 924 驗收時的預設全量結果，共 1,267 個名稱。這些名稱在本基線全部存在，結果逐項相同；跳過的也是同樣 17 項。
- 新增 10 個名稱：#366 的 8 個，加上本 PR 的 2 個（0.6.0 存檔）。
- be706a6 時是 770 個名稱。
- 16 個工位檢查點包含在 `DeskReplayTests`（Mac）和無畫面批次中，兩端都通過。

### 測資

| 檔案 | SHA-256 | 用途 |
|---|---|---|
| [desk-replay.json](../../../macos/Tests/Fixtures/desk-replay.json) | `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8` | 工位 16 個檢查點，Mac 與無畫面兩端各自重播（#279 規劃 03） |
| [interface-279.json](../../../macos/Tests/Fixtures/interface-279.json) | `458bbe0b8dfc453676bd8722b5faab269b0c7b1868b0f38d1f9558d20d2e8afb` | #279 介面盤點 |
| [legacy-state-0.2.49.json](../../../macos/Tests/AIROOMCoreTests/Fixtures/legacy-state-0.2.49.json) | `0d7ee362fcbf99b9816ddfa17ffdcfa4aeaa074eb59625cf4b6737e51d869a49` | 0.2.49 舊存檔 |
| [state-0.4.0.json](../../../macos/Tests/AIROOMCoreTests/Fixtures/state-0.4.0.json) | `b1d6783e73e1a020bbab817c4d7a2a7a01f3a555dedaa93a7a33fc95f98b3a96` | 0.4.0 存檔（#73） |
| [state-0.6.0.json](../../../macos/Tests/AIROOMCoreTests/Fixtures/state-0.6.0.json) | `74ea4d7fa8cf49bcc80da878cf4a7346bd41b5247ce1f3871f43e5915146e168` | **本次新增**，0.6.0 存檔 |

desk-replay.json 的雜湊和 [924 驗收](../MacASignoff/README.md)相同。

**0.6.0 存檔樣本**。以 0.4.0 樣本為底，用 06b37de 的型別加入 0.4.0 之後新增的兩個頂層欄位，0.4.0 原有的欄位逐值不變：

- `commandRooms`：一間已交付的指揮室（六種紀錄、完成與失敗的任務、七種核准原因與四種決定、核准快照、推送和 PR 的選擇與結果），一間停止後升級成專案的指揮室（等額度、中斷、取消、排隊四種任務），再加一間新版本寫入、狀態無法辨識的指揮室。
- `commandQuotaWaits`：一筆含執行器、重置時間、已可重試，另一筆三項都沒有。

[SavedStateCompatibilityTests](../../../macos/Tests/AIROOMCoreTests/SavedStateCompatibilityTests.swift) 讀回重點欄位，並把重新編碼的 JSON 和原檔逐值比對。讀得懂的房間如果解碼失敗，會被當成無法辨識而原樣保留，載入不會報錯，所以測試同時核對兩種房間的數量。

**反向驗證**。每次只改一處，跑 `SavedStateCompatibilityTests`，改完逐位元組還原：

| 改動 | 結果 |
|---|---|
| 0.6.0 樣本：已交付房間的狀態改成未知值 | 0.6.0 兩項失敗，0.4.0 兩項通過 |
| 0.6.0 樣本：`compareURL` 改名 | 0.6.0 兩項失敗 |
| Core：存檔時丟掉無法辨識的房間 | 只有 0.6.0 重新編碼失敗。0.4.0 樣本沒有指揮室，抓不到這種錯 |
| Core：預算解碼漏讀 `used` | 0.6.0 兩項失敗 |
| 0.4.0 樣本：`intervalMinutes` 改名 | 0.4.0 兩項失敗，確認抽出共用比對後仍然有效 |

還原後四項全過，`macos/Sources` 沒有差異。

**兩份樣本都沒覆蓋的欄位**。用反射走過解碼後的 0.4.0 樣本，有 71 個欄位是空集合或沒填，列在 [uncovered-fields.tsv](uncovered-fields.tsv)。例如成員頭像與關係、茶歇室舉手與會議狀態、排程的星期與單次時間。這些欄位 0.4.0 就有，0.6.0 樣本沿用 0.4.0 的內容，所以一樣留空。B 段動到存檔之前可以先補。

### 架構數字

和 [AGENTS.md](../../../AGENTS.md) 及 [ArchitectureBudgetTests](../../../macos/Tests/AIROOMNativeTests/ArchitectureBudgetTests.swift) 相同：

- macOS `WorkbenchModel`（含 extensions）：函式 42、實例屬性 28、`@Published` 3。
- Mac 原始檔最長 769 行（`StudioDesign.swift`），測試檔最長 1,150 行（`RecoveryTests.swift`）。
- Windows 六個基線檔的行數和 AGENTS.md 逐一相同。這次只核對行數，沒有建置 Windows。
- 相對 be706a6，`macos` 有 249 個路徑變更（+20,502／−1,904），共 345 個非合併提交、100 個合併提交。

### Linux

main 在 06b37de 的 [Linux Core](https://github.com/GangeWang/AI-Room-Native/actions/runs/50096473816) 中，套件與測試匯入檢查通過。允許失敗的診斷步驟 `swift build --target AIROOMCore` 有四個錯誤，是 B 段要先處理的範圍（#284、#285、#286）：

| 位置 | 缺少 |
|---|---|
| `PlatformServices.swift:58` | `SHA256Hashing` 的非 Apple 實作 |
| `PlatformServices.swift:61` | `ScopedFileAccess` 的非 Apple 實作 |
| `PlatformServices.swift:64` | `SpeechPlaying` 的非 Apple 實作 |
| `ZCodeTurnInput.swift:1` | `CoreGraphics` 模組 |

`SpeechPlaying` 也和 [#363](https://github.com/GangeWang/AI-Room-Native/issues/363) 換 TTS 引擎有關。

### 實機

- **924 三方驗收**。對象是 [e5eda54](https://github.com/GangeWang/AI-Room-Native/commit/e5eda54ac03b7f705470428bd701259555ae620f)，過程與證據見 [A 段候選版驗收](../MacASignoff/README.md)。
- **924 到 06b37de**。`macos` 只改了 #366 的三個 App 檔（`CompositionShortcut.swift`、`ProjectRoomView.swift`、`ProjectsView.swift`）和兩個測試檔。Core、Presentation、`WorkbenchModel` 和存檔格式都沒有變更。
- **#366 的驗證**：
  - Codex 的驗證見 [MacUI362-364](../MacUI362-364/README.md)。
  - Claude 的審查見 [#366 留言](https://github.com/GangeWang/AI-Room-Native/pull/366#issuecomment-7812088717)，在 TODO 的 #362、#364 底下都有記錄。
  - GangeWang 在 Codex 打包的預覽版上確認兩件事：三欄 ⌘＋數字鍵盤 Enter 和 ⌘＋主鍵盤 Enter 的表面行為一致；「舊版專案紀錄」彈窗的版面改善了。

### 未驗與保留

- [#363](https://github.com/GangeWang/AI-Room-Native/issues/363)：系統語音聽感不合格，要換引擎。
- [#365](https://github.com/GangeWang/AI-Room-Native/issues/365)：沒有測過注音以外的輸入法，已徵求協助。
- 預設跳過的 17 項中，有 4 項需要 ZCode 可供 AI Room 使用的帳號，只做了離線測試（見 [924 的跳過清單](../MacASignoff/skips.tsv)）。
- 這份基線沒有重跑 924 的實機項目（OBS 錄影、VTS、正式版三欄輸入），因為 924 到 06b37de 之間只改了 #366 的範圍。0.6.0 發版前的安裝核對另外記錄。
- Windows 不在本基線範圍。
