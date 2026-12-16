# 修正工位、房間與舊專案用提示文字判斷進度造成的漏字和覆寫

基底 [9f78f9c](https://github.com/GangeWang/AI-Room-Native/commit/9f78f9c6bcca293cdedf2ece10f4764f58692ba3)，程式 [565e76e](https://github.com/GangeWang/AI-Room-Native/commit/565e76e08bde785d192fb7edeb6dbb47af6a2c1d)，macos 樹為 `f4a8615aab3c4aced49e2edf2e089e672120f96a`。本階段在本機完成 #279 部分工作，#236 與 #279 尚未簽核。

## 改動與 SOLID

工位、會議紀要、直播和舊專案各自為每次請求建立 ReplyProgress，按模型真正送來的字元數判斷是否接受片段。空片段保留原狀，第一個非空片段可短於提示，之後允許同長度修訂及更長片段。完成或失敗由最終結果決定。工位沿用原有的工作、話題和訊息檢查，房間核對回覆身分與進行中狀態，舊專案執行及審查另核對工作 ID，避免上一次工作遲到的回呼蓋掉結果。

SOLID 的單一職責。進度只追蹤字元數，宿主語言和任務生命週期各自管理。既有執行器依賴注入、存檔欄位和提示詞不變。外部 Swift 呼叫端使用 SavedState.updateRoomReply 時需在 MainActor 傳入該回覆專用的 ReplyProgress。未增加 WorkbenchModel 成員，也沒有引入畫面框架。

## 實測

Codex 於 2026-12-16 15:51 +08:00 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0（27A266a）、Apple Swift 6.4 實測。

Mac 全量 1,209 通過、17 既有跳過、0 失敗。獨立無畫面套件 192/192。Debug、Release 重點各 135/135。相對 #348 的 1,398 筆結果逐名一致，新增 20 筆全過。兩版同樣 10 項測試，原版 4 項通過、6 項失敗，計 16 處斷言失敗，修復後 10/10。12 組反向逐次還原各 10/10。六項架構檢查與行數限制通過。Release 和無畫面套件的警告按檔名與內容去重，由 11 和 6 組降至 9 和 4 組。

1. 合成工位請求 Tea，先送空片段，切換語言後送 A，再送與原提示相同的模型內容和較短的 B。原版漏掉 A 並把提示同文誤當初始值，修後保留有效輸出。另測較短最終結果和晚到的進度。
2. 會議紀要送 A、「執行中……」、B 再送最終 OK。直播替身依次送第一人的長片段及 One，第二人只送「茶」，第一人另送遲到的資料。原版短片段未顯示，修後第一個字即可顯示，完成後忽略進度。
3. 舊專案在隔離副本把 notes.txt 從 Before 改為 After，先送長進度再結束為 OK。原版留下進度，另一次只回 OK 時保留執行提示，舊任務也可在審查中改寫報告。修後以 OK 和審查結果「好」結案，JSON 往返仍相同。
4. 模型片段故意以「任務中斷／失敗，結果未確認」起頭，或完全等於審查中提示。真實錯誤由替身拋出 offline。確認字面相同的片段不能越過進度順序，真正的錯誤能取代長進度，較晚的片段也不能覆寫失敗結果。

396 份輸入檔逐一核對 SHA-256，在隔離副本加入驗收入口。OBS 33.0.3 專用 QA 場景配合合成來賓，由 AI Room 切換場景、送字幕、開始本機錄影及連按兩次全部中止。確認背景、字幕和錄影起停，工位及直播各取消一次。H.264 1920×1080 及 AAC 長 5.317 秒，使用 `ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null -` 完整解碼。原設定與場景已復原，本輪實例已退出。

[全量與重點逐名結果](cases.tsv)按宿主分列，短線代表未執行。[兩版對照](comparison.tsv)使用同一份新測試。既有固定重播的 SHA-256 維持 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。兩個宿主各自核對 03 的 16 個檢查點。

對 860 版的 1,304 筆結果做中間版預檢，全數相符。10 種驗收資料異常均被拒收，完整還原後結果相同。

## 重跑

從倉庫根目錄開始。

```bash
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'StreamOutputCompatibilityTests|DeskEngineTests|DeskReplayTests|ProjectStoresTests|LoungeRoomEngineTests|LiveShowEngineTests|LiveSessionTests|RoomHandoffTests|SmallEngineTests|ArchitectureBudgetTests|WorkbenchStopAllTests|RoundtableEngineTests|InterfaceLanguageTests|ProjectOutputCompatibilityTests|ProjectPresentationTests|LiveOutputCompatibilityTests|DeskPresentationTests|ProjectStorageTests|SuspendedWorkflowTests'
swift test --skip-build
swift test -c release -j 5 --filter 'StreamOutputCompatibilityTests|DeskEngineTests|DeskReplayTests|ProjectStoresTests|LoungeRoomEngineTests|LiveShowEngineTests|LiveSessionTests|RoomHandoffTests|SmallEngineTests|ArchitectureBudgetTests|WorkbenchStopAllTests|RoundtableEngineTests|InterfaceLanguageTests|ProjectOutputCompatibilityTests|ProjectPresentationTests|LiveOutputCompatibilityTests|DeskPresentationTests|ProjectStorageTests|SuspendedWorkflowTests'
bash Scripts/test-headless.sh
```

用 git archive 取出基底 macos，僅覆蓋本批 Tests/AIROOMCoreTests 的 StreamOutputCompatibilityTests.swift 及 LiveShowEngineTests.swift。兩版各執行 `swift test -j 5 --filter 'StreamOutputCompatibilityTests|testLiveProgressStartsFreshForEverySpeakerAndClosesEachEntry'`。初次編寫測試時 SavedState 參數排列錯誤，修正測試後才比對兩版，不將編譯失敗計為驗證。

每次只在乾淨副本套用 [mutations.tsv](mutations.tsv) 的一筆替換，檔名相對於 macos/Sources。以同一條件跑對照、改壞及逐次還原。每組都能編譯，逐名核對失敗原因及實際測試後立即還原。

```bash
swift test -j 5 --filter 'StreamOutputCompatibilityTests|testLiveProgressStartsFreshForEverySpeakerAndClosesEachEntry'
```

## 驗證界線與待辦

17 個既有跳過均與上一版同名，涵蓋 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、版本查詢 1、VTS 1、ZCode 4。需要實帳號、真實 VTS 或線上服務的選用測試未開啟。ZCode 只做離線測試。未驗正式安裝版全流程、真人輸入法、真實 VTS、可聽音量、對外直播或 Windows。以上均為本機驗證，未列入其他 PR 的 CI 或 Claude 的審查。

四處原有的顯示文字判斷已移除。共用字典另外重構。使用最後同一候選版跑 #236 完整實機和 #279 重播，核對 #235、#237 及當版不變量後才建立 A 段基線。
