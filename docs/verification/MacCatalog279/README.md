# 將畫面字典與狀態標籤移出 Core，保留既有存檔用語

基底 [e43eae6](https://github.com/GangeWang/AI-Room-Native/commit/e43eae641d900474a78b7a8188240ab74df46308)，程式 [59b1e8a](https://github.com/GangeWang/AI-Room-Native/commit/59b1e8afa62b73d9e6a415ebc95da3907db67306)，macos 樹為 `48ce9af40c5ec234dfb02a9d5857798941dffbb4`。本階段在本機完成 #279 部分工作，#236 與 #279 尚未簽核。

## 改動與 SOLID

原有畫面詞典既負責 UI，也替工作流程組合存檔文字。這次按單一職責與依賴反轉拆開。AIROOMPresentation 只依賴 AIROOMCore。Mac 在呈現端取得字典、專案階段和檔案變更標籤。Core 不再引用 LocalizedUI。原來寫入歷史的 8 種雙語文字由套件內的 ArchiveText 提供，舊記錄、模型輸入和存檔格式維持原樣。

[129 鍵與位置](catalog.tsv)列出 121 個畫面鍵及 8 個紀錄鍵。Mac 對後者沿用相同字串，未知值原樣退回。[57 處呼叫](records.tsv)中 13 處改用明確的紀錄種類，另 44 處保留原文，包含茶歇室的三種自然結束理由。原本就只顯示中文的訊息沒有順帶改譯。

Swift 程式在套件內使用 LocalizedUI 需匯入 AIROOMPresentation。這個新模組供宿主與介面測試使用，未新增公開套件產品。既有 AIROOMCoreTests 中的語言與圓桌翻譯測試保留原名並匯入呈現模組。另用獨立無畫面套件和單獨的 Core 編譯核對正式依賴，沒有將呈現模組帶進核心或兩個工具。未增加 WorkbenchModel 成員。

## 實測

Codex 於 2026-12-16 15:59 +08:00 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0（27A266a）、Apple Swift 6.4 實測。

Mac 全量 1,214 通過、17 既有跳過、0 失敗。無畫面 194/194，Debug 與 Release 重點各 312/312。與上一版 1,418 筆結果逐名一致，新增 7 筆全過。搬移前後各 23/23，10 組反向逐次還原各 7/7。六項架構檢查、檔案行數和目標相依核對通過。

1. 自 e43eae6 的完整舊字典固定 129 筆中英文預期，寫入 Tests/Fixtures/interface-279.json。SHA-256 為 `458bbe0b8dfc453676bd8722b5faab269b0c7b1868b0f38d1f9558d20d2e8afb`。兩版各比對 258 個字串結果、六個專案階段與三個檔案變更類型的雙語輸出。另以空白、未知鍵、換行、表情、尾端空白及兩個未翻譯的停止訊息核對原文保留。
2. 同一個茶歇室先用繁中再用英文送出「茶歇室」。JSON 往返後顯示名稱依序為「你」、You，兩段使用者正文都仍是「茶歇室」。工位用英文啟動，讓替身拋出同文字的錯誤，切回繁中再讀取存檔。英文錯誤標頭和原始中文詳細原因都保留。
3. 複查 10 份 Core 來源檔的 57 處呼叫，逐一驗證舊字典是否命中及改寫後的原始碼。另確認固定重播、舊專案與指揮室通知、串流文字及資料保護測試。沒有增刪舊版測試名稱。
4. 執行 `swift package describe --type json` 確認 AIROOMCore 無 target 依賴，AIROOMPresentation 只依賴 AIROOMCore，AIROOMBody、AIROOMCommand 只依賴 Core。另在 macos 執行 `swift build -j 5 --scratch-path "$(mktemp -d)" --target AIROOMCore`，乾淨目錄只產生 AIROOMCore.swiftmodule。這是 macOS 主機的獨立建置，跨平台交付另由 #286 驗收。

第一次準備驗收副本時，Git 清單仍有搬移前的路徑，腳本在啟動 OBS 前停止。暫存檔案搬移後重建，逐一核對 399 份輸入的 SHA-256，僅於隔離副本加上測試入口。使用 OBS 33.0.3 的 QA 場景和合成來賓。AI Room 完成切場景、送字幕、啟動本機錄影及連按兩次全部中止，直播與工位各取消一次，收到了字幕與啟停回覆。H.264 1920×1080、AAC 共 5.184 秒，以 `ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null -` 完整解碼成功。原設定和場景復原，退出本次 OBS。

[全量與重點逐名結果](cases.tsv)按宿主分列，短線代表未執行。[兩版對照](comparison.tsv)使用同一份新測試。既有固定重播的 SHA-256 維持 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。兩個宿主各自核對 03 的 16 個檢查點。

對 860 版的 1,304 筆結果做中間版預檢，全數相符。10 種驗收資料異常均被拒收，完整還原後結果相同。

## 重跑

從倉庫根目錄開始。

```bash
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'StreamOutputCompatibilityTests|DeskEngineTests|DeskReplayTests|ProjectStoresTests|LoungeRoomEngineTests|LiveShowEngineTests|LiveSessionTests|RoomHandoffTests|SmallEngineTests|ArchitectureBudgetTests|WorkbenchStopAllTests|RoundtableEngineTests|InterfaceLanguageTests|ProjectOutputCompatibilityTests|ProjectPresentationTests|LiveOutputCompatibilityTests|DeskPresentationTests|ProjectStorageTests|SuspendedWorkflowTests|ProjectFlowCoordinatorTests|QuotaAndStateTests|ProtectedWriteTests|CommandRoomStoreTests|CommandRoomHubTests|CommandRoomEngineTests|CommandRoomDeliveryTests|CommandWorktreeTests|CommandPresentationTests|RoundtableTests|RoomPresentationTests|CatalogCompatibilityTests|ImageGenerationEngineTests|ScheduleAndReferenceTests|BackupPresentationTests|AutomationEngineTests'
swift test --skip-build
swift test -c release -j 5 --filter 'StreamOutputCompatibilityTests|DeskEngineTests|DeskReplayTests|ProjectStoresTests|LoungeRoomEngineTests|LiveShowEngineTests|LiveSessionTests|RoomHandoffTests|SmallEngineTests|ArchitectureBudgetTests|WorkbenchStopAllTests|RoundtableEngineTests|InterfaceLanguageTests|ProjectOutputCompatibilityTests|ProjectPresentationTests|LiveOutputCompatibilityTests|DeskPresentationTests|ProjectStorageTests|SuspendedWorkflowTests|ProjectFlowCoordinatorTests|QuotaAndStateTests|ProtectedWriteTests|CommandRoomStoreTests|CommandRoomHubTests|CommandRoomEngineTests|CommandRoomDeliveryTests|CommandWorktreeTests|CommandPresentationTests|RoundtableTests|RoomPresentationTests|CatalogCompatibilityTests|ImageGenerationEngineTests|ScheduleAndReferenceTests|BackupPresentationTests|AutomationEngineTests'
bash Scripts/test-headless.sh
```

以 git archive 解出 e43eae6 的 macos，保留原本 396 個輸入，只加入同一份 Tests/Fixtures/interface-279.json 和 Tests/AIROOMNativeTests/CatalogCompatibilityTests.swift。兩版各跑 `swift test -j 5 --filter 'CatalogCompatibilityTests|InterfaceLanguageTests|testTheOverflowMessageHasAnEnglishTranslation|StreamOutputCompatibilityTests|ProjectOutputCompatibilityTests'`。

每次只在乾淨副本套用 [mutations.tsv](mutations.tsv) 的一筆替換，檔名相對於 macos/Sources。以同一條件跑對照、改壞及逐次還原。每組都能編譯，逐名核對失敗原因及實際測試後立即還原。

```bash
swift test -j 5 --filter 'testAllCatalogEntriesKeepTheirChineseAndEnglishText|testUnknownMessagesAndUserTextAreReturnedVerbatim|testAllProjectPhasesAndFileChangesRemainBilingual|testChangingLanguageKeepsPreviousOwnerLabelsAndLiteralMessages|testDeskFailureIsSavedInTheChosenLanguageWithoutTranslatingModelDetails|testLegacyReviewKeepsTheLongestFrameAndAllowsShorterFailure|testLegacyTaskFailureReplacesLongProgressInBothLanguages'
```

## 驗證界線與待辦

17 個既有跳過均與上一版同名，涵蓋 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、版本查詢 1、VTS 1、ZCode 4。需要實帳號、真實 VTS 或線上服務的選用測試未開啟。ZCode 只做離線測試。未驗正式安裝版全流程、真人輸入法、真實 VTS、可聽音量、對外直播或 Windows。以上均為本機驗證，未列入其他 PR 的 CI 或 Claude 的審查。

本版完成 #279 已列出的 4 處畫面文字判斷和 129 鍵分離。簽核前需將已合併的候選版用於 #236 Mac 完整實機驗收和 #279 雙宿主重播，覆核 #235、#237 與當版不變量後才建立 A 段基線。
