# Mac 文字框復原與組字驗證（#322、#323）

> #327 最新結果見[複審修復](#複審修復)。下列首輪紀錄對應 `b0ef66c`，保留當時的案例與實測結果。

Codex 於 2026-12-15 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0（27A266a）、Swift 6.4 執行。以 [#326 合併後的 main](https://github.com/GangeWang/AI-Room-Native/commit/982d809bcb15dccf311dc28e7c9e89e27e1ae298) 為基準。候選版 `git rev-parse HEAD:macos` 為 `0a2709fd305f471002cd9231f1a66f5553cc0a3a`。

## 原因和更動

茶歇室、討論、工作需求與人設的文字框在外部替換文字後仍可能重播舊編輯範圍。兩筆文字相同時，復原後續打甚至能把上一筆原文寫回另一筆。另兩條送出路徑會在輸入法組字時讀到舊稿。

- 四欄沿用 [#326 的 DraftEditor](SharedDraftEditor.md)。編輯器管理本欄的復原、重做和焦點。茶歇室依草稿替換次數，討論依專案、還原代數和最近一次使用者發言辨識目標。已受理才換稿。組字中停用送出，動作當下再查一次，避免重繪前的快捷鍵誤送。茶歇室的畫圖入口也檢查組字。
- 工作需求與人設每次更新都可能存檔。[StoredTextEditor](../../macos/Sources/AIROOMNative/StoredTextEditor.swift) 將未確認的字留在畫面。它讀取當前還原或人設替換次數，擋掉還原後第一輪重繪前的舊回呼。舊專案依 `canEdit` 控制編輯，執行仍要求可持久化。
- **結構檢查**。逐一對照原本的送出、拒絕、切換、重設與還原路徑。共用元件無須認識工位以外的業務型別。兩個即時存檔欄位共用同一層組字處理。代價是各資料擁有者要在替換輸入來源時同步通知，尤其同 ID、同文字時。WorkbenchModel 僅轉送既有操作，仍為 42 個方法、28 個實例變數、3 個 Published。架構預算、Core 匯入邊界、舊存檔相容性均通過。無新增外部依賴，Core、存檔格式、套件、Windows 及既有測試未修改。

## 比對與重跑

在 Mac 的專案根目錄執行。Release 在相同原始碼的乾淨副本執行。所有額外選跑獨立計數，不重複加入全量。

```sh
git rev-parse HEAD:macos
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift build --build-tests -j 5
swift test --skip-build --filter 'DraftEditorTests|DeskInputTests|LegacyDiscussionDraftTests|EditorInteractionTests|ArchitectureBudgetTests|RecoveryTests|WorkbenchStopAllTests|ProjectStoresTests|LoungeAutomationStoreTests|MemberRosterTests|SavedStateCompatibilityTests'
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 4 --filter 'DraftEditorTests|DeskInputTests|LegacyDiscussionDraftTests|EditorInteractionTests'
```

| 項目 | 基準 | 候選版 |
| --- | --- | --- |
| Mac 全量 | 1,052 通過、17 跳過 | 1,078 通過、17 跳過、0 失敗 |
| 獨立無畫面重播 | 5/5 | 5/5 |
| [原盤點](MacEditorInventory.md)隔離副本 | 12 通過、13 失敗 | 25/25 |
| 另選跑 | 本輪未重跑基準全套 | Debug 141/141、Release 56/56 |

基準全量沿用 #326 已實測且 macos 目錄完全相同的結果（`c449e83e5d0ce594cfa67a8ab9ef8ce2d701fa22`），與 [main 的 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49557955320/job/152589528782) 核對 1,074 個名稱和結果均一致。候選版保留全部既有結果，唯一新增是下列 26 案。候選版 CI 請另見 PR 的 macOS 工作日誌。

這次在兩版各重跑原盤點 25 案。測試端配合 #321 更新草稿存取，隔離副本用 Objective-C 捕捉 AppKit 例外。基準仍有九次復原越界、兩次跨對象續寫存檔、兩次組字送舊稿。候選版清除這 13 個失敗，四個彈窗關閉重開的對照都通過。原盤點在無法復原時可能略過續打，所以另以 E10、E11 強制續打並重讀存檔。

第一批正式測試先放到基準，15 案有 14 案失敗，取消組字的 E14 通過。開發中又驗到回答加稱呼後無法送出、還原後舊回呼覆寫、空白人設重設仍可重做、上一筆回寫清掉下一筆組字，以及送完立即填回同文仍能復原。各項修好後再跑 E20–E23、E26 及全量。這些開發中的失敗與原盤點分開記錄。

## [26 個正式案例](../../macos/Tests/AIROOMNativeTests/EditorInteractionTests.swift)

用 NSHostingView 掛載正式畫面，暫存 LocalStateStore、測試保護器和 FakeCLIRunner，不開背景工作。長稿為 `字draft-123456789`。E01–E09 先確認舊稿有復原紀錄，換稿後檢查復原和重做均已清空，再呼叫復原確認文字未變。若仍有歷史就直接報錯，避免 AppKit 越界中止整套測試。

E05、E15 對應 [#325 的兩條審查意見](https://github.com/GangeWang/AI-Room-Native/pull/325#issuecomment-7736413688)。專案按鈕以 1190 × 940 測試視窗內的滑鼠按下、放開事件操作，點擊位置相對討論框左下角往右 42、向下 30 點。若日後調整版面，需一併檢查點擊位置。E12、E13 全選 `previous-draft` 再以 `setMarkedText` 標記 `全形輸入１２３`。下列預期在 Debug 與 Release 均成立。

| 案例 | 測試方法 | 輸入、操作與實際結果 |
| --- | --- | --- |
| E01 | `testRoomSendClearsHistory` | 茶歇室輸入長稿，⌘Return 送出。房間第一則是原稿，請求一次，清空且保留焦點。 |
| E02 | `testNewRoomClearsHistory` | 同樣長稿，新增不帶舊內容的房間。切換 ID，零請求，清空且保留焦點。 |
| E03 | `testSelectRoomClearsHistory` | 改選第二個茶歇室。ID 改變，零請求，清空且保留焦點。 |
| E04 | `testImageRequestClearsParentHistory` | 切至 Codex 所在房間，呼叫畫圖流程，無參考圖。一次請求，父欄位清空且保留焦點。 |
| E05 | `testDiscussionButtonOnlySendsTheSelectedProjectAndClearsItsHistory` | A 填 `only-for-project-A`，從清單切到 B，空稿按討論零請求。再填 `only-for-project-B` 按討論，Claude、Codex 依序各收到一次且只含 B 稿。A 稿保留、B 稿清空。重讀存檔，A 無討論，B 三則且第一則為 B 稿。 |
| E06 | `testSwitchingTasksDropsOutOfRangeUndo` | 工作需求由 `task-A` 改為長稿，切換到 B，保留 B 的短字串 `B`。 |
| E07 | `testMemberSwitchDropsOutOfRangeUndo` | Claude 人設由 `persona-A` 改為長稿，切至 Codex，保留 `B`。 |
| E08 | `testMemberResetDropsOutOfRangeUndo` | 相同起點，重設 Claude，文字框和人物卡都為空。 |
| E09 | `testPersonaReplacementDropsOutOfRangeUndo` | 相同起點，以 `updateMember` 外部替換人設，兩處均為 `B`。 |
| E10 | `testEqualTaskSwitchCannotWritePreviousTaskToNewProject` | A 需求改成與 B 相同的長稿，切 B 後嘗試復原再輸入 `!`。重讀 A 未變，B 是長稿加 `!`。 |
| E11 | `testEqualPersonaSwitchCannotWritePreviousPersonaToNewMember` | Claude 人設改成與 Codex 相同的長稿，切 Codex 後嘗試復原再輸入 `!`。重讀只有 Codex 多出 `!`。 |
| E12 | `testRoomComposingBlocksImmediateAndRenderedShortcutsUntilCommit` | 茶歇室組字後立刻及重繪後各按 ⌘Return。零請求、零留言，標記仍在。確認 `已選字` 再送一次，唯一請求不含舊稿，存檔只有這則使用者發言。 |
| E13 | `testDiscussionButtonCannotSendMarkedTextAndSendsOnlyTheCommit` | 專案組字後按討論。零請求、零討論且保留標記。確認 `已選字` 再按，兩個請求都含確認文字且無舊稿，存檔只有這則使用者發言。 |
| E14 | `testCancellingMarkedReplacementsCannotSendEitherOldDraft` | 兩欄全選舊稿後組字，以空字串取代標記範圍。快捷鍵和按鈕均未送出。輸入 `new project` 再按，討論首則吻合且共兩個請求。 |
| E15 | `testDiscussionEditorTracksStorageAvailabilityAndRetainsDraft` | 只將暫存目錄的存檔改為 `unreadable`。還原待確認時 `original` 可見、不可編輯。取消後僅記憶體模式可改成 `memory`、按鈕不能送、檔案未變。重新確認還原後空稿可編輯，輸入 `restored`，按鈕送出兩個請求。 |
| E16 | `testUncommittedTaskAndPersonaStayOutOfStorageDuringRedraws` | 工作需求、人設組字時另改座右銘觸發重繪。存檔仍為 `task-A`、`persona-A`，確認後分別為 `confirmed task`、`confirmed persona` 且座右銘保留。 |
| E17 | `testRestoreWithIdenticalRecordsResetsActiveEditors` | 同 UUID、同內容還原後，工作需求和人設舊歷史均清除，重讀仍為長稿。 |
| E18 | `testRoomSwitchDropsRedoEvenIfBothDraftsAreEmpty` | 房間一輸入後復原至空，切到同為空字串的房間二。清除重做，保留焦點。 |
| E19 | `testRefusedRoomSendKeepsTheDraftAndUndo` | 送出 8,001 個「字」被拒。零請求，畫面與草稿保留，可復原至空。 |
| E20 | `testRoomAnswerPrefixEndsCompositionWithoutLeavingSendLocked` | 標記 `answer` 時開始回答 Claude 問題。加上 `@` 開頭的稱呼，結束組字，焦點保留，⌘Return 送出一次。 |
| E21 | `testSameIDRestoreRejectsUpdatesFromThePreviousNativeViewsBeforeRedraw` | 同 ID 還原後、重繪前向舊框寫入 `late task`、`late persona`。畫面和重讀的資料仍為 `task-A`、`persona-A`。 |
| E22 | `testResetOfAlreadyEmptyPersonaRemovesItsRedo` | 已空白人設輸入 `temporary` 後復原為空，再重設。舊重做失效，存檔仍空白。 |
| E23 | `testNewCompositionInSameTurnAsTaskEditSurvivesRefresh` | 工作需求確認 `committed` 後同一輪立即標記 `新字`。重繪保留新標記，磁碟仍為前值，確認後才存入新字。 |
| E24 | `testRoomWithIdenticalMarkedReplacementRequiresConfirmation` | 用同文 `same` 覆蓋茶歇室原稿並立即按 ⌘Return。零請求且仍標記，解除標記後再按才送一次。 |
| E25 | `testRefusedDiscussionKeepsUndoAndTheOtherProjectsDraft` | 專案 A 的 `start` 換成三個空格，按討論被拒。零請求，復原後回到 `start`，B 稿仍是 `keep`。 |
| E26 | `testAcceptedDiscussionRefilledBeforeRedrawHasNoOldHistory` | 受理討論後在重繪前立即填回同一長稿。兩個請求完成，文字和焦點保留，前一次歷史已清除。 |

## 反向驗證

隔離副本先跑輸入組 56/56。每次只改表列一處，在 macos 目錄執行 `swift test -j 4 --filter 'EditorInteractionTests.方法名稱'`。多案同時以 `EditorInteractionTests.(方法一|方法二)` 篩選。每次均成功編譯並由指定方法的斷言失敗。逐次還原後比對 358 個受版本控制的檔案，全部一致。表內 17 次共 27 筆直接失敗，逐名去重後涵蓋 26 個方法，E05 命中兩次。全部還原後再跑 `swift test -j 4 --filter 'DraftEditorTests|DeskInputTests|LegacyDiscussionDraftTests|EditorInteractionTests'`，56/56 通過。

| 次序 | 刻意改動 | 失敗案例 | 失敗原因 |
| --- | --- | --- | --- |
| 01 | `ProjectsView.swift` 只讓討論按鈕改送第一個專案，編輯框仍指向 B | E05 | 請求夾帶 A 稿、A 被清空且討論落到 A，存檔和 B 畫面不符。 |
| 02 | `ProjectsView.swift` 只刪討論欄的 `.disabled(!store.canEdit)`，底層限制保留 | E15 | 等待確認時原生框 `isEditable` 仍為真。 |
| 03 | `DraftEditor.swift` 外部替換後略過 `clearHistory()` | E01–E09 | 九條清空或短文路徑均留有舊歷史。 |
| 04 | `DraftEditor.swift` 只比對 UTF-8 內容，不比對輸入對象 | E10、E11 | 復原再續打使 B 存成 `task-A!` 或 `persona-A!`。 |
| 05 | `RoomView.swift` 茶歇室略過組字回呼，保留舊稿和可送出狀態 | E12 | 提前產生請求和留言，組字被中斷。 |
| 06 | `ProjectsView.swift` 討論欄略過組字回呼，保留舊稿和可送出狀態 | E13 | 提前產生請求和討論，組字被中斷。 |
| 07 | `StoredTextEditor.swift` 每次標記立即寫回綁定 | E16 | 重繪時兩個存檔欄位已是未確認的全形字。 |
| 08 | `StoredTextEditor.swift` 舊編輯器回呼只查啟用狀態，不核對當前還原代數 | E21 | 還原後，兩個畫面和磁碟都被遲到的寫入覆蓋。 |
| 09 | `StoredTextEditor.swift` 只要綁定文字改變就清除組字 | E23 | 上一筆確認回傳時，`新字` 被 `committed` 蓋掉。 |
| 10 | `WorkbenchModel.swift` 重設時不通知人設已替換 | E22 | 同為空字串仍可重做舊輸入。 |
| 11 | `WorkbenchModel.swift` 還原完成時不通知人物卡 | E17 | 相同 ID 和文字仍留下舊人設歷史。 |
| 12 | `ProjectsView.swift` 討論輸入目標的 `lastSubmission` 固定為 nil | E26 | 送出前後同文，編輯框仍可復原上一稿。 |
| 13 | `LoungeStore.swift` 茶歇室替換時不遞增 `draftGeneration` | E18、E20 | 換空房仍可重做。回答加稱呼後快捷鍵被鎖住，零請求。 |
| 14 | `LoungeStore.swift` 茶歇室送出被拒時也清空 | E19 | 8,001 字原稿和歷史消失。 |
| 15 | `RoomView.swift` 只移除送出動作當下的組字判斷，保留按鈕停用條件 | E24 | 畫面更新前快捷鍵已送出同文候選，標記消失。 |
| 16 | `RoomView.swift` 茶歇室整個編輯回呼忽略空字串 | E14 | 取消時畫面清空，草稿卻還是 `全形輸入１２３`。 |
| 17 | `LegacyProjectStore.swift` 忽略引擎拒絕討論的回傳值，照常清稿 | E25 | 三個空格被清空、無法復原到 `start`。 |

另做過一次 E14 變體，僅讓茶歇室草稿忽略空字串，組字旗標照常解除。按鍵後「沒有請求」斷言直接失敗，多出的請求也使後續等待恰好兩個請求逾時。這次有連帶逾時，未計入表列 17 次。還原後重跑 56/56。表中第 16 次改讓整個回呼漏接清空事件，單獨驗到草稿殘留。

## OBS 與驗收範圍

- 依[本機實錄步驟](RoomAndLiveSessions.md)核對隔離副本後加入觀測測試。AI Room 控制 OBS 33.0.3，檢查背景及字幕，連續兩次全部中止。工位及直播各取消一次，錄影啟停各一次。1920 × 1080、H.264 和 AAC，5.184 秒。用 `ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -` 解碼完整檔案，原設定檔、場景集合復原後退出。未對外推流。
- 17 個既有跳過項目需另開 CLI、線上服務或雙 VTS。Antigravity 4、指揮者 2、指揮室整合 1、工作副本 2、模型清單 2、版本查詢 1、ZCode 4、雙 VTS 1。
- 上述本機測試由 Codex 執行，未計入其他人的驗收。未替換正式安裝版。原生輸入事件為程式合成，真人輸入法選字、取消、快捷鍵與實體滑鼠的時序仍留 #236。未跑真實模型、VTS 或 Windows。

## 複審修復

Codex 於 2026-12-15 依 [Claude 的實測回饋](https://github.com/GangeWang/AI-Room-Native/pull/327#issuecomment-7738830618) 修正按「回答」後打字落在稱呼前面的回歸，並補三個測試缺口。修前為 [b0ef66c](https://github.com/GangeWang/AI-Room-Native/commit/b0ef66cd1dcf38dbd37327a598b4ae609eaacba6)。本輪交付的 `git rev-parse HEAD:macos` 是 `4f8f8ae508b2fbd8c79e51508220645e9dc80ae1`。Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4。

### 原因與影響

加上稱呼會替換草稿，原本 `DraftEditor.display` 一律把游標放在開頭。首輪 E20 檢查了焦點、組字與送出，沒檢查插入位置。這輪由茶歇室在回答時指定替換後將游標放在文末，按 AppKit 的 UTF-16 位置計算。未替換文字時保留選取。其他呼叫端沿用原本的開頭位置。

核對共用元件的四個呼叫點及回答、拒絕送出、切換和還原路徑。代價是共用元件多一個有預設值的選項，元件仍只處理文字位置，無須知道茶歇室或提問。正式程式只動 [RoomView](../../macos/Sources/AIROOMNative/RoomView.swift) 與 [DraftEditor](../../macos/Sources/AIROOMNative/DraftEditor.swift)。未改 WorkbenchModel、Core、存檔、測試資料或 Windows。架構預算及舊存檔相容性通過。

### 同案對照

在 [main 982d809](https://github.com/GangeWang/AI-Room-Native/commit/982d809bcb15dccf311dc28e7c9e89e27e1ae298) 的隔離副本僅放入測試用的模型、視窗、焦點輔助方法與下表 E27–E30。main 執行 `swift test -j 4 --filter 'EditorInteractionTests.testRoomAnswer'`，修前 PR 使用相同篩選及 `-j 5`。修後重點選跑包含同一段測試，三版依方法名稱比對四案。E27–E29 以 `answerQuestion` 加入稱呼，在仍有焦點的原生文字框以當下選取位置 `insertText("好", replacementRange: field.selectedRange())`，同時核對文字框和記憶體草稿。

| 草稿 | main | b0ef66c | 修後 |
| --- | --- | --- | --- |
| 空白 | 位置 13 | 位置 0，`好@Claude Code ` | 位置 13，`@Claude Code 好` |
| `abc` | 位置 16 | 位置 0，`好@Claude Code abc` | 位置 16，`@Claude Code abc好` |
| 第一行、換行、🫖 | 位置 19 | 位置 0，「好」出現在稱呼前 | 位置 19，最後一行為 🫖好 |
| `@Claude Code abc` 選取最後三字 | 保留選取 | 保留選取 | 保留選取 |

用 Swift 核對 `"@Claude Code 第一行\n🫖"`，`String.count` 是 18，`utf16.count` 與 `NSString.length` 都是 19。這是文字框的插入位置單位，草稿和存檔的編碼維持原樣。

### 正式案例和結果

新增 E27–E34，補強 E20 及一項工位測試。[編輯互動測試](../../macos/Tests/AIROOMNativeTests/EditorInteractionTests.swift)和[工位測試](../../macos/Tests/AIROOMNativeTests/DeskInputTests.swift)使用首輪相同模擬環境。以下預期均在 Debug、Release 通過。E31 以測試視窗滑鼠事件點擊正式按鈕，位置相對茶歇室編輯框右下角往左 118、向下 34 點。同一位置在組字結束後必須能開啟彈窗，以免漏點按鈕造成誤判。

| 案例 | 測試方法 | 操作及結果 |
| --- | --- | --- |
| E20 | `testRoomAnswerPrefixEndsCompositionWithoutLeavingSendLocked` | 組字 `answer` 時按回答，結束組字、保留焦點，游標在文末。不再輸入，直接按 ⌘Return，送出一次，房間發言是加上稱呼的原文。 |
| E27 | `testRoomAnswerTypesAfterMentionInEmptyDraft` | 空稿按回答。位置 13，輸入後畫面和茶歇室草稿均為 `@Claude Code 好`。 |
| E28 | `testRoomAnswerTypesAfterMentionAndExistingDraft` | 原稿 `abc`。位置 16，輸入後兩處均為 `@Claude Code abc好`。 |
| E29 | `testRoomAnswerUsesUTF16AfterMultilineDraft` | 原稿為 `第一行`、換行及 `🫖`。AppKit 位置 19，輸入在表情符號之後，兩處一致。 |
| E30 | `testRoomAnswerWithoutPrefixChangePreservesSelection` | `@Claude Code abc` 原先選取 `abc`，按回答不重複加稱呼，原選取保留。輸入後只取代 `abc`。 |
| E31 | `testRoomDrawButtonWaitsForTheConfirmedDraft` | 在有 Codex 的房間，以 `全形輸入１２３` 覆蓋 `old request` 並保持組字。點「畫圖」不開彈窗、不打斷組字。確認為 `已選字` 再按，畫圖彈窗帶入這三字，無模型請求。 |
| E32 | `testRevertingTaskReplacementDoesNotReviveDiscardedComposition` | 工作需求 `task-A` 組字時存檔仍為原文。外部改為 `external change` 再改回 `task-A`，先前候選不再出現，續打並重讀得到 `task-A!`。 |
| E33 | `testProjectTaskEditorTracksStorageAvailability` | 暫存檔改成 `unreadable` 再還原。待確認時原生工作需求欄不可編輯，直接寫 `blocked` 也被擋下。取消後記憶體可改為 `memory only`，檔案不變。確認還原後可編輯，重讀為 `saved task`。 |
| E34 | `testRoomAnswerContinuesAfterMarkedTextBeforeSending` | 同 E20，但在按 ⌘Return 前先續打「好」。草稿和送出後第一則發言均為稱呼加 `answer好`，只送一次。 |
| 工位 | `testNewAndReopenedTopicsKeepKeyboardFocus` | 工位另開話題後重開原非空草稿，焦點留在編輯器，游標仍位於開頭。 |

### 反向與還原

本輪重跑[原有 01–17 組](#反向驗證)，再驗下列 8 組。先測 13 及 18–25，再驗 01–12、14–17。逐次只套用該列變動，以 `swift test -j 4 --filter 'EditorInteractionTests.(方法一|方法二)'` 選取該列，工位以 `DeskInputTests.testNewAndReopenedTopicsKeepKeyboardFocus` 選取。每列都成功編譯，由表列斷言失敗。25 組涵蓋 34 個編輯互動方法與 1 個工位方法。每次還原後比對 358 份檔案，全部相同。隔離副本改動前與全部還原後各跑輸入組，兩次均為 64/64。

| 次序 | 刻意改動 | 失敗案例 | 失敗原因 |
| --- | --- | --- | --- |
| 18 | `DraftEditor.swift` 一律將游標設為 0 | E20、E27–E29、E34 | 回答後游標回到開頭，續打內容落在稱呼前面。 |
| 19 | `DraftEditor.swift` 將 `text.utf16.count` 換成 `text.count` | E29 | 多行稿的游標實際在 17，應為 19。「好」跑到 🫖 之前。 |
| 20 | `DraftEditor.swift` 所有欄位換稿都移至文末 | 工位 | 原稿重開後游標位於 16，應為 0。 |
| 21 | `RoomView.swift` 同時移除畫圖動作和停用條件的組字判斷 | E31 | 組字期間就開啟畫圖彈窗。這一列驗兩道保護同時缺失的情況。 |
| 22 | `StoredTextEditor.swift` 在來源失效時不清理暫存 | E32 | 原稿回來後顯示舊候選 `全形輸入１２３`，續打把錯字寫進檔案。 |
| 23 | `ProjectsView.swift` 僅移除 `canEditTask` 的 `store.canEdit` 條件 | E33 | 等待還原確認時原生欄位還可輸入。底層寫入檢查仍在。 |
| 24 | `LegacyProjectStore.swift` 僅刪除 `updateProjectTask` 的寫入檢查 | E33 | 欄位仍停用，直接呼叫卻改動工作需求。 |
| 25 | `LoungeStore.swift` 已有稱呼時也用相同內容替換草稿 | E30 | 選取從 `{13, 3}` 變成 `{16, 0}`，原本選取的文字沒有被取代。 |

開發期間有兩個額外觀察。最早把續打放進 E20 時，第 13 組只有 E18 失敗。原因是續打剛好解除殘留的組字狀態。拆成 E20 直接送和 E34 續打再送後，第 13 組重新抓到 E18 和 E20。第 24 組初次直接驗到工作需求被改成 `blocked` 後，又因等待舊文字逾時。現在 E33 在驗到錯寫時立即報錯。開發中的兩次改版只調整測試，正式原始碼雜湊相同。

### 全量、實錄和限制

從根目錄執行。沿用[首輪完整指令](#比對與重跑)，下列是另外選跑的範圍。Release 用乾淨副本。

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 4 --filter 'EditorInteractionTests.test(RoomAnswer|RoomDraw|RevertingTask|ProjectTaskEditor)|DeskInputTests.testNewAndReopenedTopicsKeepKeyboardFocus'
swift test -j 4 --filter 'DraftEditorTests|DeskInputTests|LegacyDiscussionDraftTests|EditorInteractionTests'
```

- **Codex 本機**。重點 10/10，Debug 專項 149/149，Release 輸入 64/64，原盤點隔離副本 25/25。Mac 全量 1,086 通過、17 既有跳過、0 失敗，無畫面另 5/5。逐名核對 [b0ef66c 的 CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49564297778/job/152612160007) 及首輪本機清單，1,100 筆原有結果未變，另增 8 案。選跑不重複計入全量。
- **本機錄影**。AI Room 控制 OBS 33.0.3，三輪依序錄得 5.269、5.250、5.269 秒。每輪核對背景、字幕，連按兩次全部中止，直播和工位各取消一次，錄影啟停各一次。1920 × 1080、H.264 與 AAC，依[實錄步驟](RoomAndLiveSessions.md)完整解碼，設定檔和場景集合皆復原後退出。沒有對外推流。
- **仍待驗證**。上方 Claude 留言指向修前版本。修後 CI 以本次提交的 GitHub Actions 為準。17 項外部測試跳過原因同首輪。未換正式安裝版，未使用真實模型、雙 VTS 或 Windows。真人輸入法和實體滑鼠時序仍由 #236 驗收。
