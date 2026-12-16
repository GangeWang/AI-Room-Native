# Mac A 段｜茶歇室、參考圖、排程與圓桌的顯示回呼

Codex 於 2026-12-16 12:22 +08:00 記錄。基底為 [#339](https://github.com/GangeWang/AI-Room-Native/pull/339) 的 [3e741db](https://github.com/GangeWang/AI-Room-Native/commit/3e741db9a49d3eec1f937d9ba15ac8e579c20e9f)，程式與 [9661fb7](../MacState279/README.md) 相同。本批程式 [e0edac3](https://github.com/GangeWang/AI-Room-Native/commit/e0edac3ce27ae82fec16583308f482b1c369d498)，macos 目錄樹 `070f2191d8128d1981474a8e157382c19d7051da`。

## 範圍和相容性

[#279](https://github.com/GangeWang/AI-Room-Native/issues/279) 規劃 12 的第二批。原先四個引擎有 41 處 report 或 notify，另有開始和清除摘要進度。引擎現在只描述事件和參數，Mac 在事件發生時讀目前存檔的語言。通知正文沿用原文。程式仍依原先的回傳值和狀態判斷是否受理。

| 路徑 | Core 回傳 | Mac 核對 |
|---|---|---|
| 茶歇室 | 訊息過長或空白、沒有人可以回覆、會議中、摘要進度、失敗及通知種類 | 通知標題和原文各自傳遞，進度在完成或錯誤時清除 |
| 參考圖 | 讀取失敗、大小上限、格式不支援、儲存或清理失敗 | 同一個 Store 還原語言後依新設定顯示，失敗不新增檔案 |
| 排程 | 兩種停寫狀態、表單錯誤、時間、原排程遺失、拒收及提醒 | 正文保留換行，狀態列、通知和磁碟各用原本的文字 |
| 圓桌 | 材料和人數、材料上限、輸入路徑、清理清單及會議事件 | 顯示上限和附件名單，保留原標點和換行 |

**SOLID 與回歸檢查**　逐段比對 3e741db，確認引擎原有的判斷式、寫入順序、模型提示、重試和取消流程保留。引擎只回報原因，RoomPresentation 負責畫面文案。沿用原有服務注入和 LoungeSession。沒有擴充 WorkbenchModel、增加 UI 框架相依或更動存檔格式。取捨是四個公用 Swift 服務中，提供 report、notify 或 progress 的呼叫端需改接 RoomReport、RoomNotice 或 RoomProgress。原本沒有英文譯文的訊息仍照舊顯示。共用字典和其他領域留在後續批次。

## Codex 本機實測

Apple Silicon、macOS 27.3（26C60）、Xcode 27.0（27A266a）、Swift 6.4。

| 驗證 | 結果 |
|---|---|
| Mac 全量 | 1,152 通過，17 個預設跳過，0 失敗 |
| 獨立無畫面 | 153/153，含新加的摘要、拒收、圓桌三案 |
| 逐名比對 | [1,322 筆清單](cases.tsv)含[前一批](../MacState279/cases.tsv)的全部 1,310 筆，狀態逐名一致。新增 9 個測試方法，其中 3 個也在無畫面套件執行。 |
| Debug 和 Release 重點 | 各 176/176，名稱和結果逐筆相同。這些與全量重疊，未重複加總。 |
| 固定重播 | Mac、無畫面各自執行 testRecordedDeskAndRecovery，通過原先 16 點。desk-replay.json 的 SHA-256 仍為 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。 |
| 靜態核對 | 架構 6 項全過。檔案行數、Core 禁止框架和 git diff --check 通過。Release、無畫面相較前批分別仍有 11 和 6 種既有警告位置及內容，無新增。 |

### 測資與觀察

1. 將缺檔、無效圖片、5 MB 加 1 byte 及空的讀取結果送進同一個 Store。先用繁中，再經過還原換英文，逐筆比對文案，確認未改磁碟。另以 7 MB 驗證顯示來自事件參數。Core 保留原本對大小剛好、讀取權限和選檔後遭替換的測試。
2. 排程在等待還原和僅記憶體模式都拒絕，兩者原因不同。過去時間、原項目遺失和房間拒收分開回報。重試不再報第二次。用 Tea 🍵 和有換行的兩行輸入觸發兩次 tick，只收到一次提醒。磁碟保留完整內容及「已提醒。」。
3. 讓摘要執行器傳回合成錯誤，確認原始錯誤型別、開始和清除事件、畫面狀態與原訊息。改為成功後延續到新話題，核對摘要和系統紀錄。會議紀要另驗通知種類及正文。
4. 切換語言後分別送空材料、20,001 個「茶」和帶首尾空白的不存在路徑。核對拒絕原因、修剪後路徑、零呼叫與零新增議題。另檢查只有一位成員和獨立的 12,345 字上限。
5. 直接交給 Mac 格式化器合成錯誤和順序為 B、A 的未清理附件。逐字核對換行和清單。這一案測呈現，沒有使真實磁碟故障。另在暫存目錄用不可取代的目錄阻擋圖片發佈，確認新檔回復、舊檔仍能讀取、可以重試。

```bash
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='ScheduleAndReferenceTests|SmallEngineTests|LoungeRoomEngineTests|RoundtableEngineTests|RoomHandoffTests|LoungeAutomationStoreTests|RoundtableStoreTests|RoomPresentationTests|DeskReplayTests|ArchitectureBudgetTests|SuspendedWorkflowTests|WorkbenchStopAllTests|EditorInteractionTests|LiveSessionTests|RoundtableTests|ZCodeAttachmentTests|CodexPDFTests'
swift test -j 5 --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 5 --filter "$focus"
```

### 反向驗證

[11 組逐案清單](mutations.tsv)列出原文、刻意替換的程式、實際失敗測試、原因與還原結果。在隔離副本每次只改一處。原始對照 11/11，每一組改壞後均執行了 11 項並命中指定斷言，還原後逐組 11/11。最初試清空通知正文時只引用了回呼的一個參數，Swift 因參數個數而拒絕編譯。那次不計入結果。改成保留兩個參數但取空前綴後，從原始對照起重跑整組。

在 macos 目錄逐案套用清單所列單一替換，檔案相對於 Sources。執行下列命令，記下失敗測試。還原該處後再跑同一命令。

```bash
swift test -j 5 --filter 'testReferenceErrorsUseCurrentLanguageAfterRestoreWithoutWriting|testReferenceReadFailureAndSizeLimitInEnglish|testValidScheduleWithSuspendedStorageReportsTheActualReason|testScheduleRefusalsPreserveNamesAndDoNotReportEveryTick|testScheduleStatusNotificationAndSavedRunUseSeparatePayloads|testFailureDetailsAndCleanupListsRemainDistinct|testSummaryProgressAndFailureStayOutOfRoomHistory|testSummaryProgressIsClearedAfterTheRunnerFails|testRoundtableRefusalsPreserveLimitAndTypedPathInBothLanguages|testRoundtableUsesLimitAndMemberCountFromTheEngine|testMinutesOfARoundtableRoomBecomeItsConclusion'
```

### OBS 和其餘範圍

核對隔離副本 368 份檔案的 SHA-256。在該副本加上本機驗收入口。確認沒有既有實例和錄影，使用 OBS 33.0.3 的獨立 QA 設定。由 AI Room 切換場景、發送合成字幕、開始本機錄影，再按兩次全部中止。實際收到字幕、開始及停止錄影，工位和直播各取消一次。場景集合與設定恢復，測試實例退出。ffprobe 顯示 5.184 秒、H.264 1920×1080、AAC，執行 `ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null -` 完整解碼成功。沒有推流。原始日誌和影片保留本機。

17 個預設跳過為 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、版本查詢 1、VTS 1、ZCode 4。此次使用合成替身，沒有啟動付費帳號、版本服務、VTS 或 Windows。ZCode 僅做離線驗證。上述皆為 Codex 本機結果，其他人審查與 GitHub CI 另列。

其餘顯示分離尚未完成。等程式完成後，以同一個候選版重跑 [#236](https://github.com/GangeWang/AI-Room-Native/issues/236) 和 #279，覆核累積差異、SOLID 和不變量，再建立 A 段基線。保留原 03 測資及前次 860 版的實測紀錄。
