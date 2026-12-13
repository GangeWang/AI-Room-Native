# macOS ZCode 回覆中斷驗證

基準為 #184 合併點 `53829cf`，修正為 `aa34235`。用合成資料及本機子程序模擬 ZCode，不需要登入或連外。

## 在 Mac 重跑

從專案根目錄執行。第一行的兩組測試共 31 項，應全部通過。第二行跑全套。

```sh
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'ZCodeReplyLineTests|ZCodeInputTests')
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

## 重現與比對

在乾淨的測試工作區執行。[反向補丁](ZCodeReplyBoundary_revert.patch) 只還原讀取器，留下新測試。第一次測試預期失敗，接下來還原並重跑。

```sh
patch=docs/verification/ZCodeReplyBoundary_revert.patch
git apply --check "$patch"
git apply "$patch"
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'ZCodeReplyLineTests|ZCodeInputTests')
git apply -R "$patch"
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'ZCodeReplyLineTests|ZCodeInputTests')
git status --short
```

以下兩行是最小範例。模擬子程序會在第二行使用請求實際帶來的 ID。

```text
{"url":
{"id":1,"result":{"text":"ready"}}
```

#184 的讀取器把兩行接在一起，完整的回覆也無法解析。實際管線測試會等到測試設定的 3 秒逾時。修正後原請求直接收到 `ready`，沒有重送。這是傳輸中斷的合成重現，尚未觀察到正式 ZCode 發出殘缺回應。

## 檢查範圍

- 在鍵名、冒號或跳脫鍵名後中斷，下一筆有圖片與文字。逐一測試下一行的每個切點，保留文字、請求 ID 和原排版，繼續略過重複的圖片資料。
- 連續殘缺行與空白行後的事件仍能送達。下一筆回覆本身的圖片網址也可跨行。有效的物件型欄位值仍留在父物件內。
- 前一行已接近 16 MiB 時，下一筆完整結果仍有自己的額度。任一筆完整 JSON 超過 16 MiB 仍會拒絕，單張圖片網址的 20 MiB 上限沿用。前後兩段尚有歧義時，讀取器暫時分別限制兩段的大小。
- 只在等候 `url` 的冒號或值時遇到實際換行，才記下新行起點。新行以物件開頭且能獨立解析時才取代殘缺前段。一般讀取切點不會被當成新回覆。這由 `ZCodeReplyLine` 負責，只有這種候選物件需要額外解析，未更動請求分派、訂閱、登入、共用介面或儲存格式。

## 實測結果

在獨立目錄使用同一組 31 項測試，舊版有 6 項失敗，修正後全部通過。全套比對和 AI Room 控制 OBS 的本機錄影結果見根目錄 `TODO.md` 的 #184 複審項目。
