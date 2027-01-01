# 保留後再修改同一批檔案

［作者驗證 Codex 2026-12-31 17:43 +08:00］在 macOS 27.3 arm64、Apple Swift 6.4 Debug 實測。初審版 `1f530630` 只通過對照組，加入兄弟任務容量處理後的修正版五組都通過。每組都由 `macos-v0.7.1`（`6a5ad472`）重新產生，修正版讀取本次提交前的工作樹。[逐案結果與日誌雜湊](kept-edits-071.tsv)

先讓前一項任務寫入 2 MiB 的 `prior.bin`。第二項任務新增 a、改 b、刪 c、新增 255 MiB 的 d。合入第四筆後強制結束測試程序，把該任務的 `write-back.json` 改成 `{`。重新開啟，選「保留目前內容」，只移出 `d.bin`。每次補充都讓成員重寫 d 為 `small`，其餘動作依下表執行。

| 補充後的成員操作 | 初審版 | 修正版的本輪副本及驗收後原專案 |
|---|---|---|
| a、b、c 不再動 | 正確 | a 為 `addition`，b 為 `after`，沒有 c |
| 刪除 a.txt | 仍有 a | 沒有 a |
| 還原 b.txt | 仍為 `after` | 回到 `before` |
| 放回 c.txt | 仍缺 c | 有 c，內容為 `remove` |
| 再改 a.txt | 一次續做後仍在執行階段，未到驗收 | 變成 `revised` |

修正版每組只按一次繼續，寫入請求與補充各一次。驗收之前原專案仍只有舊版 b、c。驗收前的本輪及驗收後的原專案都逐檔核對清單與內容，含前一項的 2 MiB。初審版前三個出錯的檔案在本輪與驗收後都錯，第四個卡住後未再按第二次。未用真實模型或桌面視窗。這是額外重播，不列入全量統計。

## 從倉庫根目錄重跑

需要保有 0.7.1 標籤和初審 commit。使用 [Python 驗證程式](kept_edits_071.py) 呼叫既有 [0.7.1 產生器](../replay_2b.py) 與 [Swift 驗收程式](KeptEdits071.swift)。本次修正版用 `--worktree`，提交後可省略此參數改讀 HEAD。初審版預期四個案例失敗，回傳 1。

```sh
script=docs/verification/ProjectLimitRecovery/first-review/kept_edits_071.py
python3 -B "$script" --worktree
python3 -B "$script" --previous
```
