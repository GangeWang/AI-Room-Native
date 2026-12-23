# B 段最後一次逐條核對狀態不變量（#308）

[Codex 後續追加驗證](Codex.md)補上 I9 第一層取消、I4 停寫與錯誤通知，原 75 筆加上六個正式案例後為 [81 筆](codex/invariants.tsv)。下方保留首輪數字。

Claude 於 2026-12-23（Asia/Taipei）核對 [e84350c](https://github.com/GangeWang/AI-Room-Native/commit/e84350ceff257a93d7d61411d5d7c2b27b356dc9)。清單以同一提交的[根目錄 invariants.md](../../../invariants.md) 為準，包含 I1–I21 和尚未正式加入的 I22–I24。結果是 24 條都成立，沒有找到產品錯誤。補了兩個原本沒有測試看著的情況。

## 做法

1. 逐條讀現行程式，確認寫入點、守門和呼叫入口。原稿的行號多半已經過時，這次以函式名稱為準。
2. 每條對到具名測試，讀三平台完整測試的實際結果。案例沿用 [Delivery286](../Delivery286/invariants.tsv) 的對照，另選 34 個不同角度的案例。共 75 筆，見[逐案結果](invariants.tsv)。
3. 在隔離副本逐一改壞 33 處守門，還原後再跑一次。29 處第一次就有測試失敗，其餘 4 處的原因見[反向驗證](reverse.tsv)和下方說明。
4. 在安裝版比對三種儲存狀態下的按鈕。見[按鈕對照](buttons.tsv)。

## 測試結果

| 平台 | 通過 | 失敗 | 略過 | 不適用 |
| --- | ---: | ---: | ---: | ---: |
| Mac | 75 | 0 | 0 | 0 |
| Linux | 42 | 0 | 0 | 33 |
| Windows | 39 | 2 | 1 | 33 |

- 不適用是只在 Mac 畫面端的測試，或該平台沒有編譯的案例。
- Windows 失敗的兩筆是 I16 的 `testZCodeMissingAndUnreadableLoginStayOffTheSharedPipe` 和 I17 的 `testMissingSessionFallsBackToFullPromptOnce`。兩者都在既有失敗清單內，由 #386 追蹤。因此 I16、I17 在 Windows 只有部分驗證。
- Windows 略過的一筆是 I24 的 `testStopAllCancelsRunsAndAContinuedRoomStartsANewConversation`。

## 安裝版的按鈕

- **只在記憶體**：會寫檔的入口都停用，可以存檔時恢復可用。包括傳送、附件、工作資料夾、新議題、新專案、排程類型、上傳圖片、畫圖、備份、匯出和刪除備份。只改記憶體的選項（例如模型、代表色、個性）兩種狀態都能用，符合 I10。
- **開始直播**：合成存檔沒有主題時，這顆按鈕在兩種狀態本來就都停用，不能當證據。填入主題 QA308 再比一次，只在記憶體時仍停用，送出按下動作後沒有呼叫成員，存檔也沒變。可以存檔時則變成可用。
- **新增指揮室**：只在記憶體時仍能打開填寫視窗。填好資料夾和目標後按「建立並開始」，畫面顯示「無法儲存指揮室。請先解鎖本機存檔。」，視窗保持開啟，專案資料夾沒有改變，也沒有呼叫成員。符合清單 I12 由函式擋下的寫法。
- **等待確認覆蓋**：畫面只剩「取消」和「繼續覆蓋目前資料」能用，工具列停用，符合 I5。

## 核對時發現的事

- **I4 比清單寫得更嚴**。原稿列了四個只靠畫面擋的例外：成員圖片、備份、匯出、刪除備份。現在四個都在函式裡檢查能否存檔。
- **I12 有兩道守門沒有測試**。程式是對的，但拿掉後測試仍通過：
  - `LiveStageSetup.launchVTubeStudio`：案例沒有打開舞台開關，本來就不會執行到檢查的地方。
  - `LiveShowEngine.start`：直播間已經存在時，只剩這一道擋住開播，沒有案例看著。
  - 已補強 `testNothingConnectsOrLaunchesWhileTheStateCannotBeSaved`，並新增 `testAShowCannotStartWhileNothingCanBeSavedEvenWhenItsRoomExists`。再改壞一次，兩個都會失敗。
- **I9 有兩道保護**。還原會取消排程中的存檔，計時器若仍觸發，停寫期間也不會寫入。只拿掉第一道時沒有測試失敗，拿掉第二道會失敗。

## 沒有驗到

- 沒有用真實帳號重現 I17 的續談失敗。agy 改寫錯誤文字的風險仍是推論。
- 斷電和強制結束只有測試裡的中斷點，沒有實際斷電。
