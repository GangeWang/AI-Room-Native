# macOS ZCode 圖片網址跳脫驗證

對應 #176 的審查項目。以 #182 合併點 `2e9a45e` 為基準，修正為 `d40d0db`。測試使用合成回應，不需要登入或呼叫模型。

## 重跑

從專案根目錄執行。第一行只測回應讀取，第二行包含續談、附件、架構及其他 macOS 測試。

```sh
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter ZCodeReplyLineTests)
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

讀取器的八項測試都應通過。四項新測試分別檢查下列情況。

- PNG、JPEG、GIF、WebP 在每一個位元組切點分成兩段，包含反斜線與斜線之間的切點。同一筆內也有未跳脫的圖片、文字和檔名。
- 逐位元組讀取含跳脫字元的文字、一般連結、PDF 和 SVG。輸出應逐位元組相同。
- 八張各含 4 MiB Base64 字元的圖片共用一筆訊息。保留八份檔案紀錄與回答，僅清空回傳中的重複圖片網址。
- 單張回傳網址含標頭與跳脫字元，讀到 20 MiB 仍接受，再多一個位元組就拒絕。一般 JSON 仍限制為 16 MiB。

## 比對舊版

在已包含本次修正、沒有其他修改的測試工作區執行。反向補丁只還原回應讀取器，保留新增測試。中間的測試預期失敗，最後兩行復原並核對工作區。

```sh
git apply --check docs/verification/ZCodeImageEscape_revert.patch
git apply docs/verification/ZCodeImageEscape_revert.patch
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter ZCodeReplyLineTests)
git apply -R docs/verification/ZCodeImageEscape_revert.patch
git status --short
```

舊版的八圖、單張上限及分段測試會失敗。它只略過 `data:image/`，遇到 `data:image\/…` 便把整張圖片算進一般訊息。一般文字不受影響的測試在兩版皆通過。

## 額外離線重播

用 #176 留存的八張合成 PNG 回應，僅把八個圖片媒體類型的分隔斜線改為 JSON 跳脫寫法。兩份回應含換行分別為 32,053,525 和 32,053,533 位元組，每次讀取 4 KiB。舊版讀取第二份時誤報單筆訊息過大。修正後兩份輸出同為 7,940 位元組，逐位元組相同，文字及八份 SHA-256 摘要都在。這只驗證接收端，沒有證據顯示目前的 ZCode 一定會產生跳脫寫法。

## 設計檢查

`ZCodeReplyLine` 仍只處理單行分段讀取。兩種斜線都納入原本的格式比對，按最長組合保留分段交界。沿用四種圖片格式與容量限制，沒有更動模型輸入、登入、附件儲存、共用介面或 UI 相依。全套及本機錄影結果見根目錄 `TODO.md`。
