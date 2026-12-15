# 明確指定的房間遺失時停止操作

[問題 #309](https://github.com/GangeWang/AI-Room-Native/issues/309) 於 #282 的前置檢查發現。Codex 在 [1e3865e](https://github.com/GangeWang/AI-Room-Native/commit/1e3865e2b6d7ad44a119f6aeb3cff4060fb931eb) 重現，於 [f2a8bbd](https://github.com/GangeWang/AI-Room-Native/commit/f2a8bbddf3807ffb332b04f4e745ade6267b70e9) 修正並驗證。macOS 27.3（26C60）、Apple Silicon、Swift 6.4、OBS 33.0.3。

## 原因及界線

[LoungeStore](../../macos/Sources/AIROOMNative/LoungeStore.swift) 原本先查指定的房間，查不到時改用目前選取的茶歇室。因此從模型直接要求替失去會議室的圓桌整理紀要，可能對另一個房間送出請求。在臨時存檔中實測，修正前收到一筆合成請求、重讀檔案多一筆紀要。一般圓桌頁面會先查房間是否存在，這次沒有從畫面重現。

現在只有省略 ID 時採用目前選取。[LoungeRoomEngine](../../macos/Sources/AIROOMCore/LoungeRoomEngine.swift) 的 resume、pickHand 和 writeMinutes 各自在開始操作前查找 ID。這樣不必在畫面和引擎各維護一套存在性判斷。未改儲存格式、公開介面、執行器或房間 ID 的產生方式。#282 的重構另行追蹤。

## 重跑

從 macos 目錄執行。不提供正式模型或 VTS 的實機開關。

```bash
swift build --build-tests -j 5
swift test --skip-build --filter 'HeadlessDeskHostTests|DeskReplayTests|RoundtableStoreTests|RoundtableEngineTests|LoungeAutomationStoreTests|LoungeRoomEngineTests|ChatDraftBookTests|ProjectStoresTests|ArchitectureBudgetTests|RecoveryTests|WorkbenchCLIInjectionTests'
swift test --skip-build
bash Scripts/test-headless.sh
```

- 全量 1,015 項，998 通過、17 既有跳過、0 失敗。對照 #305 的 1,006 筆，名稱和結果均相符。113 項專項全過，包含在全量中。獨立無畫面重播套件另外 5 項全過。
- 新增三項房間測試和 #305 已在副本測過的六項宿主測試。舊存檔、行數、WorkbenchModel 預算與 Core 匯入限制測試通過。變動 Swift 檔無新增警告。PR 說明附專項、獨立重播與跳過清單，全部原始測試輸出可查 PR 的 macOS 工作日誌。
- 16 項需要正式 CLI，1 項需要實機 VTS。未啟用這些開關，未驗 Windows、正式安裝版總驗收、對外直播或人聲。
- AI Room 控制 OBS 在既有 QA 集合中本機錄影。測試先選待機場景，AI Room 切換節目場景，確認背景、字幕、工位取消及一次停止。錄製 5.317 秒 H.264 與 AAC 的 MKV，ffmpeg 全片解碼成功。原設定及集合已復原，本次 OBS 已關閉。儀器化前核對 343 份來源、測試、資源及腳本與送測版相同。測試工具負責切換 QA 集合，正式開播流程沒有新增這項操作。

## 三項回歸測試

[RoundtableStoreTests](../../macos/Tests/AIROOMNativeTests/RoundtableStoreTests.swift) 使用獨立存放位置、測試用保護器及 FakeCLIRunner。每一項的實際結果都符合下表。

| 案例 | 測資與斷言 |
| --- | --- |
| A · testMissingDeliberationNeverWritesMinutesInTheSelectedLounge | 目前有兩人茶歇室。另一筆圓桌議題指向不存在的 UUID。直接要求 Claude 整理紀要，執行器呼叫數為零、目前房間和重讀存檔均無新增訊息，主檔位元組相同 |
| B · testMissingRoomDoesNotResumeOrDecideForTheActiveMeeting | 兩間會議分別驗證暫停、等待主持人。以失效 ID 繼續或不指定人選時，目前房間維持原狀。指定另一個有效 ID 只改該房間，省略 ID 才改目前房間。沒有模型呼叫 |
| C · testMinutesHonorAnExplicitRoomAndDefaultOnlyWhenOmitted | 先指定另一間房再省略房間，檢查兩次請求及重讀磁碟後每間各一筆紀要 |

### 在臨時副本做的反向驗證

從 Git 根目錄匯出送測版，每次單獨替換 LoungeStore.roomID 的 `roomID ?? activeRoomID`。在副本的 macos 目錄逐次重新編譯下列案例。每次改動後都還原原檔。

```bash
swift test -j 4 --filter 'testMissingDeliberationNeverWritesMinutesInTheSelectedLounge|testMissingRoomDoesNotResumeOrDecideForTheActiveMeeting|testMinutesHonorAnExplicitRoomAndDefaultOnlyWhenOmitted'
```

| 刻意改動 | 實際失敗 |
| --- | --- |
| 恢復原本查不到就改送目前房間的寫法 | A、B 失敗。多出模型呼叫、訊息及檔案寫入，並改變目前會議階段。原版先跑同樣兩項也失敗。C 通過 |
| 永遠使用 activeRoomID | A、B、C 都失敗。有效指定房間也被忽略，兩次紀要都送到目前房間 |
| 只使用傳入的 roomID | B、C 失敗。省略 ID 時不再繼續、處理主持人決定或整理紀要。A 通過 |

還原後 A、B、C 均通過，LoungeStore.swift 的 SHA-256 與送測版一致。

## 沿用 #305 的六項測試

[HeadlessDeskHostTests](../../macos/Tests/AIROOMCoreTests/HeadlessDeskHostTests.swift) 與 [DraftTestClock](../../macos/Tests/AIROOMCoreTests/ChatDraftBookTests.swift) 兩個檔案內容符合上輪補測副本的 SHA-256。防止在同一個回報內再次還原、提前確認或取消，並驗證只有記憶體編輯權時不排程儲存草稿，也不移除附件。六項這次都通過。八種故障注入、實際失敗案例、還原後重跑及前次獨立 OBS 實錄詳見 [#305 合併前補測紀錄](https://github.com/GangeWang/AI-Room-Native/pull/305)。這八種故障在 #305 的隔離副本完成，這次未重複注入。
