# A 段最後核驗：Claude 的靜態部分

**終點 [1722b7b](https://github.com/GangeWang/AI-Room-Native/commit/1722b7b5240695ceb6e5d30fc0f8d45c37513123)（#352 合併後的 main），基線 [be706a6](https://github.com/GangeWang/AI-Room-Native/commit/be706a6f25a0de86fd68589e3b4d41ec5d087e0b)。** `macos` 樹是 `25a181e6c067a56e9acb446d94ba35485f4acd02`，和審 #352 時跑全量的 `39d49eb` 相同。

Claude 2026-12-16 19:33 +08:00 寫。A 段最後核驗由 Codex 和 Claude 分工：螢幕操作會互相搶鍵盤滑鼠，所以實機（#236）由 Codex 先驗，Claude 之後覆核。這份只涵蓋不需要螢幕的四項：

- 0：基線以來的留言與提交。
- 1：累積變化。
- 2：SOLID。
- 3：錯誤引用。

這段期間沒有跑會開視窗的測試，也沒有實機操作。上一份完整審查是 [FullReview-be706a6](FullReview-be706a6.md)，終點 `53696cb`。

## 結論

**沒有找到這串引入的新錯誤。** 另外找到兩件 be706a6 就有的問題，都已列入追蹤：

- [#353](https://github.com/GangeWang/AI-Room-Native/issues/353)：新開的雜項。
- [#347](https://github.com/GangeWang/AI-Room-Native/issues/347#issuecomment-7769150242)：在原單補充。

另外記了兩點給 B 段參考。

## 0. 基線以來的留言與提交

範圍：

- #158–#352 共 85 個 PR，172 則留言。扣掉 Codex 機器人的狀態罐頭後，實際內容有 76 則。
- 318 個非合併提交。#328 之後的提交訊息讀完整全文；之前的由 FullReview-be706a6 涵蓋，這次只核對標題。

追蹤結果：

- 開啟中的 37 張 issue 和 TODO 待辦一一對應，沒有缺漏，也沒有已結案卻仍留在待辦的。
- 留言裡要求後續處理的事項都有下落：
  - #175：PDF 頁面放大已修，PDFKit 已隔離（#262）。
  - #186：兩個附件問題已修（DeskMissingText、DeskTextBudget）。
  - #246、#249：外部貢獻，經 Codex 多輪審查才合併。#249 的四審 P2 在 `3bbbc6b` 修正，五審通過。
  - #320、#324–#328：提出的缺口已在 #321–#323、#329、#334 處理。
- Codex 機器人提過兩則 P1：
  - #175「PDF 檔案操作沒注入」：已改用 `PDFPageFiles` 注入，並有 `FakeFiles` 測試替身。
  - #257「刪除日誌的檔案操作沒注入」：程式還沒改。[#284](https://github.com/GangeWang/AI-Room-Native/issues/284) 規劃 14 已點名 `ProjectDeletionJournal`，屬於 B 段。

## 1. be706a6 → 1722b7b 的變化

**規模**

- 411 個提交（318 個非合併、93 個合併）。2026-12-12 起有 73 張 issue 結案。
- 361 檔，+42,918／−1,934。`windows/` 沒有改動。

| 範圍 | 檔案 | 增加 | 刪除 |
|---|---:|---:|---:|
| `macos/Sources` | 135 | 5,934 | 1,616 |
| `macos/Tests` | 101 | 12,796 | 243 |
| `docs` | 114 | 22,519 | 61 |

- Swift 檔：Core 從 117 增為 148，App 從 50 增為 67。新增 `AIROOMPresentation`、`AIROOMApplePDF` 各 1 檔。
- 程式行數：Core 從 23,158 增為 26,126，App 從 10,726 增為 11,843。

**測試**

- 靜態名稱：be706a6 有 770 個，現在 1,231 個。原有名稱全部保留。
- `XCTSkip` 呼叫：前後都是 15 處。
- `39d49eb` 全量：1,214 通過、17 跳過、0 失敗。17 個跳過的名稱和基線相同。
- #328 之後刪除的 42 行斷言，抽查都是搬移，或從比對文字改成比對事件。同期新增 2,810 行斷言。

**重做 FullReview 的檢查（終點 1722b7b）**

- 存檔旗標：寫 `storageAvailable`、`memoryOnly` 的只剩 Core 的 LaunchSequence、BackupCenter、ArchiveState。App 沒有任何寫入點（I2）。
- 還原入口：`BackupCenter.replace/confirm/cancel` 只由 WorkbenchModel 和 HeadlessDeskHost 呼叫。
- App 不再直接改存檔：
  - 找不到 `archive.x =` 這類寫法。
  - 原本在 SettingsView 的 `updateSettings` 閉包已移到 Core 的 `WorkstationSettings`。
- 房間目標（I23）：只剩 `LoungeStore.roomID(_:)` 一處，而且只在省略 ID 時才用目前選取。
- #328 之後新增的 Core 入口開頭都有權限檢查：`deleteSchedule`、`pickReference`，以及 `submitImage`（經 `availableMember` 檢查存檔狀態）。
- 沒有呼叫者的函式：一個都沒有。名單上只剩 `dismantleNSView`，那是 SwiftUI 框架會自己呼叫的。
- 用中文字串比對當流程控制：只有三處，be706a6 都已存在：
  - 搜尋框的導覽。
  - 直播觀眾暱稱的「觀眾」。
  - 專案審查回覆的備援解析，見下面的 F1。

**新找到的（靜態推論，be706a6 就有）**

| 編號 | 內容 | 影響 | 追蹤 |
|---|---|---|---|
| F1 | `ProjectFlowEngine.parseReview` 遇到不是 JSON 的回覆時，用 `text.contains("通過")` 判斷。「不通過」「未通過」也含「通過」。這條備援路徑沒有測試。 | 審查者用文字回覆不通過時，任務會被當成驗收通過。程式路徑可以確定；模型多常不回 JSON 沒有測過。 | [#353](https://github.com/GangeWang/AI-Room-Native/issues/353) |
| F2 | VTS 骨架除錯列的兩句錯誤訊息（`VTubeStudio.lastUnmatchedError`，第 404、437 行）由 Core 組成中文。 | 英文介面也顯示中文。只出現在直播頁打開 AI 骨架時的除錯列。#347 說「補英文只需改 Presentation」，對這兩句不成立。 | [#347 補充](https://github.com/GangeWang/AI-Room-Native/issues/347#issuecomment-7769150242) |

## 2. SOLID

**S（單一職責）**

- WorkbenchModel 從 48 個函式、29 個實例屬性減為 42、28，@Published 維持 3。架構測試以等號鎖定這三個數字。
- App 的 Store 都很薄，最大的是 LoungeStore 203 行。
- 顯示文字集中在 10 個 `*Presentation.swift`，Core 改傳有型別的事件。
- 最大的原始碼檔是 StudioDesign 769 行（基線 765），已接近 800 行的上限。

**O（開放封閉）**

新增一種回報時，要同時改事件列舉和 Presentation 的 switch。switch 是窮舉的，漏寫會直接編譯失敗，這個取捨可以接受。

**L（里氏替換）**

各個 `post` 實作回傳 false，一律代表「沒收下、保留草稿」。正式實作和測試替身的回傳契約相同。

**I（介面隔離）**

- 最大的協定是 LiveBodyLink，有 8 個要求。
- Core 的 `public` 宣告從 2,187 增為 2,324，增加的多半是事件型別。另外新增 77 個 `package` 成員，見 N1。

**D（依賴反轉）**

- CLI、Git、OBS、VTS、語音、選檔和加密都經由注入的協定。
- Core 沒有匯入 UI 框架或 Combine，架構測試會檢查；`AIROOMPresentation` 只依賴 Core。
- Core 直接使用 `FileManager.default` 的地方從 91 增為 104。新增的在 MaterialTransaction、ProjectDeletionJournal、AttachmentPreparation 的清理，以及 HeadlessDeskHost 的預設暫存目錄。這和 AGENTS.md「外部相依可注入」不完全一致，由 #284 規劃 14 追蹤。

**只有一個實作的抽象**

`SHA256Hashing` 只有 CryptoKit 一種實作，也沒有測試替身。它在 be706a6 就已存在，是預留給 Linux 的平台接縫（#286）。

**給 B 段參考（不是錯誤）**

- N1：77 個 `package` 成員只有同一個 SwiftPM 套件看得到，例如：
  - DeskSession、LoungeSession、LiveSession、ProjectSession
  - DeskDraftCoordinator、WorkstationSettings、ImageGenerationEngine

  Mac App 和無畫面測試都在同一個套件裡，所以 A 段的「替換 Mac UI」成立。但放在其他套件的 UI 或 CLI 用不到這些成員。#352 只公開了 `archiveText(for:)`，其餘留給 #286 的跨呼叫端驗收決定。
- N2：上面 D 提到的直接檔案操作，也就是 Codex 機器人在 #257 提的 P1。

## 3. 錯誤引用

- 78 份 Markdown 的相對連結都找得到檔案（`final_product/` 不在範圍內）。
- 224 個固定提交的 GitHub 連結：路徑都存在，行號都在檔案範圍內。其中 9 個提交是 PR 改版前的舊提交，不在 main 的歷史裡，從 GitHub 抓回後確認存在。
- `/pull/N`、`/issues/N` 連結，以及內文寫的「PR #N」「issue #N」，編號類型都正確。
- 70 處「#PR（head 提交）」的寫法，提交都屬於該 PR。
- 程式註解、README、AGENTS.md、TODO 待辦裡提到的檔名和識別字都還存在。invariants.md 有一處提到 `StoppableStores.swift`，那是異動紀錄在描述當時的 PR，不算錯。
- AGENTS.md 的 Windows 行數基線與實際相符；macOS 的 42／28／3 和架構測試一致。
- 模組匯入：Core 的禁止清單由測試檢查，`AIROOMPresentation` 只匯入 Core。

## 沒做的

- 實機與 #236：等 Codex 驗完後再覆核。
- 這段沒有跑測試，測試結果沿用 `39d49eb`（同一個 `macos` 樹）。be706a6 的 770 項沒有在本機重跑，執行結果引用 [MacA279/cases.tsv](MacA279/cases.tsv) 和當時的 CI。
- F1、F2 只看了程式碼，沒有實際重現。
- #237 的不變量逐條核對、B 段基線文件，都不在這份範圍內。
