# Windows 本機直播驗收（#211）

[codex windwos換核]　2026-12-29，程式基準 `2ab1f898`。Windows 11 26300 x64、NTFS、Swift 6.4.4、Steam 版 VTube Studio 1.35.10 隔離副本。測試、子程序和取樣程式限同組 4 核 8 緒（0xFF）。無對外推流，未讀取或修改正式場景或人物卡。

## 真實 VTube Studio 和身體工具

22.286 秒完成一場兩輪靜音直播。由測試主持人經 MCP stdio 呼叫 Windows 的 `airoom-body.exe`，透過正式 Host、LiveBodyHub、具名管道與 VTube Studio 控制 Tororo。主持人使用預定腳本，沒有要求外部模型發言。語音關閉，OBS 的開始、停止回覆由測試替身提供。另見 [OBS 獨立錄製](obs.md)。

1. 使用全新測試資料和單一 Tororo 模型，關閉影像擷取裝置、收音、虛擬攝影機與 NDI。只在隔離副本啟用 Start API，測試程式連到本機 8012。由擁有者按 Allow 授權 `AIROOM Native (codex)`。確認目前模型已載入，用本次記憶體授權連接舞台及身體，確認待機幀已送出。
2. 在 Tororo 的設定將 `AIROOMcodexBrowAngle` 的 −1 至 1 對應到 `PARAM_BLOW_L` 和 `PARAM_BLOW_R` 同值。左臂 `AIROOMcodexArmL` 的 −1 至 1 對應 `PARAM_ARM_L` 的 2 至 −2，右臂 `AIROOMcodexArmR` 對應 `PARAM_ARM_R_MOVE` 的 2.5 至 −2.5。肘部輸入保持零。這些映射只用於本次測試模型。
3. 用隔離 Host 開啟 `live`、`stage.connect`、`live.start`，限兩輪，間隔設為零。讓主持人啟動隨附身體程式，透過 `initialize`、`tools/list`、`describe_body` 核對工具、聲音、發言權和模型連線。未取得發言權時 `say` 必須拒絕，之後依序執行下列四個 `pose`。每次過渡 0.2 秒，等待 0.6 秒後取四秒穩定區間。每輪各用一次 `say`，核對逐字稿只有 `QA211 turn 1`、`QA211 turn 2`。
4. 在 **隔離驗收副本** 的身體傳輸層加一個讀取器。每約 230 毫秒在注入後以獨立請求編號呼叫 `Live2DParameterListRequest`，分流自己的回覆，只記錄選定參數與時間。這項量測工具沒有加入產品。同步取樣本次 VTS 視窗，比對畫面和下表。共 80 筆回讀，全部有載入模型且 API 錯誤碼為 0，90 張視窗幀。[逐筆參數](vts.tsv) 以授權開始為時間原點。
5. 兩輪後自動結束，發言權釋放、身體程式退出碼 0，舞台繼續送待機幀。確認可重新開場，再關閉本次 VTS 副本並確認測試埠已釋放。

| 輪次 | 輸入（眉、左臂、右臂） | 預期與實際 Live2D 輸出（左眉、右眉、左臂、右臂） | 穩定區間 |
|---|---|---|---|
| 1 | 0, 0, 0 | 0, 0, 0, 0 | 17/17 |
| 1 | 1, 1, 0 | 1, 1, −2, 0 | 17/17 |
| 2 | −1, 0, 1 | −1, −1, 0, −2.5 | 17/17 |
| 2 | 0, 0, 0 | 0, 0, 0, 0 | 17/17 |

白貓左右前腳依序抬起及放下，肉眼可見。兩個眉上區域各取 25 × 14 像素，眉角正負兩幀各有 144、119 像素不同，額頭中央對照區不變。回到中立時眉上區域與起始畫面一致。眉部變化細微，未將手臂與眉角分開做單一變數控制，無法由此推定其他人形模型的視覺效果。未測對外平台、觀眾收件、語音或正式人物模型。

### 先前嘗試

第一次視窗為隱藏狀態。核對隔離程序、執行路徑及視窗歸屬後顯示。第一次直接呼叫測試程式缺少 Swift Testing 的執行期搜尋目錄，補齊後啟動。第一次 API 授權等待 120 秒未取得授權，擁有者在場後重新申請並核准。沒有將先前授權紀錄算作本次通過。

## 兩位主持人的自動回歸測試

在 Windows 儲存庫根目錄執行以下命令，不用裝 VTS、登入或開啟 OBS。

```powershell
swift test -j 3 --filter WindowsPresenterTests
```

[交棒案例](../../../cli/Tests/AIROOMHostTests/WindowsPresenterTests.swift) 使用兩個合成主持人、替身傳輸及錄影回覆，核對實際舞台的待機幀、身體設定、眉毛和雙臂的輸入名稱與數值、交棒後拒收上一位的過期台詞、限兩輪自動停止、等待錄影停止確認，最後兩個角色都恢復待機。10/10 通過，另用同一份執行檔[連跑五輪](decisions.md)均過。

在隔離副本以 `swift test -j 3 --filter testBodyShowHandsBackBothRigsAndIgnoresThePreviousSpeakersLateLine` 每次只移除 [LiveBodyShow](../../../core/Sources/AIROOMCore/LiveBodyShow.swift) 的一處保護，檢查失敗後還原並核對原檔雜湊。

| 刻意更動 | 實際失敗 |
|---|---|
| 拿掉 `spoke` 的當前發言人檢查 | 遲到的 `STALE-LINE` 進入字幕及轉發 |
| 拿掉開場的 `stage.handOver` | 兩個待機驅動都沒有交出控制 |
| 拿掉收尾的 `stage.takeBack` | 20 秒內未恢復兩個待機驅動 |

全部還原後，交棒測試 0.984 秒通過，和兩個指揮室案例合計 3/3。
