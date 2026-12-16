# Mac 參考圖讀取與錯誤提示（#336）

Codex 於 2026-12-16 10:33 +08:00 核對 [55a4e0a](https://github.com/GangeWang/AI-Room-Native/commit/55a4e0ac0994ef08cc9d0f880f38b7536f5f7995) 到 [8caa58c](https://github.com/GangeWang/AI-Room-Native/commit/8caa58c2d993be6414eae78352f006a56611a1e4)。Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4。

## 結果

把讀取失敗和超過 5 MiB 分開。只在預檢已超限時略過開檔，讀取上限加一和寫入前長度守門都保留。糾正英中提示並區分空檔、非圖片。用同一 URL 替換檔案會讀到過期尺寸，改為在既有 ScopedFileAccess 範圍內刷新屬性，避免把替換後的小圖擋下。內部 enum 表達結果，無新公開介面或持久化欄位。

Mac 1,138 通過、17 跳過、0 失敗，無畫面 148/148，重點及 Release 各 23/23。[逐案結果](cases.tsv)依模組、類別和方法與[前版](../MacInput329/cases.tsv)比對。原 1,297 筆一致，重跑的同名案例不重複計數，短橫線表示該批未執行。

- 基底的參考圖、排程、圖片生成相關舊測試共 20/20。加強提示斷言後，舊版有三案失敗。檔案不存在、資料夾及沒有讀取權限的 PNG 誤報太大，英文介面仍顯示中文。以臨時檔案設權限 000 驗證，測試結束恢復權限。在一般 macOS 使用者帳號執行。
- 第一次反向驗證把預檢超限改成回報讀不到，測試意外通過。在同一 URL 連續寫入 0、13、5,242,880、5,242,881、10 bytes，查得舊值 0、0、13、5,242,880、5,242,881。重新取得 metadata 才依序讀到正確值。新增先讀過大檔尺寸再替換為 68 bytes PNG 的測試，修正前實際收到 nil 和錯誤提示。現在每次在授權範圍內重新取得屬性，此例與反向測試都符合預期。
- 第一次選取、直接存圖和可讀但無效的資料分別驗證。錯誤訊息依介面語言顯示。不存在、無權讀取及目錄回報無法讀取。空檔和非圖片回報格式不支援。PNG 恰好 5 MiB 可預覽，多 1 byte 會被兩個入口拒絕。以上選取或拒絕均未留下新附件。
- SOLID 與回歸複核。讀檔結果用私有型別表達，沿用 ScopedFileAccess、既有辨識及回報機制，不增加服務或公開介面。保留讀取上限加一、位元組長度複檢、存檔權限與既有附件交易。未更改存檔格式、模型啟動或 UI 框架相依。

## 重跑

```bash
cd macos
swift test -j 5 --filter 'ScheduleAndReferenceTests|SmallEngineTests|GeneratedImageTests'
swift test --skip-build
bash Scripts/test-headless.sh
swift test -j 5 -c release --filter 'ScheduleAndReferenceTests|SmallEngineTests|GeneratedImageTests'
```

[反向驗證逐案表](mutations.tsv)列出每次替換文字、失敗方法、錯誤原因與還原結果。於獨立副本逐一替換 ImageGenerationEngine.swift 對應字串，表中的反斜線 n 表示換行。每次只改一處，執行下列命令，確認指定測試失敗，還原原文後再跑相同命令。每次還原均與對照組逐名相同。

```bash
swift test -j 5 --filter 'ScheduleAndReferenceTests'
```

## 本機整合與限制

- 在隔離副本以既有 LiveOBSRecordingCheck 測試入口、合成對話及獨立 QA 設定實測 OBS 33.0.3。確認沒有既有錄影或推流，先選暫存場景，由 AI Room 控制切換、接收字幕及錄影，觸發兩次全部停止。直播與工位各取消一次，停止錄影後復原原設定與場景集合。H.264 1920×1080、AAC、5.317 秒。ffprobe 檢查兩個串流，ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null - 全片解碼成功。無公開推流。驗收入口及原始影片留本機。
- 17 項既有外部測試預設跳過，逐名見 cases.tsv。Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、VTS 1、版本查詢 1、ZCode 4。這一批未啟用外部模型、版本服務或 VTS，ZCode 只做離線測試。Windows 未動。
- 上述均為 Codex 本機結果。GitHub CI 與他人驗證另見 PR。正式安裝版的跨頁、鍵鼠與真實輸入法驗收由 #236、#279 另外記錄。
