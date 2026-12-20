# 完整工作站重播與舊檔雙啟動（#405）

Codex 於 2026-12-20 以 [#404 合併點 7055e76](https://github.com/GangeWang/AI-Room-Native/commit/7055e7669e9fcd7889e7853d41493c4383b3b051) 為基準。原本須從 [#404 驗收文件](../Delivery286/Rerun.md) 臨時產生的六個案例，現在都在 [DeliveryReplayTests.swift](../../../macos/Tests/AIROOMCoreTests/DeliveryReplayTests.swift)。**Mac、Linux、Windows 的 Swift 套件均列出且通過這六項。** 不必再執行舊版的產生器。未修改產品程式、資料格式或五份固定測資。

從 `macos` 目錄直接執行以下指令。完整指令和未測範圍見[重跑步驟](Rerun.md)。

```bash
swift test --filter DeliveryReplayTests
cases="$(mktemp)"
swift test list --skip-build > "$cases"
bash Scripts/check-replay-cases.sh "$cases" AIROOMCoreTests
```

[逐案結果](cases.tsv) · [反向驗證](reverse.tsv) · [建置、錄影和 #395 重跑紀錄](checks.txt) · [候選輸入 SHA-256](inputs.sha256)

## 六個正式案例

| 測試方法 | 輸入與預期 | 反向驗證 |
|---|---|---|
| testLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive | 空存檔建立一間茶歇室。只有直播間或已有兩間時，啟動與還原都保留原來的 ID，不發 CLI 請求。 | R1 |
| testSettingsEditsReachTheArchiveWithoutStartingARequest | 39、40、41 個多碼位字元，名稱限 40 字。核對工作區、語言、更新及各執行器路徑已存，原草稿未改。 | R2 |
| testRecordedDeskAndRecovery | 和 [16 點基準](../../../macos/Tests/Fixtures/desk-replay.json) 比對 18 欄。含通知與解除、30,001 字拒絕、T-279、忙碌重送、answer-279、損毀、取消還原、記憶體編輯、重試、確認及停止。 | R3、R8、L1、W1 |
| testRestoreDoesNotReplaceARunningDeskOrCancelItsRequest | 在請求等待時還原，不得換檔或取消。收到回覆後才能還原，原稿恢復，只有一次請求。 | R4 |
| testDraftTimerReplacesAndCancelsPendingSaves | 799 毫秒尚未寫入，編輯後改計新的 800 毫秒。還原後舊計時器不得寫入未排程的值。 | R5 |
| testThreeLegacyFilesOnTwoColdStarts | 逐份載入 0.2.49、0.4.0、0.6.0。首次啟動將 state.json 轉成 state.aesgcm，第二次重新建立 store、runner 和 host，不再放入原檔。從記憶體和磁碟核對房間 ID、成員、話題、訊息、指揮室 ID 與無法辨識的原始內容。停止後無忙碌工作及 CLI 請求。 | R6、R7、R7b、R7c、L2、W2 |

舊檔用測試保護器。第二次啟動指同一個 XCTest 內重新建立全部工作站物件。沒有啟動兩個正式 App 程序，也沒有讀取正式鑰匙圈。

## 本機及跨機實測

下表依序為「通過／失敗／跳過」。基準和候選均由本輪重新建置及執行，批次之間有重疊，不相加。

| 環境 | 7055e76 | 候選 | 逐案差異 |
|---|---|---|---|
| macOS 27.3（26C62）arm64、Xcode 27.0、Swift 6.4 | 1,401 / 0 / 17 | 1,407 / 0 / 17 | 原有結果不變，新增六項通過 |
| Mac 獨立無畫面 | 332 / 0 / 0 | 353 / 0 / 0 | 新增六項，另納入既有 WorkstationHostTests 12 項、提供 CatalogRunner 的 ModelCatalogLoaderTests 3 項。與 #404 臨時擴充套件的 353 項逐名相同 |
| Linux x86_64、Swift 6.4.3、Git 2.56.1 | 976 / 0 / 9 | 982 / 0 / 9 | 原有結果不變，新增六項通過。Release Core、相依圖和測試清單檢查通過 |
| Windows NTFS x86_64、Swift 6.4.3、Git 2.55.0.windows.3 | 832 / 75 / 76 | 837 / 76 / 76 | 新增六項通過。原有案例中只有 #395 的結果不同 |

**Windows 全量仍有 76 項失敗**，對應 #386（66）、#387（1）、#388（6）、#389（2）、[#395](https://github.com/GangeWang/AI-Room-Native/issues/395)（1）。#395 在 [AntigravityTests.swift 第 81 行](../../../macos/Tests/AIROOMCoreTests/AntigravityTests.swift#L81) 比對兩份 44 位元組的 JSON。Windows 基準全量通過這一項，候選全量失敗。在兩份測試目錄分別重跑單項 30 次，基準 16 過、14 敗，候選還原後 18 過、12 敗。每組使用同一執行檔，所有失敗都在同一行。這證明未改版本也會出現，無法從兩組比例判定失敗機率改變。鍵順序是既有 issue 記載的原因，本輪沒有另行擷取失敗當下的兩份 JSON。保留全量第一次結果。

- 三平台原有案例均未消失或新增跳過。A 基線 1,508 筆結果與 5 份固定測資 SHA-256 不變。Mac Release 定向 208 過、4 個真實 ZCode 跳過。工作區 23、媒體 7、附件交易 15、執行 8、AIROOMFiles 36、AIROOMCrypto 3 項均過。SwiftPM 外部客戶端與兩支 companion 的 Debug、Release 和六次本機交握均過。
- OBS 33.0.3 由候選測試副本中的 WorkbenchModel 控制。以 Cold Start QA277 合成回覆更新背景與字幕，兩次全部中止只各取消直播和工位一次。錄影 5.250 秒，H.264、1920 × 1080、AAC，ffmpeg 全段解碼成功。設定檔和場景集合已還原，本次 OBS 已結束。原本開啟的正式 AI Room 保持執行，存檔雜湊未變。未推流，影片保留本機。
- 反向驗證 14/14 命中，含 Mac 10 次、Linux 和 Windows 各 2 次。復原後 Mac 定向 37/37，Linux、Windows 各 28/28。另用三台的實際測試清單逐項改錯六個名稱，18/18 都被擋下，還原清單後全部通過。這 18 次由 Mac 的 Bash 逐份核對，Linux 原機也有直接跑未改清單。遠端各 347 個檔案在還原後逐一讀回核對。
- 以上皆為 Codex 本輪實測。GitHub Actions 和其他人獨立審查另計。這批不代簽 #306–#308。

## 回歸與 SOLID 自查

- **S**　[共用情境](../../../macos/Tests/AIROOMCoreTests/DeskReplayTests.swift) 負責輸入與斷言，XCTest 類別各自宣告可被發現的方法並選擇宿主。轉存測試只放在完整工作站。兩個測試目標的情境檔持續由 ArchitectureBudgetTests 逐位元組比對。
- **O、L**　[Core 測試轉接](../../../macos/Tests/AIROOMCoreTests/CoreReplayHost.swift) 只適配兩個真實宿主的工位介面。三條路徑共用同一套斷言，取消、存檔、草稿和觀察者的差異有反向驗證。新增宿主時仍須明確列出要執行的測試名稱。
- **I、D**　ReplayDesk 僅在測試檔內可見。實作為 HeadlessDeskHost 和 WorkstationHost，沒有擴大產品公開 API。以注入的 runner、時鐘、舞台、廣播、額度讀取器與獨立家目錄隔離外部依賴。代價是測試轉接需跟隨兩個介面的簽名。
- **不變量**　相對 [#404 封存](../Delivery286/Review.md) 核對產品樹、既有測試和固定檔案。涉及啟動及還原的 I1–I9、I15、候選 I22，設定與通知 I10–I13，以及候選 I24 的取消行為，均有重播或既有定向覆蓋。I14 仍驗原有預算及 Core 無 UI 相依。I16–I21 與候選 I23 未改實作或守門條件，沿用全量比對。Windows 原有失敗和實機未驗範圍沒有被列為通過。
