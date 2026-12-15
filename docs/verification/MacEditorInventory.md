# A 段驗收前的 Mac 文字輸入盤點

Codex，2026-12-15，Apple Silicon，macOS 27.3（26C60），Swift 6.4。接續 [Claude 的複審提醒](https://github.com/GangeWang/AI-Room-Native/pull/320#issuecomment-7734384740)。

比較 [#320 合併前的 5859258](https://github.com/GangeWang/AI-Room-Native/commit/5859258730e182308b0cdc52d4733153f03e02f6) 與 [合併後的 958531e](https://github.com/GangeWang/AI-Room-Native/commit/958531ed24175d0b3f9dfbb1a9ca08430d044669)。兩版各跑 25 個額外案例，失敗的 14 案逐名相同，另 11 案的斷言通過。14 案共 15 個失敗斷言，其中一案同時檢查請求和存檔。這些問題在 #320 合併前已存在。本次只盤點和排程。

## 工作順序

| 順序 | 問題 | 完成時核對 |
| --- | --- | --- |
| 1 | [#321 舊專案討論稿跨專案](https://github.com/GangeWang/AI-Room-Native/issues/321) | 不按復原也能送錯。A 與 B 的未送文字、請求和存檔須分開，送出失敗仍要保留原稿。 |
| 2 | [#322 復原越界和跨對象寫入](https://github.com/GangeWang/AI-Room-Native/issues/322) | 分別驗證清空、換成較短的文字、換對象但文字相同。核對同欄復原與重做、焦點、其他欄位的歷史和重讀存檔。 |
| 3 | [#323 組字時誤送舊稿](https://github.com/GangeWang/AI-Room-Native/issues/323) | 分別驗證組字中、選定和取消候選字後的按鍵與按鈕。不得送出舊稿、重送或把組字帶到另一目標。 |

先分清草稿對象，再查切換時的復原範圍，最後以相同輸入框查送出時序。這是建議順序。#318、#319 仍是獨立選項。#235、#236、#237 共用同一候選提交，再簽核 #279 規劃 12。

## 七個檔案、八個文字框

| 介面 | 在兩版觀察到的結果 |
| --- | --- |
| [茶歇室](../../macos/Sources/AIROOMNative/RoomView.swift#L191) | 送出、開新話題、切房或受理畫圖後主輸入框變空，復原均越界。組字中 ⌘Return 送出舊稿。 |
| [舊專案討論](../../macos/Sources/AIROOMNative/ProjectsView.swift#L99) | 跨專案沿用草稿，成功送出後復原越界，組字中點討論送出舊稿。 |
| [舊專案工作需求](../../macos/Sources/AIROOMNative/ProjectsView.swift#L149) | 換成短需求後復原越界。內容相同時，復原再續打會寫錯專案。 |
| [人物卡人設](../../macos/Sources/AIROOMNative/MembersView.swift#L152) | 切換、重設及以短人設替換後復原越界。內容相同時，復原再續打會寫錯成員。 |
| [畫圖提示](../../macos/Sources/AIROOMNative/RoomImages.swift#L116) | 關閉再開會重建文字框。畫圖受理後清空的主輸入框另見茶歇室。 |
| [圓桌材料](../../macos/Sources/AIROOMNative/RoundtableView.swift#L502) | 關閉再開無舊的復原與重做紀錄。 |
| [指揮室目標](../../macos/Sources/AIROOMNative/CommandRoomView.swift#L163) | 關閉再開無舊的復原與重做紀錄。 |
| [交付 PR 說明](../../macos/Sources/AIROOMNative/CommandRoomDeliverySheet.swift#L143) | 關閉再開無舊的復原與重做紀錄。只載入本機交付預覽。 |

## 如何重驗

從各指定提交匯出獨立的 `macos` 副本。在測試程序使用 `NSHostingView` 和 `NSWindow` 掛載上列正式畫面。以暫存的 `LocalStateStore`、`TestStateProtector`、`FakeCLIRunner` 和 `FakeQuotaReader` 建立 `WorkbenchModel`，關閉背景工作。等還原完成，讓可編輯的 `NSTextView` 取得焦點。以下是隔離副本的測試步驟，額外案例沒有加入專案測試目標。

1. **跨專案討論**。建立兩個處於討論階段的舊專案 A、B。在 A 輸入 `only-for-project-A`，從清單選 B，等工作需求欄顯示 B。預期 B 沒有 A 的草稿。實際仍可點「請 Claude 和 Codex 討論需求」，兩次模擬請求都有原文，重新讀檔只在 B 的討論看到這筆。另透過畫面選取參數與 store 呼叫得到相同結果。
2. **復原越界**。全選後用 `insertText` 輸入 `字draft-123456789`，確認可復原。依上表各自清空或換成 `B`，再從第一回應者執行編輯選單的 `undo:`。預期保留現值。九條路徑都在長度 0 或 1 時嘗試取範圍 `{0, 16}`。同欄未換目標的復原正常。茶歇室送出走 ⌘Return，其他清空、重設與替換也有透過對應 store 或模型直接觸發的案例，未逐一操作選單或檔案選取器。
3. **換對象但文字相同**。A 起始為 `task-A` 或 `persona-A`，B 已有上述 16 字。把 A 改成 B 的文字，切到 B，復原。此刻畫面有 A 原文，B 存檔還沒變。在末尾再輸入 `!` 後重讀存檔，B 已是 `task-A!` 或 `persona-A!`，A 保留先前改過的值。預期 B 只會在原有文字後多出驚嘆號。
4. **組字與送出**。全選 `previous-draft`，以 `setMarkedText` 顯示 `全形輸入１２３`，確認 `hasMarkedText` 為真。茶歇室按 ⌘Return，舊專案用視窗內滑鼠事件點討論。預期兩者都不送出舊稿，實際分別有一筆、兩筆模擬請求帶舊稿。茶歇室先用 `insertText` 把標記範圍換成 `已選字`，再按 ⌘Return，新文字只送一次。正式安裝版實際選字順序留給 #236。
5. **四個彈窗對照**。分別掛載正式 sheet，輸入、復原、重做，以呈現綁定關閉再開。各自換了視窗、文字框與復原管理器，兩個方向都沒有舊紀錄，執行復原仍為初值。交付預覽使用暫存 Git 專案與假的 PR 服務。沒有執行交付、對外推送、建立真實指揮室或啟動模型。此對照只涵蓋關閉重開。

初次未攔截例外時，茶歇室送出後復原使 XCTest 程序中止。其後在隔離測試端捕捉 AppKit 例外，讓每條路徑都有獨立的失敗紀錄。專案按鈕初期透過輔助使用介面找不到，首次模擬點擊也未命中，改以合成畫面定位並核對請求數和讀回資料。上述嘗試未重複計數。沒有刻意修改產品實作，也沒有對尚未修正的問題宣稱通過反向驗證。

## 兩版的額外案例清單

下表的結果按 XCTest 方法計。五個觀察案例只核對前置動作和採集資料，通過仍可能觀察到舊歷史或跨專案草稿。是否違反預期另由對應的操作案例斷言。

| 隔離測試方法 | 5859258 | 958531e | 觀察或檢查 |
| --- | --- | --- | --- |
| `testEditorDeliverySheet` | 通過 | 通過 | 交付 PR 說明重開 |
| `testDiscussThenUndo` | 失敗 | 失敗 | 舊專案討論送出後復原越界 |
| `testImageParentThenUndo` | 失敗 | 失敗 | 受理畫圖後主輸入框復原越界 |
| `testInPlaceUndoControl` | 通過 | 通過 | 同一欄位直接復原 |
| `testLoungeNewThenUndo` | 失敗 | 失敗 | 茶歇室開新話題後復原越界 |
| `testLoungeSelectThenUndo` | 失敗 | 失敗 | 茶歇室換房後復原越界 |
| `testLoungeSendThenUndo` | 失敗 | 失敗 | 茶歇室送出後復原越界 |
| `testMemberThenUndo` | 失敗 | 失敗 | 切換成員後復原越界 |
| `testProjectThenUndo` | 失敗 | 失敗 | 切換工作需求後復原越界 |
| `testReplacementThenUndo` | 失敗 | 失敗 | 短人設替換後復原越界 |
| `testResetThenUndo` | 失敗 | 失敗 | 重設人設後復原越界 |
| `testLoungeCommitThenSend` | 通過 | 通過 | 確認候選字後送出一次 |
| `testLoungeMarkedShortcut` | 失敗 | 失敗 | 茶歇室組字中送出舊稿 |
| `testMarkedProjectButton` | 失敗 | 失敗 | 討論按鈕送出舊稿 |
| `testProjectViaListAndButton` | 失敗 | 失敗 | 從清單切換後 A 的文字進入 B 的請求與存檔 |
| `testDiscussionSwitch` | 通過 | 通過 | 觀察草稿沿用及兩筆模擬請求 |
| `testLoungeImageParent` | 通過 | 通過 | 觀察畫圖受理後主框清空 |
| `testLoungeNewAndSwitch` | 通過 | 通過 | 觀察新話題與換房後主框清空 |
| `testLoungeSend` | 通過 | 通過 | 觀察送出後主框清空 |
| `testMemberChanges` | 失敗 | 失敗 | 復原續打後人設寫錯成員 |
| `testProjectDiscuss` | 通過 | 通過 | 觀察討論送出後清空 |
| `testTaskSwitch` | 失敗 | 失敗 | 復原續打後需求寫錯專案 |
| `testCommandRoomSheet` | 通過 | 通過 | 指揮室目標重開 |
| `testImageSheet` | 通過 | 通過 | 畫圖提示重開 |
| `testRoundtableSheet` | 通過 | 通過 | 圓桌材料重開 |

## 專案既有測試與 OBS

在加入臨時觀察程式之前，於 `958531e` 的乾淨副本執行下列指令。

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift build --build-tests -j 5
swift test --skip-build
bash Scripts/test-headless.sh
```

- **本機實測**。Mac 1,060 項，1,043 通過、17 跳過、0 失敗。獨立無畫面重播 5/5。上表的 25 案另計。沒有在 `5859258` 重跑整套測試。
- **既有跳過**。未開啟外部測試開關。16 項需要 CLI 或線上服務，含 Antigravity 4、指揮室指揮者 2、指揮室端到端 1、工作副本 2、模型清單 2、版本查詢 1、ZCode 4。另 1 項需要雙 VTS。
- **CI**。逐名核對 [958531e 的 macOS 工作日誌](https://github.com/GangeWang/AI-Room-Native/actions/runs/49537347508/job/152517034693)，含無畫面共 1,065 項，結果與本機一致。額外案例與 OBS 不在 CI。
- **OBS 33.0.3**。用同一提交的另一個副本按[實錄流程](RoomAndLiveSessions.md)操作，先確認沒有使用中的輸出。AI Room 由測試場景切到節目場景，背景與字幕均有收到，錄影中連續呼叫兩次全部中止。工位、直播各取消一次，錄影啟停各一次。H.264 與 AAC 檔長 5.317 秒，1920 × 1080，`ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -` 完整解碼。已復原原設定檔和場景集合並退出，沒有公開推流。
- **待驗**。Claude 在 #320 提出其他文字框的疑慮。這一輪的實測由 Codex 執行。手動輸入法、正式安裝版、模型、人聲、VTS 動作和 Windows 都未在此輪重測。#235、#236、#237 與 #279 仍待最後候選版驗收。
