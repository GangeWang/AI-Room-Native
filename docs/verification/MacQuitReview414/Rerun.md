# 退出提醒與焦點交接的重跑方式

目標是 [e7edcb5](https://github.com/GangeWang/AI-Room-Native/commit/e7edcb5a5e476365e7f24d51d45fd3d9432e335f) 的 0.6.0（1038）。在完整 Git 歷史的獨立工作樹重建候選版。實機範本和文件由包含本頁的 PR 提交取得。另備一份全新的副本跑反向驗證。不要在正式存檔上變更權限。

## 先驗本輪的六項

在 `macos` 執行下列命令。第一個篩選共 45 項。第二個只取本輪新增或加強的關鍵路徑。核對實際執行數和每個名稱，不能只看退出碼。

```bash
set -euo pipefail
swift test -j 5 --filter 'WorkbenchEnvironmentTests|WorkstationHostTests|ChatDraftBookTests|QuitConfirmationTests'
swift test --skip-build --filter 'testFailedSaveWarnsUntilARealRetrySucceeds|testHeadlessQuitSeesFailureDuringFlushAndCanRetry|testQuitRechecksTheSaveMadeDuringActivation|testClosingNoticeReturnsTheFieldEditorSelection|testRestoreReplacingNoticeDoesNotReturnFocusToTheEditor|testLaterNoticeDoesNotReuseAnEarlierCompositionTarget'
```

| 檢查 | 輸入與預期 |
| --- | --- |
| 草稿尚未到期 | 讓寫入失敗。上次存好的值是 `unsaved`，新草稿是 `pending`。在排程到期前呼叫退出，應只寫一次，退出原因為 `saveFailed`，一般錯誤回報數不增加。記憶體保留 `pending`，磁碟保留 `unsaved`。 |
| C3 重試與取消後再編輯 | 先用時鐘觸發一次失敗，應通知一次。維持失敗並退出，應重試一次、保留退出原因，不再通知。取消後改成 `after cancel` 讓計時器觸發，應再新增一次通知。對無畫面宿主也驗新草稿與不編輯直接重試。 |
| C5 啟用程式時存好 | 在新建的隔離目錄以目錄取代測試檔，迫使退出補存失敗。在啟用閉包內還原測試檔並寫回 `during activation`。確認閉包不應執行，程式應允許退出，重讀有新草稿。 |
| C6 單行欄位選取 | 在 SwiftUI 停用區外建立同層 AppKit `NSTextField`，這個對照不涵蓋工作台內的欄位。文字是「甲🍵乙」。選取中間的 🍵，顯示提醒再關閉。核對同一欄位的編輯器、完整字串及 UTF-16 選取範圍 `{1, 2}`。 |
| C7 還原問題取代提醒 | 先備份，再將測試主檔改成 `unreadable fixture`。顯示一般提醒，改由還原問題接管。另放一個仍可編輯的同層控制項，排除背景停用造成的假通過。它不能拿回焦點，安全副本仍是原測試資料。 |
| C9 舊組字欄位 | 保持原輸入框在視窗中，讓它經過組字、等待、提醒、關閉。確認暫存參考已清空。刻意移走焦點後再開關另一則提醒，原欄位不得因上次的記錄取回焦點。 |

## 全量及反向

沿用 [Mac、非 Apple 平台與獨立套件命令](../MacSave415/Rerun.md) 及 [Mac 與 Linux workflow 的補充步驟](../MacQuitRetry414/Rerun.md)。所有產品版本一律換成 e7edcb5，Linux 的精確工作站數量是 16。本輪將新斷言加入原有的工作站案例，不需要改變計數。

- Mac 全量 `swift test -j 5`，另跑 `bash Scripts/test-headless.sh`。其他篩選、SwiftPM Debug／Release 客戶端、兩個獨立伴隨程式、跨層相依和重播檢查按上述步驟。測試用的合成資料工具僅存在額外副本。
- 先核對遠端主機、工作目錄及工具鏈。SSH 傳送獨立的共用套件輸入，在 Linux 執行 [12 個 workflow 步驟](linux-workflow.tsv)，另以測前索引核對 Package.resolved。Windows 在 NTFS 運行，使用雙引號包住命令列篩選。比較逐案結果和舊版，[失敗或跳過清單](exceptions.tsv) 中 Windows 的四個已知 issue 保留。
- [反向表](reverse.tsv) 給出每一次替換、預期失敗的測試、命中原因和還原數。`Core/` 及 `Native/` 分別對應 `macos/Sources/AIROOMCore/` 和 `macos/Sources/AIROOMNative/`。換行以空格呈現，`(remove)` 表示移除。Mac 只改一處後執行 `swift test -j 4 --filter '類別/方法'`，確認只有指定案例失敗，還原同一份原始檔再跑上方第一組篩選。最後比對 Sources 和 Tests。
- Linux、Windows 每次傳送都先比對包和四個目標來源的 SHA-256，依序在隔離副本跑 `swift package clean`、`swift test -j 5 --filter "WorkstationHostTests.方法"`。Windows 平行度為 8。每次還原重新核對來源、清除快取，執行 `swift test -j 5 --filter "WorkstationHostTests|ChatDraftBookTests"`，應通過 20 項。編譯錯誤或命中 0 項均不計入。

## 安裝版與實際按鍵

在 macOS 27.3、Xcode 27.0、Swift 6.4、Apple Silicon 上，以 [#307 驗收範本](../MacAcceptance307/Rerun.md) 和 [1036 完整步驟](../MacQuitRetry414/Rerun.md) 重跑。使用簽章及三個 arm64 執行檔均通過核對的封裝。核對原安裝版 1024 與正式主檔摘要後才暫換候選版。每次只對一個已核對的測試 PID、正確視窗以及剛建立的隔離家目錄操作。不要以正式資料測試不可寫。

### 在 800 毫秒前退出

1. 使用 ABC。合成工位先保存 `seed30`，完全退出，重開驗證。只在新建的隔離家目錄下核對 `Library/Application Support/AIROOMNative` 路徑、擁有者及 inode，排除連結，記下主檔及替身事件檔摘要。用 `O_NOFOLLOW | O_DIRECTORY` 開目錄，權限由 0700 暫改 0500。在 finally 還原。
2. 游標到草稿末尾。XCUITest 在同一個前景 App 依序執行 `app.typeKey(.delete, modifierFlags: [])` 及 `app.typeKey("q", modifierFlags: .command)`。只檢查前景 PID，不先等自動存檔。以單調時鐘記錄兩次呼叫開始時間相差多久，以及第二次呼叫返回的時間。若超過 800 毫秒，此輪不算提前退出。
3. 要看到「上次儲存失敗」。按 Esc 取消退出，等一秒。核對 `seed3`、未存三角形和沒有 `workbench.notice.dismiss`。接著從選單結束，不觸碰草稿，取消後再做同樣的檢查。
4. 再按 Delete 得到 `seed`，這回讓正常計時器送出。應看到「無法儲存本機對話紀錄」。按一次 Return，核對沒有額外換行或內容遺失。此時磁碟仍是原來內容，替身沒有收到訊息。
5. 還原 0700，無新編輯直接 ⌘Q。核對主檔已改變，退出重開讀到 `seed`。另以 1036 的步驟核對提醒仍開著和關掉後的退出、持續不可寫而明確放棄、恢復後不編輯直接退出，以及還原確認與兩次取消。
6. 系統注音的可寫對照和七次失敗情境依 [ime.tsv](ime.tsv) 重跑。輸入 `draft414`，先確認正處於選字，留意數字鍵盤事件可能多一個 LF。分別記錄結束組字時的換行與關閉提醒的結果。關閉後不先點滑鼠，直接按 Delete，應只少最後一個字元。若受系統認證影響，先核對輸入來源再送鍵。

### OBS 和外部執行器

使用 [#307 的合成設定](../MacAcceptance307/fixtures) 和獨立的 CLI 測試。四個帳號僅送指定代碼，重開各看一筆回覆及空草稿。OBS 使用既有 QA 設定、獨立資料、每輪新密碼及本機錄影，不公開推流。

按 [#416 的對照結論](https://github.com/GangeWang/AI-Room-Native/issues/416#issuecomment-7905073195)，每輪先保存 12 份原始設定私有副本及 SHA-256，核對字幕、啟停次數、原選用項目、ffprobe 媒體規格與 ffmpeg 整片解碼。逐檔計算原始差異和排序後 JSON 差異。只對兩個已知場景的根節點 `scaling_level` 做單欄位反推，換回測前值後必須逐位元相同。INI 解析後只接受已知的 BasicWindow 視窗位置及停駐面板鍵。若有其他差異就停下檢查，不自動覆蓋。測後等程序完全退出，確認檔案未遭其他程序更動，保留測後副本再還原這次的測前狀態。私有設定及日誌不放進倉庫。
