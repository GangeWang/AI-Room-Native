# 舊版專案討論稿隔離（#321）

Codex 於 2026-12-15 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4 驗證。基準是 [#324 合併後的 69ab171](https://github.com/GangeWang/AI-Room-Native/commit/69ab17185fda8d2cb6781cc6e82516694d4a335d)。候選版 `macos` 的 Git 樹為 `69eaac255e30cc6107068f0a6fd26473eabf7e45`。

## 變更與界線

[LegacyProjectStore](../../macos/Sources/AIROOMNative/LegacyProjectStore.swift) 依 UUID 在記憶體保留各專案未送的文字。[專案畫面](../../macos/Sources/AIROOMNative/ProjectsView.swift) 的討論欄、按鈕是否可用以及送出都指向同一個專案和同一輪還原。切換時替換討論編輯框，避免把前一欄的輸入狀態帶過來。

[Core](../../macos/Sources/AIROOMCore/LegacyProjectEngine.swift) 仍決定是否接受討論。加入使用者發言後只清掉該專案的稿，不等兩位成員回完才清。拒絕時保留。只有成功換入存檔時，[Mac 還原宿主](../../macos/Sources/AIROOMNative/WorkbenchModel.swift) 才清除全部舊討論稿並讓還原前的輸入目標失效。桌面端重開不保留未送稿，存檔格式不變。

這裡只處理舊版專案討論稿的歸屬。送出清空後的復原、工作需求與人物卡切換、組字送出仍在 #322、#323。其他編輯框的原始觀察見[輸入盤點](MacEditorInventory.md)。

## 重跑與實測

從候選提交的根目錄執行。測試資料在暫存目錄，以 `TestStateProtector`、`FakeCLIRunner`、`FakeQuotaReader` 建立獨立的 WorkbenchModel，停用背景工作。

```sh
git rev-parse HEAD:macos
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift build --build-tests -j 5
swift test --skip-build --filter 'LegacyDiscussionDraftTests|ProjectStoresTests|SmallEngineTests|WorkbenchStopAllTests|RecoveryTests|MemoryOnlyEditingTests|ArchitectureBudgetTests|DeskInputTests'
swift test --skip-build
bash Scripts/test-headless.sh
```

[正式測試](../../macos/Tests/AIROOMNativeTests/LegacyDiscussionDraftTests.swift) 結果如下。A、B 代表兩個 UUID 不同、流程都在討論階段的舊專案。兩位成員固定依序回覆 `First reply`、`Second reply`。

| 代號與方法 | 操作、預期與實際結果 |
| --- | --- |
| A　`testSwitchViaProjectListKeepsDiscussionDraftsAndRequestsSeparate` | 在正式 ProjectsView 輸入 `only-for-project-A`，用清單選 B，等工作需求顯示 `task-B`。B 空白，直接呼叫討論按鈕的送出方法仍為零請求。輸入 `only-for-project-B`，切回 A 再到 B，兩稿都在。只送 B，Claude、Codex 的兩筆模擬請求都含 B、不含 A。重讀存檔，A 討論為空，B 有使用者原文與兩筆回覆。返回 A 原稿仍在。兩邊再輸入 `matching`，回到 A 復原後續打 `!`，A 是 `matching!`，B 仍是 `matching`。 |
| B　`testIdenticalDraftsClearOnlyTheAcceptedProjectAndNeverPersistWhileUnsent` | A、B 均輸入「完全相同的文字」，主檔位元組不變。手動清 B 不影響 A，補回 B 後送 A，忙碌中送 B 被拒。A 受理後續打 `next message`，回覆完成後兩稿保留，只有 A 的原文進入討論。重建模型後兩份未送稿皆空。 |
| C　`testInvalidDraftAndFailedRestoreDoNotDiscardEitherProject` | A 分別送空白加換行和 3,001 個「草」，都保留原稿，B 仍為 `keep this`。以不存在的備份還原失敗，原輸入目標和兩稿不變，零請求、零討論。 |
| D　`testSuccessfulRestoreDropsDraftsAndRejectsLateEditsAndActionsForReusedIDs` | 用相同 UUID 的備份成功還原。兩份舊稿都清空，寫入 `after restore`，還原前目標讀不到它，晚到的 `late callback` 和舊送出動作無法覆蓋或發送新稿，重讀討論為空。 |
| E　`testWaitingForRestoreBlocksEditsAndMemoryOnlyKeepsDraftsWithoutSending` | 將合成主檔換成 `unreadable`，要求還原，等確認時拒絕改稿。取消後可在記憶體編輯 B，無法送出，A 保留，主檔仍是原來的測試位元組。 |

### 修正前後比對

- 在 69ab171 的獨立副本將 A 案的輸入與送出接回當時的單一草稿介面。原版明確在切換 B 時失敗。另以 [#324 的畫面步驟](MacEditorInventory.md) 在程序內操作清單和按鈕。原版 B 接收 A 的文字，兩筆請求也含 A。上述測試都使用合成資料。
- 在修正版本另跑兩個隔離畫面案例。以視窗內滑鼠事件點空白 B 的按鈕，零請求、重讀兩邊討論皆空。輸入 B，切 A 再回 B，點同一按鈕有兩次正確請求和三筆 B 討論，A 未送稿保留。再從 A 的模擬組字切到已有 `start-B` 的 B，B 仍是 `start-B`，無組字、零請求。這兩個額外案例不計入 CI，正式 A 案用清單加送出方法，避開按鈕座標依賴。
- 最初以視窗的 `canUndo` 判定有沒有串稿。實測換框後視窗仍可能有歷史，但復原沒有改動 A 或 B。正式測試會檢查實際文字與續打結果。若同一編輯框攜帶前一筆復原操作，先報錯以免 AppKit 在無效範圍上執行復原。

## 反向驗證

逐次使用隔離的候選副本。每次只套用一列改動，執行 `swift test -j 4 --filter 'LegacyDiscussionDraftTests.方法名稱'`，還原檔案並逐檔比對 355 個版本控制內的 Mac 檔案。每一列都讓預期的斷言失敗。最後以 `swift test -j 4 --filter LegacyDiscussionDraftTests` 重跑，五案全過。

| 次序 | 刻意改動 | 命中的測試及原因 |
| --- | --- | --- |
| 01 | 畫面固定指向第一個專案 | A，切到 B 仍顯示 A 的文字。 |
| 02 | 受理後清掉所有專案的稿 | B，未送的 B 稿消失。 |
| 03 | 受理後不清稿 | B，A 仍保留已接受的原文。 |
| 04 | 送出被拒時也清稿 | C，空白和過長的原文都遺失。 |
| 05 | 寫入時忽略還原前後的目標識別 | D，舊回呼覆寫還原後的稿。 |
| 06 | 讀取時忽略還原前後的目標識別 | D，舊目標讀到新文字且舊送出動作啟動討論。 |
| 07 | 成功還原後沿用還原前的輸入目標 | D，新舊目標相同，舊回呼仍有效。 |
| 08 | 成功還原後不清字典 | D，兩個同 ID 的舊稿都回來。 |
| 09 | 拿掉 Mac 還原宿主對舊專案的通知 | D，輸入目標與兩份草稿都沿用。 |
| 10 | 寫入時不查能否編輯 | E，等待確認時可用 `blocked` 覆蓋原稿。 |
| 11 | 寫入時改為要求可存檔 | E，取消還原後記憶體內的編輯也被拒。 |
| 12 | 拿掉討論欄的 `.id(target)` | A，跨專案重用同一編輯框，文字相同時保留前一筆復原操作。 |
| 13 | 所有目標都讀第一筆專案的稿 | B，清空 B 後仍讀到 A 的文字，送出 A 後又讀不到 B 的稿。 |

第一次跑 12 時隔離的 XCTest 程序中止，沒有算成直接命中。加入前述檢查，重跑後在危險動作之前失敗。彙整程式首度漏算 01、12 的 `XCTFail`，檢查原始日誌並修正判讀後重新執行全部 13 列。產品實作沒有因這兩次測試調整而改變。

## 批次結果與範圍

- 兩輪本機專項均為 97/97，已計入 Mac 全量。兩輪 Mac 各 1,065 項，1,048 通過、17 既有跳過、0 失敗。獨立無畫面各 5/5。[69ab171 的 Mac CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49543766346/job/152539541600) 的 1,065 筆含無畫面，與本輪逐名比對結果全部一致，另加上表五案。候選提交的 CI 日誌見本 PR 的 macOS 工作。
- 保持預設跳過。Antigravity 4、指揮室指揮者 2、指揮室整合 1、工作副本 2、模型清單 2、版本查詢 1、ZCode 4 和雙 VTS 1，均需外部環境或帳號。
- 依[本機實錄流程](RoomAndLiveSessions.md)在獨立副本驗證，再加 OBS 測試入口。AI Room 控制 OBS 33.0.3 兩輪各錄 5.269 秒。背景與字幕確認、連續兩次全部中止、工位和直播各取消一次、每輪錄影啟停各一次，均通過。用 ffmpeg 完整解碼，復原場景與設定檔後退出，未公開推流。
- 自查 SOLID 與回歸。暫存草稿及目標有效性由舊專案 store 負責，UI 只綁定目前目標，還原宿主只轉發成功事件。Core 的討論規則、存檔格式與外部依賴均未更動。保留既有執行、審查、寫回及全部中止測試。架構測試驗證檔案大小、Core 相依和 WorkbenchModel 成員上限。
- 本次沒有操作正式安裝版或真實帳號。人手選字、實際服務和最後候選版的完整驗收留在 #236。Windows 未改、未測。Claude 先前審查的是 #324 的盤點，本修正另行送審。
