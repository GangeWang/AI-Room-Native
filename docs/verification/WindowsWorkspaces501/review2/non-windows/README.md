# PR #504 二審修正後的 DeepSeek 提示檔反向驗證

2026-12-29，Codex 驗證子代理。Mac 和 Linux 各測八組，每組只改一個位置，確認正式測試在該位置被改壞後失敗、還原後通過。兩端共 48 次執行，其中 16 次為預期的失敗。這些次數不另加進全量測試。

| 環境 | 基準 | 改壞時命中 | 個別還原 | 全部還原後 |
| --- | --- | --- | --- | --- |
| macOS 27.3 arm64，Apple Swift 6.4 | 4/4 | 8/8 | 8/8 | 4/4 |
| Linux 7.3.9 x86_64，Swift 6.4.3 | 4/4 | 8/8 | 8/8 | 4/4 |

使用專案既有的 `DeepSeekHintTests` 和記憶體儲存替身。範圍是共用提示頁的儲存、查找、到期和衝突處理。此處不含 Windows 原生檔案存取、17 個實體目錄、真模型或帳號讀取。DH11 在此用跨平台的 400 筆測試最後一條斷言檢查不同 `scope`。Windows 另有不同成員的整合案例。

## 測試內容

| 變異 | 刻意改動與目標 |
| --- | --- |
| [DH04](patches/DH04.patch) | 把總容量降至 256 筆。400 筆不同會話應全部保存，重開讀取者應取得原位置。 |
| [DH05](patches/DH05.patch) | 保留期延至 31 天。第 30 天仍未更新的提示應已過期，前一天更新的那一筆要保留。 |
| [DH06](patches/DH06.patch) | 前頁有空位時不再搜尋後頁。第 17 筆仍有效，即使前頁到期後釋出位置也要找到它。 |
| [DH07](patches/DH07.patch) | 拿掉同日免重寫。400 筆同日逐一讀回及再次儲存，寫入總數應維持 400。 |
| [DH08](patches/DH08.patch) | 拿掉頁面重編碼後的逐位元組核對。即使只在尾端多一個空白也要拒絕改寫。 |
| [DH09](patches/DH09.patch) | 吞掉存檔錯誤。存檔前另一個寫入者已替換頁面，呼叫端必須收到衝突。 |
| [DH10](patches/DH10.patch) | 全滿時仍回傳新位置。1,024 筆都還有效，第 1,025 筆應拒絕。 |
| [DH11](patches/DH11.patch) | 省略使用範圍比對。變更範圍後不應再拿到原本的備用位置。 |

[逐項執行結果與日誌 SHA-256](unix-results.tsv) · [變異前後 SHA-256、失敗原因及錯誤片段](unix-variants.tsv)

## 重跑

在獨立複製的原始碼根目錄執行。先把 `EVIDENCE` 設成這份 README 所在資料夾的絕對路徑。將即時模型及 VTS 測試停用，執行四項基準。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test --disable-automatic-resolution -j 3 --filter 'DeepSeekHintTests/'
```

每次只套一份補丁。下例使用 DH05。其他組按變異表的 `xctest` 欄選取方法名稱，以最後的 `$` 確保選中正確測試。

```bash
git apply --check "$EVIDENCE/patches/DH05.patch"
git apply "$EVIDENCE/patches/DH05.patch"
swift test --disable-automatic-resolution -j 3 --filter 'testExpiredRowsAreReclaimedWithoutLosingAYoungerOverflowPage$'
git apply -R "$EVIDENCE/patches/DH05.patch"
swift test --disable-automatic-resolution -j 3 --filter 'testExpiredRowsAreReclaimedWithoutLosingAYoungerOverflowPage$'
```

第三行預期退出碼 1，執行後仍要反套。每次變異僅接受命中指定的一項測試、失敗原因吻合且還原重測通過。編譯失敗、跳過及零命中均不計入。本次在隔離目錄以原始碼原文替換，另在獨立目錄逐一驗證補丁能正反套用且雜湊一致。

## 輸入比對

兩端在測試前後逐一核對 1,988 份檔案。清單 SHA-256 為 `3f660a4a79f947fd807b91527b4914d01f09362af2a87d85c6d1543aafa3980f`。其中 99 份變更檔的清單 SHA-256 為 `92803d9923193ba7086ac9a8bd882da680d2be9259a5f79b2442b57f1fc389ed`。
