# Mac A 段｜共用狀態的唯讀介面

Codex，2026-12-16，台北。從 [212bad7](https://github.com/GangeWang/AI-Room-Native/commit/212bad79f38e4d7f5c39fc26ef7195dcd263b7d5) 到 [9661fb7](https://github.com/GangeWang/AI-Room-Native/commit/9661fb7d2b2b043eb062d19b54e839ab4e0101a8)，macos 樹 `f14f6371eea8d8293c878732246a6f6eab784806`。Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4。

這是 [#279](https://github.com/GangeWang/AI-Room-Native/issues/279) 規劃 12 的第一批。狀態邊界驗證完成，純畫面訊息、本地化、最終 [#236](https://github.com/GangeWang/AI-Room-Native/issues/236) 和 A 段基線仍待完成。

## 修改和相容性

- WorkbenchModel、ArchiveStore、四個功能 Store 都唯讀取得 archive。AgentActivity 和 WorkbenchModel 只讀取活動旗標。移除兩個沒有呼叫端的房間寫入方法。
- Core 中需要改存檔的功能都使用同一個 ArchiveState。ArchiveStore 保留 Mac 的畫面變更通知及 DeskComposer 的草稿工作，移除可寫的 SavedStateHolding 協議實作。沒有增加 UI 框架相依、存檔欄位或 WorkbenchModel 成員。
- 啟動順序保留 LaunchSequence 的原有掛接點。ArchiveState 經由既有執行器觀察用量，依成員和事件當天記帳，回到 MainActor 後檢查原宿主是否還在。保留原本存檔時機。每次回呼都立即寫檔會影響停寫狀態，已用反向測試攔截。
- 單一職責與介面隔離的代價是組裝端需要傳入同一組執行器、狀態和提示服務。App 的原初始化入口仍在。測試使用 WorkbenchFixture 保留組裝時的 Core 物件，在對應的操作時點安排測資，繼續從 UI 端讀回結果。未變更執行器通訊、提示詞、實際計費方式、狀態檔或公開的 Core 協議。

## Codex 本機實測

| 批次 | 結果 |
|---|---|
| 修前 | 舊程式加入唯讀斷言，原 187 項通過，新測試的 12 處斷言均失敗。單獨重跑亦命中。 |
| Mac 全量 | 1,143 通過、17 預設跳過、0 失敗 |
| 無畫面 | 150/150 通過，含載入、還原、工位、協作、直播及本次兩項用量案例 |
| 逐名比較 | [新清單](cases.tsv)和[前版](../MacArchive332/cases.tsv)的 1,304 筆結果相同。新增 4 個方法，其中 2 個也在無畫面端執行。合計 1,310 筆，1,293 通過、17 跳過。 |
| 重點 | Debug、Release 各 195/195，逐名相同。與全量重疊的案例不重複加總。 |
| 反向 | [九組改動、失敗原因和還原清單](mutations.tsv)。每次只改一處，還原後各 4/4。 |
| 架構和回歸 | 六項架構測試、舊檔載入、畫面通知順序、共用執行器的額度等待、指揮室預算及還原守門通過。與前輪比較，Release 及無畫面建置未新增警告種類。 |

新測試的可重現輸入如下。

1. 嘗試把兩個 archive 和十個旗標的 KeyPath 轉成 WritableKeyPath，十二個轉型都不應成立。
2. 關閉背景工作後觀察者為空。讓啟動步驟接線，模擬 Claude 一次 attempt。Claude 總數為 1，Codex 為 0，存檔尚未改變。
3. 以 Unix 秒數 1700000000 和下一個本地曆日，模擬兩位成員的 attempt、delivered、completed、notReached、notSent 和 unknown。核對事件到達前的通知、逐日帳本、未送達修正和前後磁碟內容。
4. 事件已排入主執行緒時釋放原宿主，再從保存的舊回呼傳入事件。新宿主應可記一次，舊成員用量保持為零。

```bash
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='SharedStateBridgeTests|WorkbenchSharedStateTests|LaunchSequenceTests|WorkstationTests|ActivityStateTests|DeskReplayTests|AccountQuotaStoreTests|ArchitectureBudgetTests|RecoveryTests|LiveStoreTests|RoundtableStoreTests|CommandRoomStoreTests|ProjectStoresTests|LoungeAutomationStoreTests|SuspendedWorkflowTests|DeskStoreTests|WorkbenchStopAllTests|QuotaAndStateTests'
swift test -j 5 --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 5 --filter "$focus"
```

反向驗證以獨立副本操作，依 mutations.tsv 的 file 欄找到 macos/Sources 內的來源，將 removed 替換為 replacement。反斜線 n 表示換行。逐案執行下列命令，確認失敗方法，還原原文後用相同指令重新驗證。錯置成員和重複記帳也會讓等待「剛好一次」或「Codex 有登記」的條件逾時。

```bash
swift test -j 5 --filter 'testAppExposesOnlyReadOnlyArchiveAndActivitySnapshots|testCallObserverUsesEventDayAndMemberWithoutForcingASave|testCallObserverDropsQueuedEventsAfterHostRelease|testLaunchStepConnectsRunnerToTheObservedLedgerOnlyWhenRequested'
```

## OBS 與未驗範圍

在獨立副本驗證 365 個來源、資源和測試檔案，再加本機 LiveOBSRecordingCheck 入口。確認沒有其他 OBS、AI Room、VTS 實例或正在使用的輸出。使用隔離 QA 設定和合成回覆，由 AI Room 切場景、送字幕、啟動 OBS 33.0.3 本機錄影及連按兩次全部中止。工位和直播各取消一次。確認停止後復原原設定與場景集合，退出此次實例。影片 5.317 秒，H.264 1920×1080、AAC。ffprobe 查核串流，ffmpeg -v error -xerror -nostdin -i clip.mkv -map 0 -f null - 完整解碼成功，未公開推流。影片和含本機路徑的日誌保留本地。

17 個預設跳過與基底相同。Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、版本查詢 1、VTS 1、ZCode 4。此次分批驗證沒有啟用外部模型、版本服務或 VTS，ZCode 只做離線驗證。Windows 暫緩。CI 與他人審查另看 PR。

## A 段最終基線

#279 的程式完成後，固定同一份最終候選版，再完整執行 #236 和 #279。重新比對 be706a6 以來的累積差異、SOLID 和當版狀態不變量。分批結果僅作對照。保留原本 [03 的重播輸入](../DeskReplay.md)，不以候選版輸出直接覆寫它。

驗收通過後建立 A 段基線，保存可追溯的提交、macos 樹、正式安裝版版本、工具鏈、固定輸入與雜湊、兩端逐名測試與反向結果、實機流程和未驗清單。確認每項補測各自的結果，檔案路徑和帳號資料先去識別。之後 B 段以此為比較起點。
