# Mac 數字鍵盤送出與舊版專案彈窗

Codex 於 2026-12-17（台灣時間）在 macOS 27.3（26C60）、arm64、Xcode 27.0（27A266a）、Swift 6.4、OBS 33.0.3 驗證。基準為 [#361 合併版 1677ede](https://github.com/GangeWang/AI-Room-Native/commit/1677ede88550e5a412c155d915172640909df70a)，和 0.5.1（924）的 macOS 來源相同。修復後 `git rev-parse HEAD:macos` 為 `d5695eb1d3b880cce1ff2e97ebb76e025036f353`。測試在獨立工作樹與隔離副本執行，未替換正式安裝版。

[逐名結果](cases.tsv) · [反向逐名結果](reverse.tsv) · [真人原始紀錄](https://github.com/GangeWang/AI-Room-Native/blob/1677ede88550e5a412c155d915172640909df70a/TODO.md#L287-L301)

## [#362](https://github.com/GangeWang/AI-Room-Native/issues/362)　⌘＋數字鍵盤 Enter

- 基準的組字與舊專案測試 26/26。先將測試按鍵改為鍵碼 76、字元 U+0003、Command 與 numericPad，讓視窗處理事件監看實際回傳的事件。只加測試時，工位、茶歇室、主持人三案第一次確認選字並留稿，第二次均等不到送出。原鍵碼 76 的測試用了主鍵盤的 CR，且只檢查事件放行。
- 修復限於三個已啟用保護的輸入欄。視窗、可編輯狀態、焦點、修飾鍵、長按、組字與保留中的手勢都先核對。普通送出時才原地替換本次事件為鍵碼 36、CR，移除 numericPad，沿用 SwiftUI 按鈕的停用及送出判定。沒有再投遞第二個事件。
- 自動化輸入「注音ㄋㄧ」，按 Command 後將組字確認成「確認的稿子３」。第一次按 Enter 和重複事件均不得送出，放開 Enter 後再按，工位與茶歇室的替身各只收到一次，確定對象為 Codex 且發言內容相符。主持人欄只產生一筆本人插話。另驗已確認文字第一次就送、左右 Command、觀眾欄、一般編輯欄、唯讀、單按與附加 Shift／Option／Control。既有主鍵盤及滑鼠保護測試仍通過。
- 測試分開覆蓋 NSApplication 的真實本機事件監看、視窗快捷鍵、實際按鈕和收件紀錄。沒有把單一事件非空當成送達。主持人欄單按 Enter 路徑未改，這次未由真人重按。

## [#364](https://github.com/GangeWang/AI-Room-Native/issues/364)　取消選取後的彈窗

保留清單的取消選取。設定彈窗偏好尺寸、保留 960 × 640 最小尺寸與放大能力，空白頁撐滿右欄。標題列加入「舊版專案紀錄」，討論欄增加雙語提示與輔助使用名稱，提示不攔截點擊。歷史訊息依原本順序與最近 12 筆限制逐則顯示，保留文字選取。既有草稿、復原、儲存通知、送出與執行權限皆沿用。

| XCTest 情境 | 基準顯示詳情 → 取消選取 | 修復後 |
|---|---|---|
| 深色、原始尺寸 | 960 × 671 → 960 × 640，清單 x 從 17 到 127 | 960 × 680 保持，清單 x = 17 |
| 淺色、放大 | 1080 × 744 → 960 × 640，清單 x 從 17 到 127 | 1080 × 744 保持，清單 x = 17 |

測試按專案側欄的舊版入口開啟實際彈窗，在 Project A 的討論欄輸入 `draft A`，使用 NSTableView 的 `deselectAll` 清除選取，確認編輯器已卸載。比對視窗內容與左欄的座標和大小，誤差限 1 pt。重選 A，草稿仍在，沒有產生任何請求。

## 額外視窗實測

隱藏的 XCTest 視窗未能穩定取得鍵盤焦點。嘗試合成點擊時曾一直停在第 0 列，因此常規測試直接觸發清單取消選取。另外在 403 檔來源一致的獨立副本替換 App 啟動入口，加入測試用 FakeCLIRunner，啟動正常 AppKit 事件迴圈。使用獨立暫存資料、合成對話與實際的 ProjectRoomView、ChatView、RoomView、LiveRoomView。第一輪深色通過，之後失焦導致淺色點擊與按鍵未送達，該輪未計入成功。加上前景與焦點檢查後重跑完整流程。

1. 用兩筆合成專案 alpha、beta 和三筆討論開啟舊紀錄。視窗內送出滑鼠按下及放開事件，點清單中間無資料列的位置，依次檢查選取從 0 變成 −1、右欄清空、再點 beta 變 1、按關閉。深色 960 × 680，清單框 (17, 245, 306, 418)。淺色 1080 × 744，清單框 (17, 245, 306, 482)。兩次取消選取前後各自完全相同。另看過深淺色的討論及空白頁截圖。
2. 三個輸入欄依序放入合成組字，工位用左 Command，茶歇與主持人用右 Command。經 NSApplication 送數字鍵盤 Enter、重複、放開、再次按下。第一下各留原稿、發言 0 筆。第二下分別只留下 `QA362-desk`、`QA362-lounge`、`QA362-host` 各一筆，三欄清空。
3. 以上輸入為程式合成，組字由 NSTextView 注入。#359 是柑橘在 924 的真人紀錄。本次修復尚無真人複驗。手動重跑時使用合成資料，在工位、茶歇室和直播主持人欄分別用系統注音和外接鍵盤左右 Command 重做上述兩次按鍵，核對實際收件、長按不連發、先確認再按直接送一次。游標在觀眾欄時不應送出主持人插話。另依上方步驟點清單空白與重選。其他輸入法仍由 #365 追蹤。

## 批次、跳過及 OBS

| Codex 本機執行 | 結果 |
|---|---|
| Mac 預設全量 | 1,275 項，1,258 通過、17 跳過、0 失敗 |
| 無畫面獨立套件 | 231/231。與全量合計 1,506 筆，對照 [924 清單](../MacASignoff/cases.tsv) 原有 1,498 筆同名同結果，新增 8 項均通過 |
| Debug 與 Release 重點 | 各 80/80，同名同結果。SwiftPM 外部引用 Debug 雙語 129 鍵通過 |
| 獨立 OBS 實錄 | 5.317 秒，1920 × 1080 H.264／AAC，完整解碼成功，啟停各一次、無推流 |

在乾淨工作樹的根目錄執行下列指令。預設測試不開啟外部帳號或 VTS。

```bash
git rev-parse HEAD:macos
cd macos
export AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0
focus='CompositionShortcutTests|EditorInteractionTests|LegacyDiscussionDraftTests|ArchitectureBudgetTests|ProjectStorageNoticeTests|DraftEditorTests'
swift build --build-tests -j 6
swift test -j 5 --filter "$focus"
swift test --skip-build
swift test -c release -j 4 --filter "$focus"
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh
```

- [逐名表](cases.tsv) 的 `skipped` 有 12 項真實執行器、模型／發行資訊與指揮室外部整合，1 項會啟動雙 VTS，4 項需要 ZCode 帳號。此次僅改 Mac 按鍵與版面，未重跑需額度、第三方服務或會回寫模型檔案的操作。ZCode 仍無適用帳號。924 的補驗結果未計入本輪。表中 `-` 代表該批沒有這個案例。
- 依 [OBS 驗收步驟](../MacASignoff/Rerun.md#236-的分項測試)，在另一份逐檔核對的副本加入隔離的 LiveOBSRecordingCheck，先確認既有輸出未在使用及原設定符合預期。用專案內的直播流程在測試設定檔和場景集合啟動錄影，以替身輸入 `Cold Start QA277`，確認切換場景、載入背景與字幕內容。工位與直播都在工作時連續呼叫兩次全部中止，兩個工作各取消一次。核對原場景集合與設定檔還原、僅本次 OBS 程序結束、原加密主檔 SHA-256 無變化。使用 `ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv` 和 `ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -` 檢查本機錄影。未對外推流。錄影和未遮蔽日誌只留本機。

## 反向驗證

每組都在同一份隔離副本單獨改動，執行 `swift test -j 4 --filter '<篩選式>'`，還原後檢查 403 檔 SHA-256，重跑相同測試並再次核對。下表的六組共 24 次案例執行，19 次按預期失敗，還原後共 24/24。完整名稱、失敗及復原結果見[逐項表](reverse.tsv)。

| 組 | 刻意改動 | 失敗原因 | 復原 |
|---|---|---|---|
| A | 以 1677ede 的 CompositionShortcut.swift 替換修復版 | 7 項中 6 項失敗。三欄與已確認稿等不到送出，轉換測試仍收到鍵碼 76 和 U+0003，監看測試收到 0 次。原本只驗放行的一項仍通過 | 7/7 |
| B | 移除 `.subtracting(.numericPad)` | 修飾旗標多了 numericPad，轉換測試失敗 | 1/1 |
| C | 刪去長按保護 | 6 項中 5 項失敗。三欄被重複事件提前送出、轉換沒有攔截重複事件、監看多收一次 | 6/6 |
| D | 僅檢查目前組字，忽略保留中的按鍵 | 6 項中三欄皆失敗。輸入法先完成組字後第一下就誤送 | 6/6 |
| E | ProjectRoomView.swift 與 ProjectsView.swift 同時換回 1677ede | 深淺兩案都縮小且左欄右移 110 pt，放大後重選也無法恢復原尺寸 | 2/2 |
| F | 只拿掉彈窗 `idealHeight: 680` | 深色高度由 664 變 640。淺色放大後縮回 960 × 640，兩案均失敗 | 2/2 |

```text
A    CompositionShortcutTests.test.*Keypad
B    CompositionShortcutTests.testKeypadConversion
C/D  CompositionShortcutTests.test(Keypad|DeskKeypad|LoungeKeypad|LiveHostKeypad)
E/F  LegacyDiscussionDraftTests.test(LegacySheet|ResizedLegacySheet)
```

## 靜態審核與範圍

三個產品檔都在 AIROOMNative。按鍵監看只處理手勢與事件轉換，按鈕保有送出與權限判斷。尺寸和樣式由視圖決定，不向共用狀態新增寫入。未新增依賴、擴大介面、增加 WorkbenchModel 成員或變更 Core、Presentation、Windows、舊檔格式。三個產品檔和兩個測試檔都在 800／1,200 行限制內。未發現新增的跨層依賴。既有編譯警告位在未改動檔案。#363 與 #365 保留。GitHub CI 和其他人的修後驗證另列於 PR。
