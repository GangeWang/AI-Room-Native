# 重跑 PR #414 二審後的修正

實測程式為 [cc61ca8](https://github.com/GangeWang/AI-Room-Native/commit/cc61ca85f77437332694396ad06a78f79b660aa7)（0.6.0，1036）。一般建置和額外範本用不同工作目錄。正式來源取自該提交，測試報告與重跑文件取自包含本文的提交。

## 建置和測試

1. 依 [1032 的重建步驟](../MacSave415/Rerun.md) 在 macos 跑全量、無畫面、重播、相依圖、六組獨立套件、伴隨程式、Release 定向和外部客戶端。版本改用上述提交。保留 SwiftPM 的模組名前綴，兩套 DeskReplayTests 有同名方法。
2. Mac 使用 macOS 27.3 arm64、Xcode 27.0 和 Swift 6.4。正式安裝路徑只啟動一份。先核對原 App 的版本、簽章、執行檔架構及所有 41 個檔案摘要。只有開發者簽章團隊相同、正式主檔摘要與測前一致且原程式已關閉，才用本輪的封裝副本換版。
3. Linux x86_64 與 Windows NTFS x86_64 均為 Swift 6.4.3。先核對主機及路徑，再透過 SSH 在各自的暫存目錄跑 [跨機重跑指令](../MacSave415/Rerun.md#非-apple-主機)。只傳入共用來源和測試、套件、鎖檔、腳本與四份獨立測試套件。比對傳輸包和四個修改過的 Core 檔案 SHA-256。將 Mac 專屬修正與共用輸入分開核對。
4. 工作站測試仍為 16 項，新的斷言加在既有四案內。使用 Linux 的 `swift test list --skip-build` 輸出重做計數，原本的 `-eq 12` 應以狀態 1 結束，`-eq 16` 應為 0。再照 [Linux workflow](../../../.github/workflows/core-linux.yml) 跑完整工作站篩選，不能只驗數量。實測在 Nyarch 的獨立目錄依原順序執行 12 個 run 步驟，自設 RUNNER_TEMP，將測前 Package.resolved 加入當地暫存 Git 索引供最後比較。無 GitHub Checkout action。這與 GitHub 的 Ubuntu 執行結果分列。

```bash
set -euo pipefail
cd macos
RUNNER_TEMP="$(mktemp -d)"
swift test -j 5
swift test list --skip-build > "$RUNNER_TEMP/cases.txt"
bash Scripts/check-replay-cases.sh "$RUNNER_TEMP/cases.txt" AIROOMCoreTests
test "$(grep -c 'AIROOMCoreTests\.WorkstationHostTests/' "$RUNNER_TEMP/cases.txt")" -eq 16
swift test --skip-build --filter 'AIROOMCoreTests\.WorkstationHostTests/'
git diff --exit-code -- Package.resolved
```

## 反向驗證

使用 [逐案表](reverse.tsv) 上的原文、改動和測試名稱。每次只改一案，換行以空格呈現，`(remove)` 表示移除該片段。`Native/` 對應 `macos/Sources/AIROOMNative/`，`Core/` 對應 `macos/Sources/AIROOMCore/`。僅在獨立副本動手。若編譯錯誤、沒有執行目標、其他測試失敗、還原後未全部通過，該次不得列為命中。

- Mac 將 `類別.方法` 換成 `類別/方法`，`swift test -j 4 --filter '類別/方法'` 應只執行一項，且由預期斷言失敗。還原原檔後跑 `swift test -j 4 --filter 'WorkbenchEnvironmentTests|WorkstationHostTests|ChatDraftBookTests|QuitConfirmationTests'`，應有 41 筆通過。最後比對整個 Sources 與 Tests。
- 兩台遠端每次傳輸原始或修改後的副本均再次核對 SHA-256。每輪先 `swift package clean`，再用 `swift test -j 5 --filter "WorkstationHostTests.方法"`，Windows 平行度改 8。還原後清除建置快取，跑 `swift test -j 5 --filter "WorkstationHostTests|ChatDraftBookTests"`，應有 20 筆通過。
- 靜態核對 `ready` 未通過時不執行退出寫回，另以測試核對暫停草稿時不落盤。既有的第二道保護會擋住部分單點改動，不能把「少一道 guard 仍綠」列為命中。

## 實機操作

沿用 [#307 合成輸入與執行器](../MacAcceptance307/Rerun.md)、[#413 退出矩陣](../MacQuit413/Rerun.md)及 [#415 不可寫目錄與還原](../MacSave415/Rerun.md)。測試來源只加在額外的驗收副本。用 `CFFIXED_USER_HOME`，核對預期 PID 和單一前景視窗。只對新建的隔離目錄注入寫入失敗，拒絕符號連結，核對 inode、owner、舊檔摘要及原權限，用 finally 還原。不可更動實際使用者存檔權限。

1. 在 ABC 輸入來源下，先存 `seed30`，重開後核對。測試目錄由 `0700` 改為 `0500`，按 Delete 變成 `seed3`，存檔失敗後按一次 Return，確認文字、焦點和工具列。提醒開著與關掉後分別用 ⌘Q、選單退出並取消。再次刪字為 `seed` 後用 Esc。恢復權限再刪成 `see`，等候正常寫回，重開讀取。另一個獨立目錄保持不可寫，選「結束」後回復權限，應讀到 `seed30`。
2. **權限恢復後不編輯**。第三份目錄先做 `seed30` 到 `seed3`。維持 App 在前景，關閉失敗提醒。讓測試控制程序在同一場 XCUITest 仍執行時還原目錄權限。核對主檔仍舊、畫面仍顯示未存修改，沒有新編輯或視窗切換，直接 ⌘Q。應不再警告，重開應讀到 `seed3`。若只是把 App 切回前景，也可能促成一次寫入，不能用來證明退出重試。
3. **組字及焦點**。暫時選用系統注音。用 `app.typeText("draft414")` 觸發選字。等候 1.6 秒，必須先看到「先完成選字」。失敗組同時要有未存警示，還不能顯示一般提醒。分別用數字鍵盤 Enter、Return、⌘Return 或 Esc 結束選字。兩秒後核對提醒。按一次指定按鍵關閉，記錄字數與換行，**不再點輸入框**，直接用 `app.typeKey(.delete, modifierFlags: [])`，核對草稿恰為原文去掉最後一個字。再次出現寫入失敗就按一次 Return。每次核對未誤送、原檔未被覆蓋、權限與輸入法已復原。以另一份全新草稿連做兩次數字鍵盤 Enter，不把欄位摘要的焦點字樣當成能繼續打字的證明。
4. **還原及取消**。備份完成與停止寫入兩種提醒各測 ⌘Q 和選單退出。另兩份獨立資料測還原確認與連續取消，主檔為合成的 24 bytes，不用正式主檔。按 Return 不得在沒有確認下覆蓋。每輪核對手動備份摘要及兩份未驗證安全副本。
5. **四工位與錄影**。核對 [合成輸入表](executors.tsv)、各有一則回覆及重開後的草稿。OBS 由 AI Room 控制本機錄影。每次開始前保存完整 12 份原檔到權限受限的本機位置。錄影後核對選用項目、字幕、開始和停止各一次、沒有推流、逐檔摘要及排序後 JSON。用 ffprobe 查軌道、ffmpeg 全片解碼。勿提交原始錄影、OBS 啟動日誌或登入資料。
