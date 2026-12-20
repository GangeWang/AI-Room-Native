# B 段總驗收 #306　累積審查

Codex 於 2026-12-20 在 [#406 合併點 9620a07](https://github.com/GangeWang/AI-Room-Native/commit/9620a0719304d0722d1ed82951821c65a5cad66e) 完成第一次總審。**兩個帳號探測問題已實測並分案。建議先修 #407，再定正式安裝驗收的候選版。** 本批保留產品、測試目標和固定測資原樣，只提交審查、證據及待辦。本輪沒有替 #307、#308 簽核。

前半段引用 [#333 對 be706a6 到 53696cb 的審查](../FullReview-be706a6.md) 和 [#361 的 A 段三方驗收](../MacASignoff/README.md)。#366 完成後的 [06b37de](../ABaseline/README.md) 是此次起點。對照前一版使用 `7055e76`，即 #406 的第一父提交。總共追溯 24 個合併點和 372 個變動檔案。

| 優先序與追蹤 | 實測結果 | 影響與建議 |
|---|---|---|
| P2 [#407](https://github.com/GangeWang/AI-Room-Native/issues/407) | Mac 與 Linux 指定 home 後，若環境有不同 HOME，工作站啟動的替身 CLI 會在另一個目錄下判定狀態。 | 底層順序從 A 段就有，B 段在 #398 加入公開工作站後，與新入口宣告的家目錄注入行為不符。先釐清參數優先序並補正式測試。 |
| P3 [#408](https://github.com/GangeWang/AI-Room-Native/issues/408) | Mac 的 276,000 bytes 合成模型清單在期限 2 秒和 8 秒時都逾時。直接解析成功，兩次小清單都成功。Linux 用 `cat` 傳同一份檔案時未逾時。[#409 複核](https://github.com/GangeWang/AI-Room-Native/pull/409#issuecomment-7885456628) 後改用 `dd bs=1024`，Mac 和 Linux 都在 65,536 bytes 成功、65,537 bytes 逾時。 | A 基線與候選皆有。建議讓讀取與等待同時進行，保留超時和輸出量限制。未確認真實服務輸出是否達此長度。 |

本頁保留 #306 當時的基準結果。後續的跨平台重現、修復及還原驗證見[帳號探測報告](../AccountProbes407/README.md)。

詳細判定、還原與失敗證據見[補測報告](Probes.md)及[逐次觀察值](probes.tsv)。兩個問題均在獨立副本加入替身後發現。以下列的是未加入探測檔的正式測試，不能用正式測試通過推論這兩項也正常。

## 正式基準和實機結果

表中依序為通過／失敗／跳過。每一欄由本次重新執行，非 Apple 套件另對照 [#405 已封存結果](../Delivery405/cases.tsv)。本輪重新編譯的基線與前一版對照只在 Mac 執行。

| 測試組 | A 起點 06b37de | 合併前 7055e76 | 候選 9620a07 |
|---|---:|---:|---:|
| Mac 全量 | 1,258 / 0 / 17 | 1,401 / 0 / 17 | 1,407 / 0 / 17 |
| Mac 獨立無畫面 | 231 / 0 / 0 | 332 / 0 / 0 | 353 / 0 / 0 |
| Linux Swift 全量 | 未重跑 | 未重跑 | 982 / 0 / 9 |
| Windows Swift 全量 | 未重跑 | 未重跑 | 838 / 75 / 76 |

- Mac 兩個原有批次的完整名稱都還在且結果一致。#367 封存時在 1,275 項之外補了 0.6.0 指揮室、額度等待值與 JSON 結構兩項測試，所以 [A 段清單](../ABaseline/cases.tsv) 為 1,277 + 231 = 1,508 項。這 1,508 筆結果及 5 份固定檔案的 SHA-256 均與候選相同。
- 對前一版，Mac 新增 6 項正式測試，無畫面多 21 項，含 15 項既有工作站及目錄測試。與 #405 的同一份測試輸入逐名核對，候選 Mac 和 Linux 一致。Windows 只有 [#395](https://github.com/GangeWang/AI-Room-Native/issues/395) 由失敗變為通過，其間歇問題仍開啟。
- Windows 的 75 項失敗為 [#386](https://github.com/GangeWang/AI-Room-Native/issues/386) 66 項、[#387](https://github.com/GangeWang/AI-Room-Native/issues/387) 1 項、[#388](https://github.com/GangeWang/AI-Room-Native/issues/388) 6 項、[#389](https://github.com/GangeWang/AI-Room-Native/issues/389) 2 項。Windows 宿主換核由 [#391](https://github.com/GangeWang/AI-Room-Native/issues/391) 另排。
- 三台的獨立套件分別通過 92 項，涵蓋檔案 36、加密與雜湊 3、附件交易 15、工作副本 23、執行 8、媒體 7。三台都實測第二個寫入者會等第一個退出再進入。Windows 的平台特例會驗 NTFS 檔案編號及缺少 Unix 介面的拒絕路徑，其他兩台驗 POSIX 權限及本機 socket，不能單憑相同總數認定涵蓋相同。
- Mac Release 定向 208 通過、4 項跳過。SwiftPM 外部客戶端、兩支 companion 的 Debug 和 Release、六次本機交握、Linux Release Core 與相依圖均過。
- 反向驗證在 Mac 逐一做 31 次，Linux 和 Windows 各 2 次，**35/35 都由指定測試抓到**。還原後 Mac 37/37、Linux 和 Windows 各 28/28。另由 Mac Bash 檢查三台的六個重播名稱，各自缺一項時 18/18 擋下。每次還原完整清單後成功。
- OBS 33.0.3 由隔離的 AI Room WorkbenchModel 控制，使用合成回覆 Cold Start QA277。背景和字幕均更新，兩次全部中止只各取消工位與直播一次。錄影 5.317 秒、H.264 1920 × 1080、AAC，ffmpeg 全片解碼成功。原場景集合和設定已還原，原本開啟的正式 App 保留，正式存檔雜湊相同。本次新開的 OBS 已結束，影片只留本機。沒有推流。

## 交接和證據

- [逐批程式審查與 SOLID](Review.md) · [372 檔變更索引](changes.tsv) · [Swift 公開介面差異](api.tsv)
- [重跑步驟、跳過與未測範圍](Rerun.md) · [逐案結果](cases.tsv) · [反向驗證](reverse.tsv) · [測試清單檢查](gates.tsv) · [建置與錄影摘要](checks.txt)
- GitHub 對 `9620a07` 執行的 [macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/50610242284) 與 [Linux Core CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/50610242257) 均通過。這是候選合併點的 CI。上方列出的是 Codex 另外實測，先前的 Claude 審查及三方簽核只作歷史證據。
- [#306](https://github.com/GangeWang/AI-Room-Native/issues/306) 的累積報告與問題分案已備妥。正式安裝版全流程 [#307](https://github.com/GangeWang/AI-Room-Native/issues/307) 及不變量逐項簽核 [#308](https://github.com/GangeWang/AI-Room-Native/issues/308) 仍待執行。若中途修程式，應以修正後同一個合併點更新 #306 差異與測試，再進行兩項驗收。
