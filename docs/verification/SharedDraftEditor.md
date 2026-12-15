# Mac 共用草稿編輯器的行為比對

Codex 於 2026-12-15 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4 執行。基準為 [#325 合併後的 49b2cb5](https://github.com/GangeWang/AI-Room-Native/commit/49b2cb53eebc81a8c49ed4bfa682013a48372857)，候選版 `macos` 的 Git 樹為 `c449e83e5d0ce594cfa67a8ab9ef8ce2d701fa22`。

## 範圍與自審

依 [#324 的建議](https://github.com/GangeWang/AI-Room-Native/pull/324#issuecomment-7735280039) 分開重構與修復。正式畫面只有 [ChatView](../../macos/Sources/AIROOMNative/ChatView.swift#L398) 使用 [DraftEditor](../../macos/Sources/AIROOMNative/DraftEditor.swift)。原先 SwiftUI 和 AppKit 兩層都依賴 `DeskStore.InputTarget`，現在兩層以 `Target: Equatable` 比較目標。工位照舊提供成員、話題、最後送出和還原識別。組字中能否送出、回呼是否仍有效及草稿保存仍由呼叫端決定。

依賴範圍縮小，代價是內部的 NSTextView 子類也帶型別參數。以工位及另一種只符合 Equatable 的欄位測試 Debug 與 Release 的選單、通知與輸入事件。將新舊元件的宣告、目標型別和檔頭說明對齊後逐行比對，方法內容一致。ChatView 只改建構名稱。架構測試檢查檔案行數、WorkbenchModel 成員數和 Core 匯入邊界。存檔、Core、其他畫面、原有測試均未改動。

## 重跑

在兩個獨立的 Mac 副本執行。基準的專項只選 `DeskInputTests|LegacyDiscussionDraftTests`。候選版另用乾淨副本執行下列 Release 命令。

```sh
git rev-parse HEAD:macos
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift build --build-tests -j 5
swift test --skip-build --filter 'DraftEditorTests|DeskInputTests|LegacyDiscussionDraftTests|ArchitectureBudgetTests'
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 4 --filter 'DraftEditorTests|DeskInputTests|LegacyDiscussionDraftTests'
```

| 項目 | 合併基準 | 重構後 |
| --- | --- | --- |
| 工位及舊專案 | 21 + 5 通過 | 相同 26 項通過 |
| Mac 全量 | 1,048 通過，17 跳過，0 失敗 | 1,052 通過，17 跳過，0 失敗 |
| 獨立無畫面重播 | 5/5 | 5/5 |
| 額外選跑 | 沿用上述 26 項 | Debug 36/36，Release 30/30 |

本機基準與 [main 的 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49552239422/job/152569304924) 逐名核對 1,070 筆一致，含 5 項重播。候選版原有 1,070 筆狀態未變，另加以下 4 項。兩版都能讀取 0.2.49 和 0.4.0 的舊存檔，0.4.0 重新編碼也通過。選跑結果不重複計入全量。本 PR 的 CI 清單見 GitHub Actions 的 macOS 工作。

## [元件測試](../../macos/Tests/AIROOMNativeTests/DraftEditorTests.swift)

以 NSHostingView 掛載真實的編輯元件，使用一筆資料的兩個欄位當輸入目標，沒有建立工位模型。下列預期在 Debug 和 Release 均成立。

| 代號和方法 | 輸入與結果 |
| --- | --- |
| A　`testSameTextInAnotherFieldEndsCompositionAndStartsFreshHistory` | 在 title 輸入 `draft`，用 AppKit 標記「字」，切至同樣顯示 `draft字` 的 notes。原框與焦點保留，組字結束，復原及重做清空，切換不回寫。續打 `!` 只有新欄位收到文字。 |
| B　`testRefreshPreservesSelectionAndRoutesMenuActionsToTheLatestHandler` | 輸入 `same`，選取第 2、3 個字元，同目標同內容更新回呼。選取與焦點保留，透過編輯選單復原得到空字串，重做得到 `same`，只有新回呼接到變更。 |
| C　`testExternalReplacementPreservesTheCallersExactUnicodeEncoding` | 將 U+00E9 從外部替換為 U+0065 加 U+0301。兩者在 Swift 比較相等。畫面文字的 UTF-8 位元組仍須符合新值，清除舊歷史且不回寫。 |
| D　`testEditingFollowsTheCallersEnabledStateWithoutReplacingTheView` | 停用時保留 `draft`，啟用後同一欄位可輸入 `!`。停用後保留 `draft!`，即使有復原紀錄也不允許透過選單復原。只驗元件對啟用狀態的反應。 |

## 反向驗證

在隔離副本逐列改動 DraftEditor.swift，執行 `swift test -j 4 --filter 'DraftEditorTests.方法名稱'`。每次都成功編譯並由指定方法的斷言直接失敗。每列結束後都還原並比對 356 個版本控制內的檔案。改動前及全部還原後各跑一次工位、舊專案及共用元件，兩次皆 30/30。

| 次序 | 刻意改動 | 失敗方法與原因 |
| --- | --- | --- |
| 01 | 只比較文字、忽略目標 | A，組字與舊復原紀錄帶到下一欄。 |
| 02 | 外部替換後不清除歷史 | A，換欄仍可復原。 |
| 03 | 回呼一律回報未組字 | A，「字」仍有標記時回報 false。 |
| 04 | 每次更新都重設內容 | B，選取從 `{1, 2}` 變為 `{0, 0}`，選單操作失去歷史。 |
| 05 | 保留第一次的編輯回呼 | B，復原和重做都交給舊回呼。 |
| 06 | 移除重做動作 | B，重做後文字與回呼值都仍為空。 |
| 07 | 將 UTF-8 比對改為 Swift 字串相等比較 | C，標準等價的替換被忽略，保留舊位元組和歷史。 |
| 08 | 忽略 SwiftUI 的啟用狀態 | D，兩次停用都仍可編輯，選單仍允許復原。 |
| 09 | 選單判斷復原時忽略能否編輯 | D，停用後仍允許復原。 |

## OBS 與未測範圍

- 依[實錄流程](RoomAndLiveSessions.md)從同一候選版匯出獨立副本，確認 356 個檔案相符才加入觀測測試。AI Room 控制 OBS 33.0.3 本機錄影，背景和字幕均確認。連續兩次全部中止，工位、直播各取消一次，錄影啟停各一次。1920 × 1080、H.264 與 AAC，5.250 秒。用 `ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -` 完整解碼，原設定檔和場景集合復原後退出。沒有對外推流。
- 17 個既有跳過項目需另外開啟 CLI、線上服務或雙 VTS。Antigravity 4、指揮者 2、指揮室整合 1、工作副本 2、模型清單 2、版本查詢 1、ZCode 4、VTS 1。
- 以上由 Codex 執行。未改正式安裝版，沒有重跑真實模型、手動輸入法或 Windows。正式安裝版實機留 #236。四個使用舊文字框的欄位、討論欄的編輯權限及實際點按討論按鈕的正式回歸案例，留給 #322、#323 的修復 PR。
