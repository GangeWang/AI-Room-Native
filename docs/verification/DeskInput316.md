# 工位文字與組字驗證（#316）

#320 後續修正與 21 案結果見[焦點與復原複驗](#焦點與復原複驗)。後續共用元件見 [DraftEditor](../../macos/Sources/AIROOMNative/DraftEditor.swift) 與[重構前後比對](SharedDraftEditor.md)。

Codex，2026-12-15。基準 [5859258](https://github.com/GangeWang/AI-Room-Native/commit/5859258730e182308b0cdc52d4733153f03e02f6)，修正 [d13f06d](https://github.com/GangeWang/AI-Room-Native/commit/d13f06debfd181fe7e74d94592ffa283b1d0b4f5)。Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4。使用獨立測試儲存位置及 [FakeCLIRunner](../../macos/Tests/AIROOMNativeTests/FakeCLIRunner.swift)，沒有把草稿送給真實模型。

## 行為與邊界

在注音全形輸入中，文字還在組字時，原版 SwiftUI TextEditor 的可見值已經變了，綁定仍保留舊字。超過 800 ms 後切換頁面會讀回舊稿，點傳送也曾讓執行器拿到舊稿。測試直接對正式 ChatView 的原生文字元件送入標記文字也重現，排除只有 XCUITest 鍵盤模擬才會出現的可能。

- [DeskDraftEditor](https://github.com/GangeWang/AI-Room-Native/blob/d13f06debfd181fe7e74d94592ffa283b1d0b4f5/macos/Sources/AIROOMNative/DeskDraftEditor.swift) 從 NSTextView.didChangeText 一併取得文字和組字狀態。相同的文字不重寫編輯框，避免重設選取或打斷組字。
- [ChatView](../../macos/Sources/AIROOMNative/ChatView.swift) 把目前可見字串交給既有草稿機制，所以未完成選字的可見內容也可能作為草稿保存。組字中提示「先完成選字」，按鈕與 ⌘Return 都不發送。輸入法取消時依照文字框實際留下的內容同步。
- [DeskStore](../../macos/Sources/AIROOMNative/DeskStore.swift) 以成員、話題、還原次數識別輸入目標。同一話題 ID 的還原也要重建編輯狀態。舊框晚到的回呼不能覆蓋新話題。
- SOLID 複核涵蓋編輯、畫面和儲存責任。維持原來的執行器注入與 Core 邏輯。Core 不依賴 AppKit，沒有新增協定成員或儲存格式。代價是 Mac 管理一個原生捲動文字元件。檔案大小與 WorkbenchModel 成員預算通過，乾淨建置比對未增加警告。

## 直接重跑

在兩個提交各用一個乾淨副本。基準副本只補入修正版的 [DeskInputTests.swift](../../macos/Tests/AIROOMNativeTests/DeskInputTests.swift)，不要動正式資料。新測試以不顯示的 NSWindow 掛載正式 ChatView，操作實際文字元件，經由視窗觸發快捷鍵並檢查草稿、對話、儲存和假執行器請求。

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 4 --filter DeskInputTests
# 以下為修正版完整檢查
swift test -j 4 --filter 'DeskInputTests|DeskStoreTests|DeskEngineTests|DeskDraftCoordinatorTests|ChatDraftBookTests|WorkbenchSharedStateTests|HeadlessDeskHostTests|BackupCenterTests|MemoryOnlyEditingTests|RecoveryTests|QuitConfirmationTests|DeskReplayTests|ArchitectureBudgetTests'
swift test -j 4
bash Scripts/test-headless.sh
```

| 案 | 方法 | 輸入與預期 | 5859258 | d13f06d |
| ---: | --- | --- | --- | --- |
| 1 | `testVisibleCompositionReplacesPreviousDraft` | 全選換成全形新稿，組字中按 ⌘Return。選字完成再按一次，只有一筆請求，內容含新稿、不含舊稿。 | 失敗 | 通過 |
| 2 | `testCommittedCandidateAndPlainTypingReachTheRunner` | 用「中文」取代注音組字，追加換行與半形 ascii316。訊息和請求包含完整文字。 | 通過 | 通過 |
| 3 | `testCancellingMarkedTextCannotSubmitOldCharacters` | 組字範圍以空字串取代。按快捷鍵不發送舊稿，後續半形輸入可編輯。 | 通過 | 通過 |
| 4 | `testSwitchingTopicsDuringCompositionKeepsEachTextAndAttachment` | 附上 fixture.txt，組字中換話題，讓舊框晚到的輸入繼續執行。原話題保留新稿及附件，新話題與另一成員不受影響。 | 失敗 | 通過 |
| 5 | `testRecreatingDeskAndRelaunchingKeepsTheVisibleReplacement` | 拆除視圖重建工位，等排程存檔，再在同一測試儲存位置重建 WorkbenchModel。兩次均讀回新稿。 | 失敗 | 通過 |
| 6 | `testSuspensionRejectsPendingEditsAndMemoryOnlyNeverWrites` | 合成損壞檔引出確認。待確認時拒絕編輯，取消後暫改只留記憶體，等超過 800 ms 原檔仍未改動，拒絕送出。 | 通過 | 通過 |
| 7 | `testOverlongVisibleInputIsNotTruncatedIntoASendableMessage` | 30,001 字保留完整輸入、存檔只取 30,000 字且不送出。移除最後一字後能送出 30,000 字。 | 通過 | 通過 |
| 8 | `testRestoringSameTopicDuringCompositionResetsTheInputMethod` | 組字中還原同一個話題 ID。舊編輯狀態清除，快捷鍵可送出還原的內容。 | 通過 | 通過 |
| 9 | `testEmptyMarkedReplacementCanStillSendOnlyTheAttachment` | 有文字附件時取消組字至空白。只送附件，不包含舊稿或取消的字。 | 通過 | 通過 |
| 10 | `testShortcutDuringReplacementDoesNotRaceTheNextRender` | 全選覆寫後在同一輪立即觸發 ⌘Return，下一次畫面更新前不能發出請求。 | 失敗 | 通過 |
| 11 | `testUnrelatedEditsKeepSelectionAndMultilineComposition` | 表情符號和換行後取代文字。另一成員草稿更新時，選取範圍、組字和換行保留，選字可正常完成。 | 失敗 | 通過 |
| 12 | `testCompositionStateCanChangeWithoutChangingTheDraft` | 全選後輸入與原稿完全相同的字。組字時不送出，完成後可送，不把「字串沒變」當成「組字狀態沒變」。 | 失敗 | 通過 |

專項 117/117，已含在全量。Mac 1,051 項，1,034 通過、17 跳過、0 失敗。另跑獨立無畫面工位 5/5。比對 [#317 最後一版的 CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49507103581/job/152411960314)，原 1,044 筆名稱與狀態相同。該版與合併後的 `5859258` 具有相同 macos Git 樹。新增上表十二項。預設跳過保持不變，詳見[前輪分類](MacAcceptance313.md)。本輪不開外部 CLI 或 VTS 帳號測試。此 PR 的雲端結果及其他人的審查另看 GitHub。

## 八次反向驗證

在隔離副本先跑整組十二案。每次只改下表一項，執行 `swift test -j 4 --filter '方法名'`。測多案時用 `|` 連接上表的方法名。下表列出該次實際選取的全部案例，均直接觸發斷言。每次還原後比對 Sources、Tests、Scripts 的 350 個檔案摘要，最後正常版本重跑十二案全數通過。

| 刻意改動 | 失敗案 | 失敗原因 |
| --- | --- | --- |
| 文字元件在 hasMarkedText 為真時不回報 | 1、11 | 可見內容和草稿不同，組字或選取沒有保留 |
| 只在字串改變時同步組字狀態 | 12 | 同值覆寫時提前送出並清空草稿 |
| 只記錄開始組字，忽略完成選字 | 1 | 完成後仍不能送出 |
| 傳送條件拿掉組字檢查 | 1、10 | 組字中或同一輪快捷鍵造成提前送出 |
| 允許舊編輯器回寫另一個話題 | 4 | 新話題出現舊框晚到的文字 |
| 忽略還原次數 | 8 | 同 ID 還原後傳送仍被停用 |
| 略過等待還原確認時的編輯檢查 | 6 | 待確認時記憶體草稿被改動 |
| UI 只回寫前 30,000 字 | 7 | 30,001 字輸入未完整保留 |

初版測試抓到還原同 ID 後組字狀態未清除，新增還原次數後通過。曾分別移除額外的 setMarkedText 及 unmarkText 回報，既有測試都通過，兩者同時移除也通過，實機重跑後只留 didChangeText。另一次只在字串改變時同步狀態，原有換字案例沒有失敗。加入第 12 案後才抓到同值輸入的問題。

## 實機鍵盤與滑鼠

用 XCUITest 附掛到獨立測試 App，保留正式 ChatView、DeskStore 和 Core。啟動時指定測試資料夾，注入 FakeCLIRunner，停用背景工作及視窗啟動動作，首屏選 Codex。額外觀察 NSTextView 的字串與 hasMarkedText、即時草稿、已存草稿和假請求。原版與修正版的測試條件相同。最後增加第 12 案時，實機已測的正式程式來源沒有改動。

1. 建立合成舊稿 `ａａ２２ｂｂ３３ｃｃ４４ｄｄ５５`，另一成員使用 `fixtureother`。使用 macOS 注音全形輸入，⌘A，逐鍵輸入 `red1122`。等待約 0.9 秒，點對話空白處，再等約 1.5 秒。確認仍在組字，文字框顯示 `ｒｅｄ１１２２`。
2. 原版的草稿和已存內容仍是舊字，切到設定再回來也顯示舊字。再次覆寫後按傳送，假執行器記錄一次請求，含舊字且不含新字。
3. 修正版的文字框、草稿及儲存內容一致。組字中按 ⌘Return 沒有發出請求。完成選字後點傳送，只有一筆請求，含新字且不含舊稿。
4. 另用一份獨立資料重做第 1 步。切到設定、切到另一成員、返回、退出再開，兩人的草稿都保留。用 ⌘Return 傳送一次，只有新字。再次輸入後開新話題，新輸入框空白。
5. 同一部 Mac 上按 Esc 後，這個輸入法保留畫面上的新字並結束組字。切頁沒有變回舊稿。另以 ABC 輸入 `ascii316`，⌘Return 後假請求內容相符，最後復原注音。第 3 案另模擬輸入法取消時清空整段文字的路徑。

這些是實機自動操作，沒有聲稱人手逐鍵複驗。正式安裝版與手動鍵入對照保留給 #236。其他輸入法、真實模型、VTS 動作、語音及 Windows 未驗。

## OBS 本機錄影

按[本機實錄流程](RoomAndLiveSessions.md)在獨立副本核對來源後加入觀測。OBS 33.0.3，測試工具選集合，AI Room 切場景、載入背景、送字幕並控制錄影。讓工位與直播各一筆受控請求等待，連續兩次全部中止。兩筆各取消一次、錄影啟停各一次，逐段以 ffmpeg 解碼，復原設定與場景集合後退出。沒有公開推流。

| 程式版本 | 時長 | 實測 |
| --- | ---: | --- |
| 初版與十一案 | 5.317 秒 | 通過 |
| 精簡文字回報與十一案 | 5.269 秒 | 通過 |
| 送審樹與十二案 | 5.250 秒 | 通過 |

## 焦點與復原複驗

Codex，2026-12-15。依 [Claude 的 #320 審查](https://github.com/GangeWang/AI-Room-Native/pull/320#issuecomment-7732974889) 比對 [db6ee57](https://github.com/GangeWang/AI-Room-Native/commit/db6ee57277d80db7bf243ada5671b5d74e2eb2c2)。修正後 macos Git 樹為 `28e27fabb83ca3ce8030514d3589c21fbc482439`。上半部保留初次驗收紀錄，本節是這次補修後的結果。

### 修正與審查

- [ChatView](../../macos/Sources/AIROOMNative/ChatView.swift) 移除 `.id(target)`，保留舊輸入目標及還原確認的檢查。[DeskDraftEditor](https://github.com/GangeWang/AI-Room-Native/blob/a551c7d1970bdd01e018656fdcc0887728b04779/macos/Sources/AIROOMNative/DeskDraftEditor.swift) 在同一個 NSTextView 內切換目標，暫停回寫、結束組字、重設文字及選取範圍，保留原本的鍵盤焦點。沒有呼叫 makeFirstResponder 搶回焦點。
- 每個文字框擁有獨立 UndoManager。換目標、外部改寫文字及拆除輸入框時，只清該框的歷史。一般重繪保留編輯與選取。復原和重做完成後，立即回寫可見文字。讓工位處理「編輯」選單的復原、重做及可用性，實機的快捷鍵也走同一管理器。
- [DeskStore](../../macos/Sources/AIROOMNative/DeskStore.swift) 將最後一筆使用者訊息 ID 納入輸入目標。只送附件時，送出前後文字同為空白也要清除上一輪歷史。送出遭拒、助理更新內容、其他成員改稿不應清除目前的復原紀錄。
- SOLID 複核確認輸入目標留給 Mac Store，組字、焦點與復原留在 Mac 文字元件，Core 和存檔格式未更動。代價是需要自行處理編輯選單的兩個動作及狀態。其餘選單驗證仍交給 AppKit。WorkbenchModel 未變更，規模限制通過，對照前版乾淨建置沒有新增編譯警告。

### 九個新增案例

環境為 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4。在 db6ee57 的獨立匯出副本只換入此版 [DeskInputTests.swift](../../macos/Tests/AIROOMNativeTests/DeskInputTests.swift)，跑同一組 21 案。前 12 案和第 15 案在兩版都通過。舊版若有過期紀錄，第 16 案先報失敗，避免對越界範圍執行原生復原。

| 案 | 方法 | 操作與檢查 | db6ee57 | 修正後 |
| ---: | --- | --- | --- | --- |
| 13 | `testNewAndReopenedTopicsKeepKeyboardFocus` | 從已經有對話的工位開新話題，直接透過第一回應者輸入，重開原話題。全程保留輸入焦點。 | 失敗 | 通過 |
| 14 | `testRestoreKeepsFocusAndEndsCompositionEvenWithIdenticalText` | 全選並用相同文字組字，還原同一份備份。話題 ID 和字串都不變，焦點保留，組字及舊的復原紀錄結束。 | 失敗 | 通過 |
| 15 | `testChangingTargetDoesNotStealFocus` | 先把焦點移開，再換話題及還原。輸入框不搶回焦點。 | 通過 | 通過 |
| 16 | `testUndoAfterSendingDoesNotReferToTheClearedDraft` | 輸入 hello world 後送出。舊復原和重做均不可用。按復原仍是空稿，輸入 fresh 後可正常復原和重做。 | 失敗 | 通過 |
| 17 | `testTopicSwitchDiscardsRedoAndPreservesWindowUndo` | 先在視窗記一筆獨立操作，在工位打字再復原。換話題會清掉工位的重做，視窗仍可復原自己的操作。 | 失敗 | 通過 |
| 18 | `testUndoAndRedoStayWithinTheCurrentDraft` | 編輯目前工位，更新另一成員草稿，再復原和重做。目前文字框與草稿即時一致，另一位成員不受影響。 | 失敗 | 通過 |
| 19 | `testAttachmentOnlySendStartsCleanHistoryWhenTextWasAlreadyEmpty` | 有文字附件時把舊稿刪空再送出。送出前後都是空字串，仍須清掉上一輪的復原紀錄。 | 失敗 | 通過 |
| 20 | `testRefusedSendPreservesTheDraftAndItsUndoHistory` | 輸入 30,001 字後被拒送，未發請求。保留輸入和復原歷史，可復原回原稿。 | 失敗 | 通過 |
| 21 | `testEditMenuActionsUseOnlyTheFocusedDraftHistory` | 透過 AppKit 選單的 undo: 與 redo: 動作操作文字，驗證可用性和草稿值。 | 失敗 | 通過 |

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 4 --filter DeskInputTests
swift test -j 4 --filter 'DeskInputTests|DeskStoreTests|DeskEngineTests|DeskDraftCoordinatorTests|ChatDraftBookTests|WorkbenchSharedStateTests|HeadlessDeskHostTests|BackupCenterTests|MemoryOnlyEditingTests|RecoveryTests|QuitConfirmationTests|DeskReplayTests|ArchitectureBudgetTests'
swift test -j 4
bash Scripts/test-headless.sh
```

- 最終本機專項 126/126，已計入全量。Mac 1,060 項，1,043 通過、17 項既有跳過、0 失敗。獨立無畫面 5/5。比對 [db6ee57 的 CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49516995521/job/152446149123)，原 1,056 筆名稱與狀態不變，加上 9 案共 1,065 筆。這個提交的 CI 另見 PR。
- 修正途中先跑 20 案版本，Mac 1,042 通過、17 跳過、獨立 5 通過。實機發現直接呼叫復原管理器的測試雖成功，⌘Z 卻沒有復原剛打的字。補接原生選單動作後，第 21 案及實機重跑均通過。
- 不在有缺陷的版本上強行觸發例外。Claude 報告的舊版越界現象可見原留言，這輪對照檢查殘存的歷史，並在修正版實際按 ⌘Z。未判定舊的正式安裝版是否會閃退。

### 最終反向驗證

先在獨立副本跑 `swift test -j 4 --filter DeskInputTests`。再依下表一次只改一項，以 `swift test -j 4 --filter '方法名'` 跑右列對應的案號，多案用 `|` 連接完整方法名。前 12 案的名稱在本文首張表格。本表只列實際選取的失敗案例。20 次均出現指定的直接斷言失敗，每次復原後都比對 350 份來源、腳本與測試摘要。最後全組 21/21 通過。

| 僅改動隔離副本的這一處 | 實跑失敗案 | 直接失敗原因 |
| --- | --- | --- |
| 忽略組字中的回報 | 1、11 | 覆寫草稿或多行組字不同步 |
| 僅在文字改變時同步組字狀態 | 12 | 全選改成同一字串時提前送出 |
| 不解除組字旗標 | 1 | 選字完成後仍無法送出 |
| 拿掉組字中的傳送檢查 | 1、10 | 組字中及同輪快捷鍵提前送出 |
| 略過原有輸入目標檢查 | 4 | 舊輸入事件覆蓋新話題 |
| 還原時不改變輸入目標的世代 | 8 | 同一話題的舊組字狀態未解除 |
| 略過還原確認中的編輯檢查 | 6 | 等待期間的草稿被改動 |
| 在 UI 回寫前先截到 30,000 字 | 7 | 過長原文沒有完整保留 |
| 放回 `.id(target)` | 13、14 | 新話題與還原後文字框失焦 |
| 每次換目標強制取得焦點 | 15 | 從別處搶走焦點 |
| 只按文字差異決定是否重設 | 14、19 | 同文還原及只送附件留下舊狀態 |
| 回到 `removeAllActions(withTarget: self)` | 16、17、19 | 送出、切換話題或純附件送出後殘留舊的復原或重做 |
| 改讀共用復原管理器 | 17 | 工位和視窗共用了紀錄 |
| 額外清除視窗復原紀錄 | 17 | 無關操作無法復原 |
| 每次重繪都清空歷史 | 18 | 另一成員更新後，本草稿無法復原 |
| 不把復原及重做結果回寫草稿 | 16、18、20 | 文字框與實際草稿不同步 |
| 輸入目標不記錄最後送出的訊息 | 19 | 只送附件後仍有舊的復原紀錄 |
| 選單的復原動作不執行 | 21 | 操作後文字與可用性不符 |
| 選單的重做動作不執行 | 21 | 無法還原至編輯後的內容 |
| 選單永遠允許復原 | 21 | 空歷史仍允許復原 |

第一輪的「不把復原及重做結果回寫草稿」已有 3 個案例失敗，但 30,001 字差異沒有可解析的完整斷言行。改用同樣的全文相等檢查與簡短錯誤訊息，最終三個斷言都可核對。

### 實機與限制

使用同一份 Mac 工位程式，在獨立測試 App 設定合成存檔、假執行器及焦點與復原狀態觀測。由 XCUITest 操作，只連接本機測試程序。

1. 使用 ABC 輸入 `hello world`，按傳送，收到一筆測試回覆。按 ⌘Z 後輸入框仍空白、沒有新的執行器請求，程序繼續運作。
2. 按「開新話題」後不再點選文字框，輸入 `ascii316`。確認文字框仍有焦點，⌘Z 後文字與草稿清空，⇧⌘Z 後回到 `ascii316`，已存草稿也跟上。
3. 復原原注音輸入法。全形 `ｒｅｄ１１２２` 選字完成後送出，假請求只含新字。再次輸入並在組字期間開新話題。空框保有焦點、無舊組字，可直接輸入且沒有多送。這次 XCUITest 按 Return 時文字區多了換行，首次嚴格比對因此失敗，核實換行後接續驗證。送出時 Core 仍依既有規則去除前後空白。
4. 組字中按 ⌘Return 要分辨實際按鍵到達 App 時的狀態。直接向視窗送事件，仍有標記的組字由第 1、10、12 案確認不會送出。實機自動化也觀察到另一種時序，輸入法先解除標記，約 43 ms 後 App 才收到快捷鍵，此時送出已確認的新稿。db6ee57 的對照操作也出現按鍵前後組字已結束且發生送出的情形。只看按鍵前畫面的斷言無法涵蓋兩種順序。保留 #236 人手鍵入核對，不以固定延遲改變已確認內容的傳送方式。
5. OBS 33.0.3 依上節量測，第一輪和最終版各實錄 5.250 秒。QA 工具選集合，AI Room 控制本機錄影，兩輪均有背景和字幕，兩次全部中止讓工位與直播各取消一次。啟停各一次、完整解碼、狀態復原及退出通過。

正式安裝版、人手輸入、其他輸入法、真實模型、語音與 VTS 動作、Windows 均未在這輪驗收。沒有公開推流。
