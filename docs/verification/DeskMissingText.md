# macOS 工位讀不到本輪文字檔時仍會送出並留下附件紀錄

比較基準 `6138297` 與修正 `aa10879`。在實際工位儲存流程使用合成附件和模擬 CLI，無須登入或啟動模型。

## 行為與實測

- 只有一份遺失的文字附件時，提示含檔名，輸入欄、儲存的草稿與附件都保留。沒有新增訊息、忙碌狀態或 CLI 請求。
- 沒有訊息文字、附上一份可讀檔和一份遺失檔時，英文提示只指出遺失檔名。移除它再送只產生一次請求，包含可讀檔案的文字。
- 修正前上述 2 項都失敗，修正後相關 106 項通過。全套 871 項中 854 通過，17 項需連線或外部程式的測試跳過，0 失敗。原 869 項逐一比對相同。補丁雙向套用後，與兩版原始檔逐位元組相符。
- AI Room 控制 OBS 33.0.3 完成本機錄影，5.184 秒、1920 × 1080、H.264 310 幀、有 AAC 音訊，字幕與停止檢查通過。退出回報 `-128`，另查已還原原有設定及場景，沒有留下 OBS 程序或測試連接埠監聽。
- 自審確認判斷在工作副本、對話和 CLI 預約前完成。沿用執行器能力檢查、現有儲存及訊息回報介面。未修改開檔權限、存檔格式、圓桌或生圖。

## 重跑與反向驗證

在 Mac 的專案根目錄執行下列測試。

```sh
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests|DeskEngineTests|AttachmentImporterTests|AttachHintTests|CodexPDF|ZCodeAttachment|RoundtableAttachment|MemberRoster|ArchitectureBudget|MemberDeskTests|Roundtable|ImageGeneration|LoungeAutomationStoreTests')
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

[反向補丁](DeskMissingText_revert.patch) 只還原這項修正的程式碼，保留測試。後續字數修正會改到同一段程式，請使用有完整歷史的工作區。下列指令取出首次加入補丁的版本，在獨立目錄執行，第一次預期失敗，套回後應全過。

```sh
check=$(mktemp -d)
snapshot=$(git log -1 --diff-filter=A --format=%H -- docs/verification/DeskMissingText_revert.patch)
git archive "$snapshot" -- macos docs/verification/DeskMissingText_revert.patch | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  patch=docs/verification/DeskMissingText_revert.patch
  git apply --check "$patch" && git apply "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests.testMissingText|DeskStoreTests.testUnreadableText')
  git apply -R "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests.testMissingText|DeskStoreTests.testUnreadableText')
)
```
