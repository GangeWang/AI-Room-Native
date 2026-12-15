# 直播與圖片工作的停止及重試

Codex 於 2026-12-15 在 Apple Silicon、macOS 27.3（26C60）、Swift 6.4、OBS 33.0.3 驗證 [#311](https://github.com/GangeWang/AI-Room-Native/issues/311)。基底為 [e4cad21](https://github.com/GangeWang/AI-Room-Native/commit/e4cad210fd77c815a3d80b1898ae2fea5dec19ef)，修正提交為 [62bb487](https://github.com/GangeWang/AI-Room-Native/commit/62bb4874b222c0c45725a956c000cbe5e90f0d7a)。

## 取消與收尾

[直播引擎](../../macos/Sources/AIROOMCore/LiveShowEngine.swift) 與 [圖片引擎](../../macos/Sources/AIROOMCore/ImageGenerationEngine.swift) 只對尚未受理取消的工作保留 ID。若執行器拒絕取消，下一次停止仍能重試。圖片已顯示占位訊息但尚未啟動時，停止後不發請求。

初版根據停止旗標決定是否收尾。自審發現，若在開播通知中同步要求停止，可能在停止後才啟動 OBS，並漏掉收尾。修正後，啟動前收到停止就不進入廣播。若在啟動回呼中收到停止，等回呼返回再結束廣播，且在通知收尾前先清掉標記。OBSShowDirector 沿用既有的輸出歸屬判斷。

## 在 Mac 重跑

在 macos 目錄執行，不啟用正式模型和雙 VTS 的實機開關。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift build --build-tests -j 5
swift test --skip-build --filter 'testStopCancelsActiveReplyAndOnlyStopsItsOwnRecording|testStopAllCancelsImageAndSettlesThePlaceholderWithoutRetry|testOnlyUnacceptedLiveCancellationCanBeRetried|testOnlyUnacceptedImageCancellationCanBeRetried|testIdleStopDoesNotAffectTheNextShow|testImageStoppedBeforeLaunchDoesNotStartARequest|testStopFromLaunchNotificationDoesNotLeaveOBSRunning|testStopDuringBroadcastSetupClosesOnceEvenIfStartFinishesLate'
swift test --skip-build --filter 'LiveStoreTests|LiveShowEngineTests|LiveStageSetupTests|LiveStageDirectorTests|LoungeAutomationStoreTests|ImageGenerationEngineTests|OBSTests|OBSShowDirectorTests|RecoveryTests|WorkstationRuleTests|ArchitectureBudgetTests|DeskReplayTests|HeadlessDeskHostTests|RoundtableStoreTests'
swift test --skip-build
bash Scripts/test-headless.sh
```

[直播操作](../../macos/Tests/AIROOMNativeTests/LiveStoreTests.swift)、[廣播回呼](../../macos/Tests/AIROOMCoreTests/LiveShowEngineTests.swift)和[圖片操作](../../macos/Tests/AIROOMNativeTests/LoungeAutomationStoreTests.swift)使用合成回覆與測試替身。一般取消在同一輪主執行緒連按兩次，重試案例先讓執行器拒絕一次，再連按至共三次。

| 案例 | 期望及最終實測 |
| --- | --- |
| A · testStopCancelsActiveReplyAndOnlyStopsItsOwnRecording | 取消一次、StopRecord 一次，沒有啟動公開串流 |
| B · testOnlyUnacceptedLiveCancellationCanBeRetried | 取消首次拒絕、第二次接受、第三次不重送。共兩筆取消、一次停錄 |
| C · testIdleStopDoesNotAffectTheNextShow | 閒置時零次停錄。接連兩場各取消和停錄一次 |
| D · testStopAllCancelsImageAndSettlesThePlaceholderWithoutRetry | 取消一次，圖片占位訊息中斷，沒有重送 |
| E · testOnlyUnacceptedImageCancellationCanBeRetried | 拒絕後重試，接受後不再送出。持久化一筆中斷訊息 |
| F · testImageStoppedBeforeLaunchDoesNotStartARequest | 送出後立即停止，零請求、零取消，恢復可用 |
| G · testStopFromLaunchNotificationDoesNotLeaveOBSRunning | 由封存資料變更通知同步要求停止，沒有 StartRecord、沒有模型呼叫、沒有遺留廣播 |
| H · testStopDuringBroadcastSetupClosesOnceEvenIfStartFinishesLate | 廣播啟動回呼內連停兩次，回呼返回後只結束一次，執行器未啟動 |

把相同案例套到基底產品碼，A 至 F 均失敗，G 通過，H 收到三次結束通知。初版 A 至 F 通過，但 G 的 OBS 替身收到 StartRecord，G、H 均遺留進行中的廣播。最終版八案全部通過。

## 反向驗證

在一次性副本逐項替換。每次只改動一處，執行上列八案時使用 `swift test -j 4 --filter` 加第一個篩選條件重新編譯，隨後還原。早期的重試測試只能看到逾時，已補上同步取消次數的斷言。送測版七項故障都命中預期斷言，沒有把逾時當成命中。

| 刻意改動 | 實際失敗 |
| --- | --- |
| 直播取消不檢查待處理 ID，接受後也不移除 | A、B、C 同一筆工作收到多餘取消 |
| 直播先移除 ID 再要求取消 | B 在執行器拒絕後欠一次重試 |
| 圖片取消已接受仍保留 ID | D、E 取消次數過多 |
| 圖片取消遭拒也清除 ID | E 少一次重試 |
| 略過圖片啟動前停止檢查 | F 執行器收到本應取消的請求 |
| 即使已停止仍呼叫 showStarted | G 在返回時仍有進行中的廣播 |
| 在 showStarted 返回前就標記需要收尾 | H 太早收尾，回呼返回後廣播仍在進行 |

還原後八案再度全過。343 份來源、測試、資源和腳本的摘要一致。全量 1,021 項，1,004 通過、17 既有跳過、0 失敗。原 1,015 筆名稱與結果相同，六項新增、兩項既有加強。132 項專項已包含在全量，獨立無畫面重播另 5 項全過。

## 本機 OBS 實錄與驗證界線

隔離版使用既有 QA 設定。測試工具切換集合，AI Room 切換節目場景並開始本機錄影。在直播和工位各有一筆等待中的合成請求時，連續呼叫兩次全部中止。兩個請求各取消一次，OBS 只記錄一組錄影開始和結束。背景、字幕、5.250 秒 MKV 全片解碼、設定及場景集合復原和關閉都通過。G、H 的啟動時序使用替身驗證。

沒有啟用 16 個正式 CLI 案例和 1 個雙 VTS 案例。未驗人聲、正式安裝版總驗收、Windows 或公開推流。沒有改變存檔格式、公開協定或畫面組裝。
