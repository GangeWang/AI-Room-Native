# UI 與 Core 分離 03　工位與還原基準

從 `macos` 目錄分別執行以下兩個命令。前者使用實際的 Mac 宿主，後者在乾淨目錄建立只含 Core 與測試替身的套件。兩者讀取同一份固定資料，各自失敗或通過。

```bash
swift test --filter DeskReplayTests
bash Scripts/test-headless.sh
```

[基準檔](../../macos/Tests/Fixtures/desk-replay.json) 記錄於 2026-12-14，在 [2028e7e](https://github.com/GangeWang/AI-Room-Native/commit/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b) 的隔離副本使用 Mac `WorkbenchModel` 和合成資料取得。合併 #289 後的 [86698bc](https://github.com/GangeWang/AI-Room-Native/commit/86698bc740564dabc82e90605b9e8263cb81385f) 已重播，16 個檢查點完全相同。原檔 SHA-256 為 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。

## 讀取結果

| 測試 | 核對內容 |
|---|---|
| `testRecordedDeskAndRecovery` 的 1–6 | 載入、兩名觀察者收到修改前的值、各自取消和釋放、拒絕 30,001 字且保留全文、首次送出、忙碌拒絕、完成回覆。觀察者和超長輸入各自有一個檢查點。 |
| 7–12 | 損壞檔啟動、拒絕編輯和送出、還原等待確認、取消後可編輯但只能留在記憶體、重試等待確認、確認後恢復儲存。未確認前要求主檔與損壞測資逐位元組相同。 |
| 13–16 | 正常啟動、送出、忙碌拒絕、取消。取消必須使用這次請求的 ID，不得產生成功回覆。 |
| `testRestoreDoesNotReplaceARunningDeskOrCancelItsRequest` | 模型工作中直接要求還原，存檔與請求都不變。完成後再試，回到原始草稿。 |
| `testDraftTimerReplacesAndCancelsPendingSaves` | 不等待真實時間。第一次輸入後前進 799 毫秒，再輸入後重新計時，確認第 799 毫秒尚未落盤，第 800 毫秒才寫入最新文字。還原後舊計時器不得回寫。 |

[共用測試](../../macos/Tests/AIROOMNativeTests/DeskReplayTests.swift) 固定一名成員、話題 UUID 和初始日期。帳號和模型改由 `FakeCLIRunner` 代替，測試端在確定請求已登記後才放行或取消。載入失敗時使用當下名冊的成員 ID，避免誤把找不到舊 ID 當成儲存規則生效。每次測試使用新的暫存目錄，測試保護器只負責辨認合成檔案，沒有使用正式鑰匙圈。

比對以檢查點順序和欄位值為準。除了草稿、成員、儲存模式與待確認狀態，也核對磁碟解碼後的指定話題、訊息數、模型輸入標記、呼叫與取消次數。比對不依賴新產生的 UUID 字串或系統時間。測試不會自動產生或更新預期結果。改變既有行為時需另外說明產品決策，並在審查中逐項列出差異。

[Mac 宿主](../../macos/Tests/AIROOMNativeTests/MacReplayHost.swift) 走正式操作入口並關閉背景工作。[無畫面測試轉接器](../../macos/Tests/AIROOMCoreTests/CoreReplayHost.swift) 把測資交給 [HeadlessDeskHost](../../macos/Sources/AIROOMCore/HeadlessDeskHost.swift)。啟動、指揮室中斷、工位、還原與訂閱由產品 Core 負責。[獨立測試腳本](../../macos/Scripts/test-headless.sh) 只取共用案例、執行器替身、基準檔、轉接器和 Core，檢查五項測試都能執行，並拒絕執行檔直接連結 SwiftUI、AppKit、Combine 或 PDFKit。實際仍使用 macOS 平台服務，跨平台建置由 #286 驗收。見[本輪驗證](HeadlessDesk.md)。

［調整 ZCode 2026-12-19 21:12 +08:00：#286 規劃 18 PR 2 起，上面的 `swift test --filter DeskReplayTests` 在 Mac 會跑到兩個宿主：`AIROOMNativeTests.DeskReplayTests`（`MacReplayHost`）和 `AIROOMCoreTests.DeskReplayTests`（`CoreReplayHost`）。共用案例和 `FakeCLIRunner` 在兩個測試目標各有一份逐位元組相同的檔案（SwiftPM 不能讓兩個目標共用一個原始檔），由 `ArchitectureBudgetTests` 比對。Linux 的整套 `swift test` 只跑後者，Linux CI 另外確認五個名稱有列出來並單獨跑一次。測試名稱沒有消失：Mac 原有五個名稱不變，新增 `AIROOMCoreTests.DeskReplayTests` 五個，無畫面套件的 `HeadlessReplayTests.DeskReplayTests` 也不變。］

規劃 05 的設定測試獨立於原本 16 個檢查點。兩端都用 [WorkstationSettings](../../macos/Sources/AIROOMCore/WorkstationSettings.swift) 寫入合成資料，從存檔讀回稱呼、語言、工作目錄、自動檢查更新和各執行端路徑。輸入 39、40、41 個多碼位字元時，預期保留 39、40、40 個。另確認草稿不變且沒有呼叫模型。提醒、檔案放行與寫入失敗另見 [Core 專項測試](../../macos/Tests/AIROOMCoreTests/WorkstationSettingsTests.swift)。

規劃 06 的 `testLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive` 以兩個宿主各驗三種房間清單。只有空清單會在啟動及還原首次存檔前補上茶歇室。只有直播間時不補房，混合清單時保留原 ID 和順序。選取茶歇室仍由 Mac 畫面負責。

## 規劃 04–06 的實作對照

下方盤點表保留規劃 03 錄製當時的狀態。以下項目已有新的入口與測試。

- [儲存與退出](../../macos/Sources/AIROOMCore/ArchiveState.swift)分開判斷能否編輯、寫檔和是否需要確認退出。還原確認期間仍由 Mac 停用背景。
- [設定](../../macos/Sources/AIROOMCore/WorkstationSettings.swift)使用具名操作，[提醒](../../macos/Sources/AIROOMCore/WorkstationRules.swift)在操作時重查可編輯狀態。未變動的欄位不重寫舊稱呼。
- [啟動](../../macos/Sources/AIROOMCore/LaunchSequence.swift)與[還原](../../macos/Sources/AIROOMCore/StateRecovery.swift)共用補房規則。配額判斷沿用 #298 的 `QuotaSignal.blocks`，一般定時訊息保留獨立的送達條件。
- [圓桌](../../macos/Sources/AIROOMCore/RoundtableEngine.swift)區分能否選檔與能否提交。Mac 選檔和開題都需要檔案儲存，執行時重查忙碌、成員及材料。純記憶體測試宿主仍可提交無附件的文字題，見 [Core 測試](../../macos/Tests/AIROOMCoreTests/RoundtableEngineTests.swift)和 [Mac 測試](../../macos/Tests/AIROOMNativeTests/RoundtableStoreTests.swift)。

## 規劃 07、08 的工位與備份

Mac 與無畫面重播均透過 [DeskSession](../../macos/Sources/AIROOMCore/DeskSession.swift) 建立工位、草稿協調器和備份服務。兩端各自使用一份待存草稿。見[還原測資、反向驗證與重跑步驟](DeskSession.md)。無畫面端透過 [正式入口](HeadlessDesk.md) 使用這組服務。

## 規劃 07 的狀態訂閱

[ArchiveState](../../macos/Sources/AIROOMCore/ArchiveState.swift) 和 [ActivityState](../../macos/Sources/AIROOMCore/ActivityState.swift) 各自管理訂閱。呼叫端保留 `observeWillChange` 回傳的訂閱物件，呼叫 `cancel()` 或釋放物件即可解除。原本的 `onWillChange` 仍可使用，單獨更換它不影響其他訂閱。

- 同時使用兩種入口時，先呼叫 `onWillChange`，再通知訂閱者。兩者同步讀到改動前的值。成員更新後才呼叫 `onMembersChange`。
- 通知期間取消另一個訂閱，尚未輪到的回呼會跳過。新訂閱從下一次通知生效。見 [Core 訂閱測試](../../macos/Tests/AIROOMCoreTests/StateObservationTests.swift)。
- Mac 由 [ArchiveStore](../../macos/Sources/AIROOMNative/ArchiveStore.swift) 和 [AgentActivity](../../macos/Sources/AIROOMNative/AgentActivity.swift) 轉送 Combine 通知。[轉接測試](../../macos/Tests/AIROOMNativeTests/SharedStateBridgeTests.swift)檢查兩個轉接器共用狀態、解除與釋放。無畫面轉接器只呼叫正式入口的訂閱方法，由 Core 統一處理存檔、活動與輸入狀態的通知和解除。

另有 [工位測試](../../macos/Tests/AIROOMCoreTests/DeskEngineTests.swift) 檢查 #301 的話題識別。操作介面會拒絕在忙碌時換題，測試直接替換記憶體中的話題 ID，保留工作、成員和回覆 ID。即使其他識別都相同，回覆文字與模型名稱也不能寫入替換後的話題。原話題正常完成時則應保留模型名稱與續談。

## 反向檢查

在一次性副本的 `macos` 目錄執行下列測試。先確認全部通過，再一次只改動表中一處。每次重跑時應只有對應案例失敗，還原後重跑應全部通過。

```sh
swift test --filter 'testStoredTopicRequiresPersistenceEvenWhenStorageIsAvailable|testLegacyCallbackPrecedesSubscriptionsAndMemberUpdates|testAReplyCannotFollowItsMessageIDIntoAReplacementTopic|testLateProgressCannotOverwriteACompletedAnswerOrTheNextRun'
```

| 隔離副本中的改動 | 預期失敗的案例 |
| --- | --- |
| 從 `canOpenStoredTopic` 移除 `state.persistence != nil` 檢查 | Mac 圓桌閒置、允許儲存但沒有檔案儲存位置時，仍應拒絕純文字開題 |
| 在 `WillChangeObservers.send` 把 `legacy?()` 移到訂閱者之後 | 舊回呼、新訂閱、成員更新後通知的順序 |
| 分別移除 `updateReply` 或 `setReplyModel` 的話題 ID 比對 | 更換話題後，舊回覆不得改動新話題 |
| 略過 `setReplyModel` 對 `modelUsed` 的寫入 | 停止未受理而正常完成時，原話題仍要記錄模型名稱 |

只在一次性副本操作。將 JSON 第 5 個檢查點（`normal / busy-reject`）的 `calls` 從字串 `1` 改成 `2`，再執行上面兩條命令。兩端皆應指出第 5 點的 `calls` 不同。還原檔案後兩者都應通過。另可在副本把 `ChatDraftBook.changed` 的延遲改成 801 毫秒，或讓 `DeskEngine` 寫入錯誤的模型回覆，以檢查兩端共用同一份錯誤邏輯時能否抓到。

## 04–11 的操作與事件盤點

下表連到錄製基準當時的程式和既有測試，供後續逐項核對。每列是操作範圍，不代表需要各開一張 PR。「重播通過」限上列情境。「決策待移」先核對原有行為。「補組裝」表示 Core 已有邏輯，仍需在無畫面宿主接好操作。規劃 12 要等所有主要流程都有證據後再驗收。

| 批次 | 操作 | 狀態 | Mac 入口 | Core | 既有測試 | 建議處理 |
|---|---|---|---|---|---|---|
| 04 | 啟動與三態 | 重播通過 | [WorkbenchModel L166](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/WorkbenchModel.swift#L166) | [LaunchSequence L17](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/LaunchSequence.swift#L17) | [LaunchSequenceTests L86](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/LaunchSequenceTests.swift#L86) | 已可由 Core 決定何時停止寫入。移交時傳入啟動所需能力，不要複製流程。 |
| 04 | 還原、取消、確認 | 重播通過 | [WorkbenchModel L359](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/WorkbenchModel.swift#L359) | [BackupCenter L53](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/BackupCenter.swift#L53) | [RecoveryTests L394](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/RecoveryTests.swift#L394) | BackupCenter 已執行資料替換。補驗工作進行中、失敗重試和未儲存附件。清圖快取與視窗選取留宿主。 |
| 04 | 退出判斷 | 決策待移 | [QuitConfirmation L14](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/QuitConfirmation.swift#L14) | [ArchiveState L54](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/ArchiveState.swift#L54) | [QuitConfirmationTests L25](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/QuitConfirmationTests.swift#L25) | 搬移三態與等待還原時的退出理由，NSAlert 留在 Mac。驗證取消退出、正常退出及待確認視窗。 |
| 05 | 成員資料 | 重播通過 | [WorkbenchModel L208](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/WorkbenchModel.swift#L208) | [MemberRoster L18](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/MemberRoster.swift#L18) | [MemberRosterTests L89](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/MemberRosterTests.swift#L89) | 讀取失敗時必須用目前記憶體名冊的 ID。已驗編輯和拒絕，沿用移除成員與清理草稿規則。 |
| 05 | 使用者姓名與設定 | 決策待移 | [SettingsView L38](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/SettingsView.swift#L38) | [Settings L47](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/Settings.swift#L47) | [CoreTests L305](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/CoreTests.swift#L305) | 盤點六個 updateSettings 入口。先驗 39、40、41 字、無法儲存及只在記憶體，再收斂通用寫入。舊設定解碼測試未覆蓋直接修改。 |
| 05 | 忽略及復原提醒 | 決策待移 | [WorkbenchModel L265](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/WorkbenchModel.swift#L265) | [WorkstationRules L40](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/WorkstationRules.swift#L40) | [WorkstationRuleTests L32](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/WorkstationRuleTests.swift#L32) | 核對 ignoreAttention 的 canEdit 與 showIgnoredAttention 的入口差別。直接呼叫、畫面可用性和存檔三者需分開記錄，本次是直接呼叫觀察，仍需驗證畫面。 |
| 06 | 初始房間 | 決策待移 | [LoungeStore L61](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/LoungeStore.swift#L61) | [LaunchSequence L29](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/LaunchSequence.swift#L29) | [LaunchSequenceTests L104](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/LaunchSequenceTests.swift#L104) | 空清單由 Mac 建房，測試宿主目前要求既有房間。應將補預設房的決策交回 Core，選取仍由畫面處理。 |
| 06 | 配額與排程 | 決策待移 | [AutomationStore L24](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/AutomationStore.swift#L24) | [ProjectFlowExtras L114](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/ProjectFlowExtras.swift#L114) | [LiveShowEngineTests L160](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/LiveShowEngineTests.swift#L160) | 對照 LiveStore 和排程的時鐘，驗缺資料、非 ready、過期、已耗盡，合適時共用 QuotaSignal.blocks。 |
| 06 | 圓桌選檔與開題 | 決策待移 | [RoundtableStore L39](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/RoundtableStore.swift#L39) | [RoundtableEngine L70](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/RoundtableEngine.swift#L70) | [RoundtableStoreTests L23](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/RoundtableStoreTests.swift#L23) | 畫面與 Core 都有條件。驗選檔回來前狀態改變，UI 提示保留，Core 仍要拒絕。 |
| 07 | 狀態通知 | 測試宿主 | [ArchiveStore L14](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/ArchiveStore.swift#L14) | [ArchiveState L29](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/ArchiveState.swift#L29) | [WorkbenchSharedStateTests L9](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/WorkbenchSharedStateTests.swift#L9) | 兩個測試宿主都核對雙訂閱、獨立取消及釋放。產品 Core 仍是單一回呼，後續須保留變更前通知與操作後快照的時序。 |
| 08 | 工位發送與取消 | 重播通過 | [DeskStore L88](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/DeskStore.swift#L88) | [DeskEngine L153](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/DeskEngine.swift#L153) | [DeskStoreTests L419](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/DeskStoreTests.swift#L419) | 過長、忙碌、成功和取消均有固定結果。組裝入口保留對話與執行的身分，不搬輸入框和 Finder。 |
| 08 | 草稿與附件 | 補組裝 | [DeskStore L27](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/DeskStore.swift#L27) | [ChatDraftBook L46](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/ChatDraftBook.swift#L46) | [ChatDraftBookTests L31](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/ChatDraftBookTests.swift#L31) | 兩端已驗 800 毫秒時鐘，仍需核對 pendingBackupDrafts 與附件身分。要區分自動儲存上限和按發送拒絕後畫面保留全文。 |
| 09 | 茶歇、直播與排程 | 補組裝 | [AutomationStore L22](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/AutomationStore.swift#L22) | [LoungeRoomEngine L117](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/LoungeRoomEngine.swift#L117) | [LoungeAutomationStoreTests L55](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/LoungeAutomationStoreTests.swift#L55) | 排程目前經 Store 轉交。用合成房間的 ID 固定無人、忙碌、一次性重試和送達結果。 |
| 09 | 評審、比稿、比較方案 | 補組裝 | [RoundtableStore L75](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/RoundtableStore.swift#L75) | [RoundtableEngine L131](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/RoundtableEngine.swift#L131) | [RoundtableStoreTests L282](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/RoundtableStoreTests.swift#L282) | 沿用三種情境的既有測試，重播獨立交稿、停止、交接一次。選取狀態留在 UI。 |
| 10 | 專案與工作副本 | 補組裝 | [ProjectFlowStore L37](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/ProjectFlowStore.swift#L37) | [ProjectFlowCoordinator L70](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/ProjectFlowCoordinator.swift#L70) | [ProjectStoresTests L80](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/ProjectStoresTests.swift#L80) | 交接不依畫面，走一次同意和拒絕。保留舊專案分支、回執身分與失敗重試。 |
| 10 | 指揮室 | 補組裝 | [WorkbenchModel L136](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/WorkbenchModel.swift#L136) | [CommandRoomHub L14](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/CommandRoomHub.swift#L14) | [CommandRoomHubTests L41](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/CommandRoomHubTests.swift#L41) | 專案準備回呼與 UI 選取分離，無畫面端不要觸發真實 Git 推送。 |
| 11 | 直播與 OBS | 補組裝 | [LiveStore L38](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/LiveStore.swift#L38) | [LiveShowEngine L248](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/LiveShowEngine.swift#L248) | [RecoveryTests L248](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMNativeTests/RecoveryTests.swift#L248) | 重用 OBSShowDirector。驗啟動中取消、重試、外部既有錄影及雙停止。實錄與無畫面模擬分別留證。 |
| 11 | 全部中止 | 補組裝 | [WorkbenchModel L273](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMNative/WorkbenchModel.swift#L273) | [WorkstationRules L10](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Sources/AIROOMCore/WorkstationRules.swift#L10) | [WorkstationRuleTests L5](https://github.com/GangeWang/AI-Room-Native/blob/2028e7e53bc55f9cbfc9c895c72790aac4c3c26b/macos/Tests/AIROOMCoreTests/WorkstationRuleTests.swift#L5) | Core 已有停止順序。把 Store 的停止對象組裝抽出，保留指揮室最後處理與重複停止驗證。 |

## #280 動工前先釐清的三項差異

在隔離的 `86698bc` 上觀察到以下結果。這些觀察保留給產品決策，本次沒有將它們寫成必須永遠保持的測試。

- 使用 39、40、41 個「茶」字。前兩組相同。41 字時 `NativeSettings` 初始化和設定頁的長度限制是 40，直接用 `updateSettings` 修改、存檔並讀回則有 41 字。
- 使用損壞的合成主檔進入還原確認，直接呼叫 `showIgnoredAttention()` 和 `updateSettings` 會改動記憶體資料。取消後變更仍在，磁碟原始位元組未變。畫面能否在確認時直接觸發，尚需實測。
- 合成配額在取樣時耗盡，第 60 秒重設。第 60、61、900 秒，`QuotaSignal.blocks` 已解除限制，依 `AutomationStore` 條件計算則仍阻擋。第 901 秒兩者均解除。這是規則比較，沒有使用真實帳號或讓排程發送訊息。
