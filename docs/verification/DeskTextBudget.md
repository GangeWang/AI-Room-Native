# macOS 工位文字附件用完字數後會無聲略過後續整份檔案

比較基準 `d79a67b` 與修正 `c5bc16a`。在實際工位儲存流程使用合成附件和模擬 CLI，無須登入或啟動模型。

## 行為與實測

- 採用方案 A。第一份有 20,000 字且另有兩份短文字檔時，工位提示兩個放不下的檔名。保留輸入欄、存檔與附件，不新增對話或模型請求。移除第一份後重送一次，其餘兩份都會內嵌。
- 原規則在剩餘字數不超過 200 時會跳過下一整份。第一份 19,800 字、第二份 201 字，工位停止送出並顯示英文提示。第一份 19,799 字時，兩份合計 20,000 字，完整送出。第一份用中文，按字數計算。
- 單一 20,003 字檔案仍內嵌前 20,000 字和「已截斷 3 字」。工位只攔下整份會被略過的情況。
- 原有 `AttachmentPolicy.inline` 對外介面及結果不變。內部 `inlineResult` 在同一次處理回傳實際內嵌文字及略過的檔名，是否阻擋由工位決定。實測共用的 `AttachmentPreparation.prepare` 結果維持不變，圓桌和生圖未改流程。
- 修正前 4 項中有 2 項失敗。修正後相關 110 項全過。全套 875 項中 858 通過、17 項需外部程式或連線的測試跳過、0 失敗。原 871 項逐一比對結果相同。反向補丁雙向套用後，與兩版原始檔逐位元組相符。
- 由 AI Room 控制 OBS 33.0.3 完成本機錄影，5.184 秒、1920 × 1080、H.264 310 幀、有 AAC 音訊，字幕與停止檢查通過。退出回報 `-128`，另查原設定與場景已還原，無 OBS 程序或測試連接埠監聽。

## 重跑與反向驗證

在 Mac 的專案根目錄執行下列測試。

```sh
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests|DeskEngineTests|AttachmentImporterTests|AttachHintTests|CodexPDF|ZCodeAttachment|RoundtableAttachment|MemberRoster|ArchitectureBudget|MemberDeskTests|Roundtable|ImageGeneration|LoungeAutomationStoreTests')
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

[反向補丁](DeskTextBudget_revert.patch) 只還原這項修正的程式碼，保留測試。請使用有完整歷史的工作區。下列指令取出首次加入補丁的版本，在獨立目錄執行，第一次預期失敗，套回後應全過。

```sh
check=$(mktemp -d)
snapshot=$(git log -1 --diff-filter=A --format=%H -- docs/verification/DeskTextBudget_revert.patch)
git archive "$snapshot" -- macos docs/verification/DeskTextBudget_revert.patch | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  patch=docs/verification/DeskTextBudget_revert.patch
  git apply --check "$patch" && git apply "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests.testTextBudget')
  git apply -R "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'DeskStoreTests.testTextBudget')
)
```
