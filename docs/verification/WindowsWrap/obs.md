# #211　OBS 獨立本機錄影驗收

2026-12-29 19:52 +08:00　Windows 11 26300 x64、NTFS、OBS Studio 32.0.1 portable、.NET SDK 10.0.405。以下數據來自獨立的 OBS 測試場景，與 AI Room 主程式、VTube Studio 實機和跨平台 CI 的結果分開計算。

## 驗收結果

| 檢查 | 預期 | 實測 |
|---|---|---|
| 輸入 | 單一合成色塊，所有音訊通道空白 | 只有 `color_source_v3`，第 1–6 通道均未綁定來源 |
| 啟停 | 錄影從停止到啟動，再回到停止。全程不推流 | 已回讀兩次狀態轉換，觀測期間串流保持關閉 |
| 媒體 | 單一可讀 MP4，預期約 7 秒，640 × 360 | H.264，30 fps，217 幀，1,080,636 位元組，讀回 7.234 秒 |
| 開頭 | 1.300 秒畫面以紅色為主 | 平均 RGB (192, 0, 0) |
| 結尾 | 結束前 1.300 秒畫面以藍色為主 | 第 5.934 秒平均 RGB (0, 0, 191) |
| 關閉 | 只正常關閉本輪測試副本 | 退出碼 0。OBS 日誌另記 `Number of memory leaks: 1`，來源未定位 |

合成 MP4 的 SHA-256 為 `6FF39CF0BAD64527050D917895DD54F9949B82BF3B17DD82A20432EAEE98C49E`，供核對本次留存的測試檔。重跑時錄製時序和編碼可能不同，不以雜湊相等作為通過條件。

## 重跑方式

1. 用新的 Windows OBS portable 副本，指定空白設定及新錄影資料夾。不要複製現用場景、帳號、外掛授權或推流設定。測試程序限制在同一組 4 實體核心的全部 8 條硬體執行緒。本次實測配對為 0/1、2/3、4/5、6/7，遮罩 `0xFF`。OBS、錄影封裝和主控台子程序共 29 筆觀測均符合限制。
2. 僅載入 `frontend-tools`、`image-source`、`obs-ffmpeg`、`obs-outputs`、`obs-x264`、`obs-transitions`、`obs-text`、`rtmp-services`。不載入 WebSocket、桌面或裝置擷取、麥克風、瀏覽器和 NDI 外掛。使用無外連的隔離環境。本次另把服務清單更新限制到只在該子程序有效、經核對沒有監聽的本機代理端點。
3. 設定一般 MP4、x264、30 fps，畫布和輸出皆為 640 × 360。以 OBS 內建 Lua 前端 API 在空白場景 `QA211` 新增一個同尺寸 `color_source_v3`，名稱 `QA211Swatch`，初始色值 `0xff2020e0`。確認輸入清單只有此色塊、沒有全域音訊來源、錄影和串流都未啟動。
4. 呼叫 `obs_frontend_recording_start()`，等 `obs_frontend_recording_active()` 回傳 true。每 250 ms 檢查一次 `obs_frontend_streaming_active()`，若為 true 就停止驗收。錄影啟動後第 14 次檢查用 `obs_source_update` 把色塊改為 `0xffe02020`。第 28 次檢查呼叫 `obs_frontend_recording_stop()`，確認錄影狀態回到 false 且檔案已落地，再關閉該視窗。
5. 用 Windows 的 `MediaClip.CreateFromFileAsync` 開啟錄影，放入 `MediaComposition` 讀取 `Duration`。在 1.300 秒和結束前 1.300 秒用 `GetThumbnailAsync` 取最接近的影格，解碼成 320 × 180 RGBA，對各畫面 57,600 個像素計算 RGB 通道平均值。兩張的預期主通道都需至少 170，另外兩個通道各不超過 80。本次另檢查播放時間在 5 至 14 秒之間，尺寸符合設定。

## 實測事件摘要

以下時間為 UTC，取自本機測試日誌。錄影狀態取樣與檔案首尾影格的時間基準不同。

```text
11:52:15  red stream=off
11:52:16  source color_source_v3
11:52:16  audio-channels-empty stream=off request-record
11:52:17  recording stream=off
11:52:20  blue stream=off
11:52:24  request-stop stream=off
11:52:24  PASS recording=off stream=off
```

## 異常與範圍

- 第一輪發現外掛搜尋目錄重複，OBS 自行更新 RTMP 服務清單並連出 HTTPS。驗收程式在錄影前中止並關閉測試副本。第二輪移除重複的搜尋路徑，子程序的服務清單更新指向本機未開啟的端點。OBS 日誌確認更新無法連線。15 次網路取樣均未發現非本機連線或可供連入的服務。沒有改全機代理或防火牆。
- OBS 會將空音軌編成 AAC。這次驗證音訊輸入為空，未分析整條音軌，也沒有測真實語音。
- 未驗對外推流、直播平台收件、NDI、OBS WebSocket 或 AI Room 直接操控本次錄影。本項只證明 Windows 實際 OBS 的本機錄影、畫面切換、停止與檔案解碼結果。
