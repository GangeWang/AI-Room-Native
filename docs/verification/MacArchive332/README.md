# Mac 儲存權限的唯讀介面（#332）

Codex 於 2026-12-16 10:33 +08:00 核對 [55a4e0a](https://github.com/GangeWang/AI-Room-Native/commit/55a4e0ac0994ef08cc9d0f880f38b7536f5f7995) 到 [fb23c5e](https://github.com/GangeWang/AI-Room-Native/commit/fb23c5e645e6fe17e131a277dcd8694fdbf78214)。Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4。

## 結果

I2 與單一職責。App 端的 ArchiveStore 只讀取 ArchiveState.storageAvailable，刪除正式程式不再使用的 setter。既有 SavedStateHolding 只要求 get，介面、Core 行為、存檔格式及觀察通知不變。測試仍可在 Core fixture 製造停寫，沒有額外引入僅一個實作的協議。

Mac 1,136 通過、17 跳過、0 失敗，無畫面 145/145，重點及 Release 各 73/73。[逐案結果](cases.tsv)依模組、類別和方法與[前版](../MacInput329/cases.tsv)比對。原 1,297 筆一致，重跑的同名案例不重複計數，短橫線表示該批未執行。

- 基底舊 setter 使新增的 SharedStateBridgeTests.testStorageAvailabilityIsAReadOnlyViewOfTheCoreState 失敗。改成唯讀後，未載入和只在記憶體時不可儲存，已載入時為真。保留可否編輯、是否有 persistence 的獨立判定。
- 圓桌用 acceptLoadedState 建立可儲存但沒有持久化服務的狀態，文字案件也被拒絕，未發起工作。指揮室在 Core 測試物件模擬停寫，另用保護器拒寫。啟動與預算核准必須一起拒絕。回復時接受當下記憶體內容，再持久化並確認原預算不變。
- SOLID 與回歸複核。刪除 App 對 Core 權限的第二個寫入口。既有協議只要求 get，轉發、變更通知與檔案格式不變。測試刻意能改 Core fixture，但正式 UI 無需也未增加寫入權限。

## 重跑

```bash
cd macos
swift test -j 5 --filter 'SharedStateBridgeTests|CommandRoomStoreTests|RoundtableStoreTests|BackupCenterTests|SuspendedWorkflowTests|LaunchSequenceTests|DeskReplayTests'
swift test --skip-build
bash Scripts/test-headless.sh
swift test -j 5 -c release --filter 'SharedStateBridgeTests|CommandRoomStoreTests|RoundtableStoreTests|BackupCenterTests|SuspendedWorkflowTests|LaunchSequenceTests|DeskReplayTests'
```

[反向驗證逐案表](mutations.tsv)列出每次替換文字、失敗方法、錯誤原因與還原結果。於獨立副本逐一替換 ArchiveStore.swift 對應字串，表中的反斜線 n 表示換行。每次只改一處，執行下列命令，確認指定測試失敗，還原原文後再跑相同命令。每次還原均與對照組逐名相同。

```bash
swift test -j 5 --filter 'SharedStateBridgeTests|testStoredTopicRequiresPersistenceEvenWhenStorageIsAvailable|testUnavailableStorageRefusesACommandRoomBeforeGitOrCLI|testBudgetApprovalUsesTheSameStorageCheckpointAsStart'
```

## 本機整合與限制

- 在隔離副本以既有 LiveOBSRecordingCheck 測試入口、合成對話及獨立 QA 設定實測 OBS 33.0.3。確認沒有既有錄影或推流，先選暫存場景，由 AI Room 控制切換、接收字幕及錄影，觸發兩次全部停止。直播與工位各取消一次，停止錄影後復原原設定與場景集合。H.264 1920×1080、AAC、5.250 秒。ffprobe 檢查兩個串流，ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null - 全片解碼成功。無公開推流。驗收入口及原始影片留本機。
- 17 項既有外部測試預設跳過，逐名見 cases.tsv。Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、VTS 1、版本查詢 1、ZCode 4。這一批未啟用外部模型、版本服務或 VTS，ZCode 只做離線測試。Windows 未動。
- 上述均為 Codex 本機結果。GitHub CI 與他人驗證另見 PR。正式安裝版的跨頁、鍵鼠與真實輸入法驗收由 #236、#279 另外記錄。
