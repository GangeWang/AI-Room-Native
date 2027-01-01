# #536 複核 #530 的兩筆 Linux「最後一次 A 沒有合進去」

**兩例都在 Linux 實機重播通過。** 同一次執行並列舊、新兩種測試判斷，舊判斷重現第三輪審查的四處差異。兩次 A 都沿用原草稿。最後一次 A 成功合併，驗收後原專案的八個追蹤檔和本輪一致，兩份補充都由原任務 A 的合併收據涵蓋。這兩組沒有證據顯示 A 的修改遺失。

## 派工和收據

| 案例 | 實際派工 | 第一次按繼續 | 第二次按繼續及驗收 | XCTest |
| --- | --- | --- | --- | --- |
| 1-8，種子 531308 | A → B → A | A 超限暫停。B 完成一次，收據 0，沒有改這八檔 | A 續作，收據 2、涵蓋 2。B 維持完成 | 1 項通過，6.133 秒 |
| 2-3，種子 532303 | A → A，沒有 B | A 超限暫停，草稿已移除 `資料/p6.bin` | A 續作且保留該刪除，收據 2、涵蓋 2 | 1 項通過，14.71 秒 |

兩組都選退回 `withdraw`，且在中斷恢復前就有第一份補充。第一次若把 A 的提案整份合入，光稀疏檔就分別有 280、340 MiB，超過 256 MiB 上限。日誌記下容量提示，A 此時為 `failed`，補充 1 份、有錯誤、尚無合併收據。逐檔比對 A 派工前、下一次派工前與第一次合併結果，八檔全部維持原樣。1-8 的 B 仍可另寫自己的 `own.txt`，因此「未變」限於 A 的這次合入與探針追蹤的八檔。

**第二份補充由重播測試主動送入。** `R536TwoSeedTests.swift` 第 82–83 行預先加入 `smaller 530`。第 180–181 行在任務失敗、沒有尚未送出的補充且錯誤含「總容量」時，再呼叫一次 `supplementTask`，內容相同。兩份日誌依序記錄退回、超限暫停、`補充big`、繼續完成。兩次 A 的請求都有補充，B 的請求沒有。第二次繼續後及驗收前，`big` 都是 `done`，`supplements=receipt=covered=2`，沒有錯誤。兩案均未出現 `follow-` 任務。收據從磁碟直接讀取，沒有呼叫會接續寫回的查詢方法。

## 舊判斷為什麼會報錯

舊測試用「目錄 inode 加 Foundation 的 creationDate」識別副本，Linux 新判斷以 inode 識別，並在測試期間持有原目錄的檔案描述符，防止 inode 重用。兩組第一次 A 都是 `oldFresh=false`、`newFresh=false`。最後一次 A 都是 `sameAsInitialA=true`、`oldFresh=true`、`newFresh=false`，且八檔的起始內容完全等於前一次 A 留下的草稿。舊判斷因此清掉前次尚待合入的修改，只計入當次縮檔。探針記錄的是身分比較結果，沒有記錄原始時間值。

| 案例 | 舊測試最後預期 | 以 inode 判定續作的預期、實際本輪與驗收後原專案 |
| --- | --- | --- |
| 1-8 | `p1.bin` 不存在，`p7.bin=o6` | `p1.bin=A514`、`p7.bin=A376` |
| 2-3 | `p1.bin` 不存在，`資料/p6.bin` 是 100 MiB 的 E369 | `p1.bin=A361`、`資料/p6.bin` 已刪除 |

最終兩次比較的 `newDiff` 都為空，`owner.completed=true` 且 `owner.actual=owner.round`。檔案探針按測試資料的開頭標記、MiB 大小及存在與否核對，未做整檔逐位元組比對。這兩個種子無法取代「保留後 B 和 A 都改同檔」或 Windows NTFS 標記的專項驗證。

## 外層彙整器的修正

第一次執行時，1-8 的 Swift 測試已成功，回傳碼 0。外層 `seed-replay.py` 卻要求每一次比較的 `newDiff` 都為空，導致彙整在 1-8 停下，回傳碼 1。這個欄位比的是「實際結果」和「假設完整合入」的差異。第一次正當拒絕超限合入，1-8 應有六檔差異，2-3 應有四檔差異。

修正後分開驗證中途與最終結果。中途未合入時，核對相鄰派工看到的本輪與實際結果相同，最後一次才要求零差異、任務完成、收據涵蓋全部補充和原專案一致。第二次執行讀回同一份 31,229 bytes 的 1-8 日誌，再執行 2-3。兩個 Swift 程序各回傳 0，彙整器也回傳 0。沒有把讀回計為多跑一次，亦未改動原始結果。

## 重播條件與證據

Codex 於 2027-01-01 在 Linux x86_64、Swift 6.4.3 的隔離目錄執行。來源是以 `289b95be` 為基準、合入 #530、#533、#534 候選修正的本地驗證快照 `1685e8b0ddbab0d428d85135d337b65538b15cc7`。Linux 的 688 份輸入已逐一核對快照的 Git blob 與凍結清單，另核對三個測試探針的 SHA-256。這次以同一份程式同時計算兩種測試預期，未把舊版產品另跑一次。

在含 `R536TwoSeedTests.swift`、`R536DiskKit.swift`、`R530Hook.swift` 的隔離測試副本執行以下命令。每次 `ONLY` 選一組，舊摘要印出的 `12 組` 是迴圈範圍，實際只跑兩組。

```bash
AIROOM_536=isolated PART=1 ONLY=8 GROUPS_R530=12 SHOW=1 swift test --disable-automatic-resolution -j 3 --filter 'R536TwoSeedTests/testRandomOverlap$'
AIROOM_536=isolated PART=2 ONLY=3 GROUPS_R530=12 SHOW=1 swift test --disable-automatic-resolution -j 3 --filter 'R536TwoSeedTests/testRandomOverlap$'
```

* [派工、收據與比較事件](replay-events.tsv) 的 22 筆事件已逐筆比對 `seed18.json`、`seed23.json` 以及 `final-linux-seed18.log` 第 498–510 行、`final-linux-seed23.log` 第 15–23 行。補充與暫停提示在各自的第 511、24 行。表中 B 的 fresh 欄不適用於判斷 B 是否續作，探針只追蹤 A 的原始目錄。
* [逐檔前後對照](replay-files.tsv) 共 16 列。`∅` 表示不存在，`E369|100` 表示開頭為 E369 的 100 MiB 測試檔。兩案的首輪、二次 A 與最終實際結果均對上先前固定種子的推演。
* [原始證據指紋](replay-hashes.tsv) 列出來源清單、探針、命令、日誌、JSON、回傳碼與彙整器的 SHA-256。首次失敗的斷言保留於 `replay.runlog`，修正後的條件在 `seed-replay.py` 第 41–47 行，彙整成功見 `replay2.runlog`。
