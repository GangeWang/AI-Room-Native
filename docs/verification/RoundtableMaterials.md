# 圓桌附件、排程與 macOS 安裝映像驗證

基準為 #242 合併點 `4bb25df`。以下以合成材料驗證，沒有使用真實成員帳號送出議題。各項 Issue 在 GitHub 的認領留言保留原時間。#243 另列最終提示的長度，與 #218 的文字附件上限分開處理。

## 可重跑的測試

在儲存庫根目錄執行。第一組涵蓋本次更新的九個案例，其中八個是新增測試，一個加強既有斷言。

```sh
cases='testMissingTextBlocks|testTextRemainderRejects|testCombinedMaterialCannot|testFailureOnSecondBinary|testRejectedScheduleWaits|testDailyRejectionIsReported|testOneLongPersona|testFolderNoticeIsCounted|testBusyRoomLeavesSchedule'
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter "$cases")
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

[反向補丁](RoundtableMaterials_revert.patch) 只撤回產品程式與 DMG 腳本。使用完整 Git 歷史，將本文件新增時的原始碼匯出至獨立位置。請沿用上方的 `cases`。第一輪預期失敗，第二輪預期通過。

```sh
patch=docs/verification/RoundtableMaterials_revert.patch
snapshot=$(git log -1 --diff-filter=A --format=%H -- "$patch")
check=$(mktemp -d)
git archive "$snapshot" -- macos "$patch" | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  git apply --check "$patch" && git apply "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter "$cases")
  git apply -R "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter "$cases")
)
```

## 驗證內容

- **#218**　第一份檔案佔用 19,800 字後，第二份 200 字可完整送出，201 字時點出檔名、保留編輯中內容、不建議題也不呼叫成員。剩 150 字可以附 50 字，剩 0 字不能附 4 字。圓桌文字檔採整份納入，工位維持既有節錄規則。原始材料上限 20,000 字，文字附件合計另有 20,000 字上限。
- **#219**　既有文字檔無法讀取時，新議題和重試均停止並提示檔名。修復原檔後再試，兩位成員都拿到修復後的內容。新選的文字檔直接使用選檔時的資料，通過檢查才存檔。
- **#243**　原版以 20,000 字材料加 16,004 字附件，兩位模擬成員各收到 30,000 字，兩份都缺少結尾記號。修正後整組停止，縮短材料重送時都收到完整結尾。用長短不同的人設測出最長提示剛好 30,000 字時可送，只要一位多 1 字就整組不送。資料夾排除清單要等背景掃描完成才知道，這時議題已保存。若加上清單超限，所有成員呼叫次數維持零，縮短清單再準備會重新計算。互評與匯總維持原有行為，#232 另案處理。
- **#220**　模擬第一份圖片解密成功、第二份 PDF 缺失。舊版會留下本次解密的圖片，新版清理本次建立的暫存目錄，原加密檔仍可讀取。成功後清理由呼叫方負責。沒有模擬斷電或作業系統拒絕刪除，#221 另案追蹤。
- **#228**　房間未接收排程時首次提醒，同次重試不覆蓋後來的狀態。隔日重新提醒。房間忙碌、拒收和未觀察到原因的逾時分開記錄，寬限內恢復只送一次。暫時的原因只保留於本次執行，重開後無法確定時只說已逾時。手動傳送無人接收仍會提示。

## Mac 實機驗收

**#204** 使用此分支的原生 `RoundtableView`、`NewRoundtableSheet`、`RoundtableStore` 和 macOS 系統選檔器。獨立驗收入口依正式 App 提供 `WorkbenchModel`，注入隔離目錄、測試用 AES 金鑰並停用背景工作。未替換 /Applications 安裝版，也未真的啟動模型。

1. 開新議題，依序兩次附加 `one.txt`、`two.txt`，看見兩個名字。清除後檔名消失，未填材料時「開始準備」停用。
2. 附回第一份，再開選檔器按取消。確認第一份保留。取消整個議題再重開，舊檔名和清除按鈕都消失，開始按鈕仍停用。
3. 操作前及退出後比對測試根目錄檔案清單及 `state.aesgcm` 的 SHA-256，全部相同。沒有新增附件或議題。

**#206** 由 `macos/Scripts/package-app.sh` 建立 Release App，執行 `macos/Scripts/make-dmg.sh`。唯讀掛載後以 `cmp` 核對映像根目錄 `LICENSE.md` 與儲存庫原檔、驗證內部 App 的深層簽章及 Applications 連結，隨後卸載。未發布或公證。

## 自審

圓桌準備由 `RoundtablePreparation` 組裝整組成員輸入，檔案與字數規則分別由附件層和共用 CLI 上限處理。排程等待原因由 `AutomationEngine` 管理，房間派送新增預設為開啟的拒收提示參數，排程自行負責提示。沒有增加 WorkbenchModel 成員、修改存檔格式、把 UI 引入 Core 或變動 Windows。

## 本機結果

在 macOS 以 `6940aaf` 的相同來源執行。九個案例在原始程式上都失敗，恢復修正後全部通過。相關 131 項全過，全套 891 項含 874 通過、17 跳過、0 失敗。原有 883 項逐項與 #242 比對相同。跳過的是 15 項模型或 CLI、1 項線上版本檢查、1 項 VTube Studio。本次沒有用真實模型驗證附件內容。

另以 AI Room 控制 OBS 33.0.3 進行兩輪本機錄影，分別為 5.184 秒和 5.250 秒。最終檔含 1920 × 1080 H.264 影片 312 幀和 AAC 音訊。兩輪均驗證收到字幕、開始及停止錄影、停止工作及還原原設定與場景。結束 OBS 時兩輪都回報 `-128`，另查 OBS 程序已退出，測試連接埠沒有監聽。
