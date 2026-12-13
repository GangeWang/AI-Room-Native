# macOS 工位切換執行器後的附件驗證

基準為 #185 合併點 `f0d0863`，修正為 `c95a564`。測試透過 `MemberRoster` 切換同一名成員的程式，用 `DeskStore` 加入、保存及送出合成附件。使用測試儲存區與 `FakeCLIRunner`，不需要模型帳號。這些測試核對送出的請求與本機紀錄，沒有操作正式版畫面或驗證線上模型解讀檔案。

## 重跑

從專案根目錄執行。第一行涵蓋工位、附件、成員與架構共 55 項，第二行跑全套。

```sh
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests|DeskEngineTests|AttachmentImporterTests|AttachHintTests|CodexPDF|ZCodeAttachment|RoundtableAttachment|MemberRoster|ArchitectureBudget')
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

| 情境 | 修正前 | 修正後 |
| --- | --- | --- |
| 加入圖片和文字檔、輸入訊息後切換至 DeepSeek | 草稿被清掉，對話記有未送出的圖片 | 中文提示，輸入欄和存檔保留完整草稿。移除圖片再送，只有一筆請求，含文字檔內容 |
| 只附 PDF 後切換至 DeepSeek | 仍建立一輪對話，沒有交付 PDF | 英文提示，沒有送出或建立紀錄。切回 Claude 後一筆請求帶原 PDF |
| 歷史有圖片和 PDF，這輪只送文字 | 正常送出 | 正常送出，不讀取或重送舊檔案，保留原紀錄 |

## 獨立重現

在乾淨的暫存副本使用[反向補丁](DeskDraftAttachments_revert.patch)，只撤回核心修正、保留新測試。下列指令建立暫存目錄，第一次預期上表前兩項失敗，套回修正後工位 6 項都應通過。

```sh
check=$(mktemp -d)
git archive HEAD -- macos docs/verification/DeskDraftAttachments_revert.patch | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  patch=docs/verification/DeskDraftAttachments_revert.patch
  git apply --check "$patch" && git apply "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter DeskStoreTests)
  git apply -R "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter DeskStoreTests)
)
```

## 本次結果

- 逐項比對 #185 原有的 866 項，849 通過、17 跳過，結果全部相同。新增 3 項通過，合計 852 通過、17 跳過、0 失敗。跳過的是 15 項模型或 CLI 實測、1 項線上版本檢查、1 項 VTube Studio 實測。
- 另以 AI Room 在隔離設定控制 OBS 33.0.3 本機錄影，收到字幕並完成停止與還原。基準 5.205 秒，修正後 5.184 秒，後者為 1920 × 1080 H.264 影像 308 幀及 AAC 音訊。兩次退出時均收到 `-128`，另查已無 OBS 程序與測試連接埠監聽。
- 自審確認 `DeskEngine.submit` 在建立工作副本、記錄訊息與預約 CLI 前拒絕不相容的本輪附件。沿用 `Executor.acceptsFiles`、既有訊息回報及布林回傳值。未新增協定、介面相依或變更存檔格式。Codex 不重送歷史 PDF、ZCode 只送本輪附件、既有工作階段不重送的規則不變。
- 另用暫存副本比對兩個文字檔情境，基準和修正後都會在檔案讀不到或先前附件用完字數時略過整份文字檔。已分項列入 TODO。
