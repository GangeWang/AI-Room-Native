# macOS ZCode 圖片網址跳脫驗證

#184 的首次修正為 `d40d0db`，複審交接為 `8c83f96`，補強分段讀取的提交為 `9139643`。整合基準為 #183 的 `63b53d1`。測試使用合成回應，不需要登入或呼叫模型。

以下測試數字與反向補丁對應當時的程式碼。請在 `9139643` 的乾淨測試副本重現這份紀錄。#184 合併後的回覆中斷測試與反向補丁見 [ZCode 回覆中斷驗證](ZCodeReplyBoundary.md)。

## 重跑

從專案根目錄執行。第一行只測回應讀取，第二行包含續談、附件、架構及其他 macOS 測試。

```sh
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter ZCodeReplyLineTests)
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

讀取器的 16 項測試都應通過。首次修正包含四項回歸檢查。

- PNG、JPEG、GIF、WebP 在每一個位元組切點分成兩段，包含反斜線與斜線之間的切點。同一筆內也有未跳脫的圖片、文字和檔名。
- 逐位元組讀取含跳脫字元的文字、一般連結、PDF 和 SVG。輸出應逐位元組相同。
- 八張各含 4 MiB Base64 字元的圖片共用一筆訊息。保留八份檔案紀錄與回答，僅清空回傳中的重複圖片網址。
- 單張回傳網址含標頭與跳脫字元，讀到 20 MiB 仍接受，再多一個位元組就拒絕。一般 JSON 仍限制為 16 MiB。

## 複審補強

- 四種圖片格式搭配冒號前後的空格、Tab、CR、LF。在每一個位元組切點拆為兩段，再逐位元組傳入。另以 8,192 個空格和實體換行模擬通訊程序把同一筆資料拆開。只有尚待冒號或值的 `url` 欄位會把行末換行視為欄位空白。
- 單一回應混用一般斜線、`\/`、`\u002F`、`\u002f`、跳脫鍵名和標頭。保留原始鍵、空白、文字與其他欄位，略過圖片內容直到第一個未被跳脫的結尾引號。
- 使用不同寫法分別傳入八張圖和單張臨界大小的網址。比對一般 JSON 剛好為 16 MiB 時，分段讀取中的候選圖片標頭不會觸發誤報。不支援的網址仍計入一般上限。
- 檢查普通文字裡的假網址、獨立的 `"url"` 字串、非目標鍵、非字串值、HTTPS、SVG、PDF 與後續回應，確認沒有誤刪或跨筆合併。

## 比對舊版

在已包含本次修正、沒有其他修改的測試工作區執行。反向補丁只將回應讀取器還原到 #183，保留新增測試。中間的測試預期失敗，最後兩行復原並核對工作區。

```sh
git apply --check docs/verification/ZCodeImageEscape_revert.patch
git apply docs/verification/ZCodeImageEscape_revert.patch
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter ZCodeReplyLineTests)
git apply -R docs/verification/ZCodeImageEscape_revert.patch
git status --short
```

#183 的原版會有 10 項測試失敗。若只比對複審前版本，在同一份乾淨測試工作區執行下列指令，預期 7 項失敗。兩次恢復後都應回到 16 項通過。

```sh
src=macos/Sources/AIROOMCore/ZCodeReplyLine.swift
git diff 9139643 8c83f96 -- "$src" | git apply
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter ZCodeReplyLineTests)
git diff 9139643 8c83f96 -- "$src" | git apply -R
git status --short
```

## 額外離線重播

用 #176 留存的八張合成 PNG 回應，僅把八個圖片媒體類型的分隔斜線改為 JSON 跳脫寫法。兩份回應含換行分別為 32,053,525 和 32,053,533 位元組，每次讀取 4 KiB。舊版讀取第二份時誤報單筆訊息過大。修正後兩份輸出同為 7,940 位元組，逐位元組相同，文字及八份 SHA-256 摘要都在。這只驗證接收端，沒有證據顯示目前的 ZCode 一定會產生跳脫寫法。

複審時同一份資料再加入跳脫鍵名、Tab 和 Unicode 跳脫標頭，含換行為 32,053,717 位元組。保留原有 JSON 排版後，輸出為 8,052 位元組。解析後與原始回應略過圖片的結果相等，八份摘要及文字都在。

## 設計檢查

`ZCodeReplyLine` 負責跨段讀取、保留原始 JSON 和限制容量。私有的 `ASCIIJSONToken` 只解讀可能匹配的短鍵或標頭，無需額外解碼整張圖片。完整 JSON 仍由既有通訊程序解析。本次沒有更動模型輸入、登入、附件儲存、共用介面或 UI 相依。全套及本機錄影結果見根目錄 `TODO.md`。
