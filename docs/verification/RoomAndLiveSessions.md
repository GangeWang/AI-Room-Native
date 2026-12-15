# 房間、專案和直播的 Core 交接驗證

Codex 於 2026-12-15 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4、OBS 33.0.3 驗證 [#282](https://github.com/GangeWang/AI-Room-Native/issues/282) 和 [#283](https://github.com/GangeWang/AI-Room-Native/issues/283)。兩輪都從 [#312 合併後的 main](https://github.com/GangeWang/AI-Room-Native/commit/0ec5f912e36b4953e8a849fa281bd2a24a10c459) 比對，保留[啟動期間停止與拒絕後重試](StopCancellation.md)的八個案例。

## 在 Mac 重跑

在各提交的 `macos` 目錄執行。第一輪只用房間和專案的篩選條件，第二輪加上直播。兩輪都執行全量與獨立工位重播。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
rooms='RoomHandoffTests|LoungeAutomationStoreTests|RoundtableStoreTests|RoundtableEngineTests|RoundtableTests|LoungeRoomEngineTests|InterruptedMaterialTests|ProjectFlowCoordinatorTests|ProjectStoresTests|CommandRoomHubTests|CommandRoomStoreTests|CommandRoomDeliveryTests|WorkbenchCLIInjectionTests|WorkstationRuleTests|LegacyProjectEngineTests|ArchitectureBudgetTests|DeskReplayTests|HeadlessDeskHostTests'
live='LiveSessionTests|LiveStoreTests|LiveShowEngineTests|LiveStageSetupTests|LiveStageDirectorTests|LiveStageSettingsTests|LiveRoomTests|LiveBodyToolTests|LiveCueParserTests|VTubeStudioClientTests|NativeVTSTests|VTubeStudioLauncherTests|OBSTests|OBSShowDirectorTests|RecoveryTests|LiveShowHostTests|LiveHotkeyMatcherTests'
swift build --build-tests -j 5
swift test --skip-build --filter "$rooms"          # #282
swift test --skip-build --filter "$rooms|$live"    # #282 加 #283
swift test --skip-build
bash Scripts/test-headless.sh
```

| 本機版本 | 全量 | 通過 | 跳過 | 失敗 | 專項全過 | 獨立工位重播 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [#282 · d918d76](https://github.com/GangeWang/AI-Room-Native/commit/d918d769ff179799374a6143651694820c1b0674) | 1,026 | 1,009 | 17 | 0 | 181 | 5 |
| [加上 #283 · 0aada99](https://github.com/GangeWang/AI-Room-Native/commit/0aada99b61bf8448c411b9727edccb1cd42e32b4) | 1,029 | 1,012 | 17 | 0 | 299 | 5 |

專項包含在全量中。對照 [main 的 macOS 工作日誌](https://github.com/GangeWang/AI-Room-Native/actions/runs/49482348730/job/152328685854) 的 1,021 項及另跑的 5 項，名稱與結果全數保留。新增五項房間與專案測試、三項直播與停止測試。兩輪 17 個跳過項目相同。16 個需啟用 `AIROOM_LIVE_CLI`（含查詢實際發布版本），1 個需 `AIROOM_LIVE_VTS`。逐案結果附在 PR。

## 案例、輸入與實測

[房間交接](../../macos/Tests/AIROOMCoreTests/RoomHandoffTests.swift)、[Mac 排程](../../macos/Tests/AIROOMNativeTests/LoungeAutomationStoreTests.swift)、[直播與停止](../../macos/Tests/AIROOMNativeTests/LiveSessionTests.swift)使用合成資料及測試替身。以下預期均與實際結果一致。

| 代號與測試 | 操作及結果 |
| --- | --- |
| A · testBusyScheduleRetriesOnceInOriginalRoomAfterSelectionChanges | 在 First 排入 One delivery，選到 Second，到期時忙碌。下一秒解除忙碌，兩秒時再觸發，僅原房間 Claude 請求一次、完成一筆，沒有讀外部額度 |
| B · testLiveQueueRefusalDoesNotCountAsDeliveryOrStartAChat | 直播中排入 queue me。第一次拒收不記成功，第二次接受，第三次檢查不重送。一般房間零請求 |
| C · testRoundtableConclusionUsesOnlyTheStoredMeeting | 指定圓桌的會議寫一筆紀要，移除會議後重試與傳入空 ID 都沒有送到其他房間 |
| D · testProjectPreparationPublishesNothingAndDiscussionUsesItsOwnMeeting | 兩位成員與獨立專案目錄。升級草案不發布、不寫入，暫停儲存時拒絕。另建專案的 Discuss 只進專屬會議 |
| E · testScheduleUsesOriginalRoomAfterSwitchAndOnlyOnceWhenIdle | Mac 選第二間房排程、切回第一間。忙碌時不送，解除後讀回存檔，有且僅有一筆訊息和一次成功 |
| F · testGeneratedPictureRemainsAnEncryptedRoomAttachment | 既有圖片測試。請求啟動後草稿清空，附件可讀回 |
| G · testStopTargetsReadTheSameLiveActivityWithoutStores | 依序打開工位、房間、圓桌、舊專案、新專案、直播的狀態。每步只有一個工作回報執行中，閒置全部中止仍通知指揮室一次，不啟動舞台 |
| H · testDirectDoubleStopPreservesAnExistingRecordingAndCancelsOnlyOnce | TestOBS 開始就有手動錄影。直播請求等待回覆時連按停止，零次 StopRecord，原錄影仍在，語音停止及請求取消各一次，一筆中斷 |
| I · testIdleStopDoesNotOpenStageAndRehearsalSharesTheShowVoice | 閒置停止未觸發舞台。先排練 Rehearsal，直播開始再要求 Blocked。共用的語音替身只收到排練及兩句 Live line，字幕符合最後一句 |

[圓桌](../../macos/Tests/AIROOMNativeTests/RoundtableStoreTests.swift)的評審、比稿、比較方案各走完合成流程。分別核對獨立準備和互評、採用後一次性交接、略過評論且只採用成功方案。附件另測安裝前後中斷、復原後匯出、缺檔修復再送。新舊專案及指揮室另驗升級遭拒、取消後不建立分支、回執消失或替換、忙碌、放回、路徑變更、寫入失敗與重試。Git 操作限測試用暫存倉庫。

## 逐項反向驗證

每次只改一次性副本中的一處，重新編譯並檢查失敗測試名稱、斷言與結束碼，隨後還原。第一輪用 `swift test -j 4 --filter` 加對應測試名，第二輪每次在獨立套件跑 `swift test -j 4` 的七項。

| 刻意改動 | 實際命中的斷言 |
| --- | --- |
| #282 派送改讀當前房間 | A 的原房間少了訊息，另一間收到訊息，成員不符 |
| 直播入列直接回傳成功 | B 沒有收到入列呼叫，卻提前記為完成 |
| 省略會議紀要 | C 的執行器請求和紀要均少一筆 |
| 專案發言回呼改成空操作 | D 的專屬會議沒有 Discuss，亦沒有成員請求 |
| 準備升級一律回傳 nil | D 的草案解包失敗 |
| 省略圖片啟動回呼 | F 的草稿仍有文字 |
| Mac 選取一律傳 nil | E 沒綁定房間，執行紀錄、訊息及請求數不符 |
| #283 以房間忙碌旗標代表工位 | G 的活動清單漏報工位、在房間忙碌時多報工位 |
| 以房間忙碌旗標代表直播 | G 的活動清單錯誤，I 在開播後讀到未執行，字幕和語音未達預期 |
| 略過指揮室收尾 | G 的通知計數為零 |
| 移除首次停止守門 | H 的語音停止由一次變成兩次 |
| 允許直播途中排練 | I 的台詞多出 Blocked |

第一輪還原後 A–F 全過，346 份來源、測試與腳本摘要一致。第二輪的獨立 SwiftPM 套件只建置 AIROOMCore 和測試目標，使用 A–D、G–I，對照及還原各七項全過，138 份 Core 檔案摘要一致。

重建獨立套件時採用 Swift tools 5.10、macOS 14 以上。複製 `Sources/AIROOMCore`，測試目標只依賴 AIROOMCore。帶入 RoomHandoffTests、LiveSessionTests、FakeCLIRunner 和既有 CountingQuotaReader、InMemoryState、ScriptedRunner、FakeQuotaReader、TestOBS 替身。對測試套件用 `otool -L` 查核測試執行檔，無直接連結 App、Apple PDF 目標、SwiftUI、AppKit、Combine 或 PDFKit。仍連結 Apple 音訊、繪圖等系統框架，跨平台獨立交付留給 #286。

## OBS 實錄與平台驗證

兩輪都在乾淨副本核對來源摘要，加入僅供測試的回呼計時及雙重停止檢查。先確認沒有佔用中的 OBS、AI Room 或錄影。QA 工具切入已配置的本機測試集合並停在 Scene，AI Room 切換節目場景、載入背景、啟動錄影並送出字幕。工位和直播各有一筆等待中的合成請求時，在同一輪主執行緒連呼兩次 `model.stopAll()`。核對 OBS 自身日誌、執行器紀錄、字幕和原設定，最後用 `ffprobe` 檢查格式及 `ffmpeg -v error -xerror -nostdin -i 錄影.mkv -map 0 -f null -` 全片解碼。

| 版本 | QA 切集合 | AI Room 切節目場景 | 1920 × 1080 H.264／AAC | 開始／結束錄影 | 工位／直播取消 |
| --- | ---: | ---: | ---: | ---: | ---: |
| #282 | 3,415 ms | 5 ms | 5.317 秒 | 各一次 | 各一次 |
| #282 加 #283 | 3,254 ms | 6 ms | 5.269 秒 | 各一次 | 各一次 |

兩輪背景、字幕、解碼、原設定和場景集合復原、關閉均通過，沒有公開推流。OBS 斷線、輸出歸屬、逾時及重試以測試替身驗證。VTS 驗證協定、重連、模型、熱鍵與設定。語音以 SpeechPlaying 替身驗證播放順序與停止。沒有啟動雙 VTS 或用影片音軌判定真人聲。沒有測正式模型、Windows 或正式安裝版全量驗收。

## 靜態檢查與限制

- Mac 保留選取、草稿、畫面通知及平台服務。LoungeSession、ProjectSession、LiveSession 重用既有狀態、配額、引擎和指揮室核准流程。服務由外部注入，沒有增加新的共用協定或第二套狀態。
- 六個 Core 工作沿用 StoppableWork。公開引擎增加唯讀執行狀態和必要的停止操作。Workstation 仍依原順序即時讀取各狀態，最後通知指揮室。OBSController 仍發布完整快照，直播直接使用同一個 OBSShowDirector。
- 核對 #312 的停止旗標、取消重試與廣播收尾順序均保留，未變更存檔格式、既有重播資料或檔案大小上限。WorkbenchModel 維持 42 個方法、28 個實例變數和 3 個 @Published。LegacyProjectEngine 兩個既有擷取警告的內容與基底相同。
- #235、#236、#237 的同版 Mac 完整驗收與 #279 規劃 12 另行簽核。這次的七案獨立驗證只涵蓋上述交接及停止行為。
