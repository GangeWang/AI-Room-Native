# macOS 工位小型文字附件誤擋修正

比較基準 `50db7e3` 與修正 `dac42f0`。在實際工位儲存流程使用合成附件和模擬 CLI，無須登入或啟動模型。

## 行為與實測

- 依 Claude 在 `2a1fecc` 提到的情況，先附 19,850 字再附 50 字。原版拒絕送出，修正後一筆請求包含完整兩份文字，對話紀錄與附件一致。
- 第一份 19,800 字，第二份由 199 個組合字元構成，第三份 1 字。工位依序計數，剛好 20,000 字都可送出。
- 第一份 19,850 字，第二份 149 字，第三份 2 字。只列出放不下的第三份，提示可以縮短前面的檔案。沒有新增訊息或呼叫 CLI，草稿和三份附件都保留。
- 既有測試涵蓋剩 200 字放不下 201 字、剩 201 字剛好可放、額度用完與單檔截斷。這些行為不變。工位透過內部參數啟用最後 1 至 200 字完整收檔的規則，字數仍由 `AttachmentPolicy` 計算。未修改公開介面、儲存格式或外部相依。用共用的 `AttachmentPreparation.prepare` 驗證原先圓桌和生圖所用的結果未變。
- 新測試修正前 3 項失敗，修正後相關 113 項全過。全套 878 項，861 通過、17 跳過、0 失敗。以和 #189 的 macOS 目錄相同的 `8814397` 測試紀錄逐項比對，原 875 項結果一致。另以獨立 Swift 程式比對剩餘 0 至 201 字的 4,806 組輸入，涵蓋英文、中文、組合字元，共用介面輸出與 #189 相同。
- 由 AI Room 控制 OBS 33.0.3 本機錄影 5.184 秒，1920 × 1080，H.264 309 幀及 AAC 音訊，字幕和停止檢查通過。退出時回報 `-128`，另查確認原設定和場景已還原，沒有殘留程序或測試監聽。沒有操作正式版畫面或使用真實模型帳號。

## 重跑與反向驗證

在 Mac 的專案根目錄執行下列測試。

```sh
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests|DeskEngineTests|AttachmentImporterTests|AttachHintTests|CodexPDF|ZCodeAttachment|RoundtableAttachment|MemberRoster|ArchitectureBudget|MemberDeskTests|Roundtable|ImageGeneration|LoungeAutomationStoreTests')
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

[反向補丁](DeskSmallText_revert.patch) 只還原這項修正的程式碼，保留測試。請使用有完整歷史的工作區。下列指令取出首次加入補丁的版本，在獨立目錄執行，第一次預期失敗，套回後應全過。

```sh
check=$(mktemp -d)
snapshot=$(git log -1 --diff-filter=A --format=%H -- docs/verification/DeskSmallText_revert.patch)
git archive "$snapshot" -- macos docs/verification/DeskSmallText_revert.patch | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  patch=docs/verification/DeskSmallText_revert.patch
  git apply --check "$patch" && git apply "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests.testTextBudgetSmall')
  git apply -R "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests.testTextBudgetSmall')
)
```
