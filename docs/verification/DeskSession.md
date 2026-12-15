# 工位、草稿與還原前備份的共用入口

Codex 於 2026-12-15 在 Apple Silicon Mac 執行。[送測版本 8e1bb7b](https://github.com/GangeWang/AI-Room-Native/commit/8e1bb7b655a367dd141716fc481e40499cc2099e) 從 [#303 合併點 e7c7ad2](https://github.com/GangeWang/AI-Room-Native/commit/e7c7ad2a69e89ddec0901c5781ce30408f38a747) 建立。環境為 macOS 27.3（26C60）、Xcode 27.0（27A266a）、Swift 6.4、OBS 33.0.3。

[DeskSession](../../macos/Sources/AIROOMCore/DeskSession.swift) 讓輸入協調器和還原前備份持有同一份待存草稿。每個呼叫端各有自己的工作階段。[Mac 端](../../macos/Sources/AIROOMNative/DeskStore.swift) 用同一組存檔與活動狀態建立介面和引擎。[無畫面重播端](../../macos/Tests/HeadlessReplayTests/CoreReplayHost.swift) 沿用合成資料及時鐘。啟動和還原仍有測試端專用的組裝，#281、#292 繼續追蹤。

## 在送測版本重跑

從專案根目錄執行。不設定 `AIROOM_LIVE_CLI`、`AIROOM_LIVE_VTS`。專項包含在全量中。

```bash
cd macos
swift build --build-tests -j 5
swift test --skip-build --filter 'DeskDraftCoordinatorTests|DeskEngineTests|DeskReplayTests|DeskStoreTests|ChatDraftBookTests|BackupCenterTests|RecoveryTests|ArchitectureBudgetTests|WorkbenchSharedStateTests|WorkbenchCLIInjectionTests|CodexPDFTests|StateObservationTests|SharedStateBridgeTests|LaunchSequenceTests'
swift test --skip-build
bash Scripts/test-headless.sh
```

| 本機檢查 | 預期與實際結果 |
| --- | --- |
| 工位、草稿、還原、訂閱與架構專項 | 107 項全過。檔案長度、WorkbenchModel 成員預算、Core UI 匯入和連結檢查通過，變更的檔案沒有編譯警告 |
| Mac 全量 | 1,000 項，983 通過、17 跳過、0 失敗。與 [#303](https://github.com/GangeWang/AI-Room-Native/pull/303) 逐名比對，原來 999 項結果相同，只增加下列 A 案 |
| [無畫面重播](DeskReplay.md) | 4 項通過。16 個固定檢查點未改，不建置 Mac App 或 Apple PDF 目標 |
| 跳過原因 | 16 項需 `AIROOM_LIVE_CLI=1`，含 Antigravity 4、指揮室和工作樹 5、CLI 模型清單 2、更新查詢 1、ZCode 4。另有 1 項雙 VTS 啟動需 `AIROOM_LIVE_VTS=1`。未啟用這兩個選項 |

## 還原、時鐘與工位狀態

**A**　[`testSessionRestoreKeepsPendingTextAndAttachmentInTheSafetyCopy`](../../macos/Tests/AIROOMCoreTests/DeskDraftCoordinatorTests.swift#L35) 先為兩位成員建立合成話題及備份。把兩份文字附件寫入存檔，在輸入端只保留第一份，再把 `original` 改成 `pending`。在 800 毫秒儲存計時器到期前還原。使用獨立目錄讀回安全副本，第一位成員的文字為 `pending`，附件 ID 只剩第一份，另一位仍是 `other`。原儲存位置可讀出第一份附件的位元組。還原後待存清單清空，觸發舊時鐘未覆寫 `original`。重新標記草稿並觸發時鐘，存檔才變成 `later edit`。

**B**　[`testDeskPersistsReplyAndClearsBusyState`](../../macos/Tests/AIROOMNativeTests/WorkbenchCLIInjectionTests.swift#L17) 延後模型替身交回答案。等待時工作台回報忙碌且禁止還原，完成後解除忙碌、允許還原，存檔包含文字、模型與續談 ID。

**C**　[`testPendingDraftDoesNotReplaceNewerSettingsInSafetyBackup`](../../macos/Tests/AIROOMNativeTests/RecoveryTests.swift#L1012) 先更新磁碟上的稱呼，再於工位輸入 `draft from the workbench` 並還原。安全副本同時保留最新稱呼和待存草稿。

## 實際反向驗證

從 Git 根目錄匯出一次性副本。先跑三案，再逐列只改一處，重跑對應案例，確認有預期的 XCTest 斷言失敗。每次還原該檔再開始下一列。因為改動來源，重跑必須重建。

```bash
scratch=$(mktemp -d)
git archive 8e1bb7b655a367dd141716fc481e40499cc2099e macos | tar -xf - -C "$scratch"
cd "$scratch/macos"
swift test -j 4 --filter 'testSessionRestoreKeepsPendingTextAndAttachmentInTheSafetyCopy|testDeskPersistsReplyAndClearsBusyState|testPendingDraftDoesNotReplaceNewerSettingsInSafetyBackup'
```

| 故障注入 | 預期失敗的測試 | 實際失敗的斷言 |
| --- | --- | --- |
| DeskSession 給 BackupCenter 一份全新的空 ChatDraftBook | A | 第 73、78、88、89 行。舊草稿未清，舊時鐘寫入了後續編輯，安全副本仍是 `original` 和兩份附件 |
| DeskSession 把協調器的 scheduler 改成 nil | A | 第 82 行。推進指定時鐘後讀回 `original`，缺少 `later edit` |
| LocalState 的 BackupDrafts 合併時略過 draftAttachments | A | 第 89 行。多出已取消選取的第二份附件 |
| DeskSession 給備份的 fileAccess 改成 nil | A | 第 72 行。指定存取服務只記錄兩個文字檔，漏了備份來源 |
| DeskStore.make 建立服務時另建 ActivityState | B | 第 30、31、43–46 行。工作中沒有忙碌標記、允許還原，讀取完成結果時仍是執行中，缺少模型和續談 |
| DeskStore.make 回傳另一個使用空草稿的 BackupCenter | C | 第 1032 行。副本草稿是空字串，應為 `draft from the workbench` |

三案在改動前及全部還原後都通過。每次修改前與還原後以 SHA-256 比對 310 個 Swift 原始檔及測試檔，與送測版本一致。

## 額外本機實測

以下在匯出的副本加入測試替身與觀測程式。隔離測試 100 項全過，91 項與全量重疊，另 9 項如下。這些臨時程式未列入專案 CI。可依輸入和操作重新建構情境。

| 情境 | 輸入、操作與實際結果 |
| --- | --- |
| 多個轉接器 | 同一活動狀態接兩個 Mac 轉接器，先各收到一次通知，取消第二個後第一個累計兩次。單一回呼被換掉後，前者 0 次、後者 2 次 |
| 排程生命週期 | 連續啟動兩次，第二個回呼沒有執行。釋放引擎並等 15.5 秒，原回呼已釋放 |
| 重複停止 | 合成請求送出後連按兩次停止，僅取消一次。遲到的長進度未覆蓋取消結果，封存或另開話題後仍無殘留 |
| 完成後的舊進度 | 回覆完成後再送短、長進度和換題後的進度。原答案未變，新話題沒有多出訊息 |
| 多成員、封存與上限 | 兩個成員各有草稿，先封存其中一題。在新題夾帶一份文字附件和 30,001 個「茶」，拒送、零請求。輸入保留全文，存檔 30,000 字，附件、他人及封存草稿保留 |
| PDF | 向 Codex 輸入準備流程交付兩頁、33 頁兩份合成 PDF。前者產生兩張頁圖及一次送出回呼，後者在送出前拒絕，兩次都清除頁圖。未連正式模型 |
| 視窗重建 | 同一 WorkbenchModel 保持一筆待處理請求，開關三次載入 ContentView 的 NSWindow。共一筆請求、原計時器兩次觸發、重複停止只取消一次 |
| 合成子程序正常完成 | CLIProcessRunner 執行本機合成命令，回報 `completed` 後放行回傳。保留成功答案及續談 |
| 合成子程序延遲回傳 | 同一位置暫停，停止兩次後放行。只報告一次停止，不寫入成功答案與續談 |

另以 AI Room 控制已安裝的 OBS，確認原有設定與測試場景後啟動本機錄影，接收字幕並觸發全部停止。工位確實取消，錄影只需一次停止確認，MKV 長 5.250 秒，ffmpeg 完整解碼通過，原設定檔和場景集合已還原，OBS 已關閉。未對外推流。

## 驗證界線

本機實測由 Codex 執行。GitHub Actions 及其他審查者的結果分列在 PR。靜態自審確認本輪未改存檔格式、公開 API、執行順序及 800 毫秒儲存規則。正式模型、雙 VTS、Windows 換核和 Linux 完整建置未列入本機通過項目。
