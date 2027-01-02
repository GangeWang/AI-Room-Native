# Windows 實機中斷與重開

Windows 11 x64 26300，NTFS，Swift 6.4.4。離線使用 `Package.resolved` 的兩個固定版本。這份驗證由作者從 Mac 控制 Windows 主機，程式在 Windows 原生執行。未更動使用者的帳號、金鑰、工作目錄或系統設定。

## 結果

- [主線原版](ms1/trials-cases.tsv) · [前後摘要](ms1/trials-sha256.tsv)。基準 `62ccc07c`，24 次中斷和 5 組正常對照。重開兩次仍有 18 個寫入暫存目錄、12 個備份暫存檔。#533 之前的另一版本只在 Mac 和 Linux 做對照。
- [候選版](mf1/trials-cases.tsv) · [前後摘要](mf1/trials-sha256.tsv)。八個時點各中斷三次，保留每次寫入原本該到達的版本，第一次重開後 30 個可核對的暫存物和收據都回收，第二次不再更動。另五個正常對照。每個測試保護四個外觀相似的合成物件及連結指向的檔案。
- [第一次併行檢查](mf1/extra-cases.tsv) · [首次摘要](mf1/extra-sha256.tsv)。十案內容核對正確，但 `attachment`、`draft-published` 和 `initial-after` 記為 343 ms，低於 350 ms，這輪以失敗結束。先前一次傳送還含 Mac 的附加檔，解包前即停止，沒有計入。
- [重新計時](mf1/steady-cases.tsv) · [重測摘要](mf1/steady-sha256.tsv)。鎖定同一個 `probe-fixed.exe` 的 SHA-256 `3dcdbadaec55e293ed690a498b1af742c9b84bfa92cb2aaddc82c4cd5adc77c0`。測試驅動改用 `perf_counter_ns`，睡眠醒來重查是否已達 350 ms，再查讀取者是否仍在等待。十案為 351 至 352 ms。九案清完可證明的暫存物。收據未完成時三個物件全部保留。未更動產品、可執行檔或通過門檻。這項對照只排除了本次計時差異，不能證明所有排程都相同。
- [CPU 限制與日誌摘要](cpu.tsv)。`prooff1` 是含前三個計時失敗的首次候選，`fclock1` 是同一執行檔的十案複測，`proofl1` 是 #541 的兩程序持鎖，`proofs1` 是原版。

## 重跑

使用私人 QA 目錄，含 `src` 候選樹、`base` 原版樹、`deps` 兩份本機 Git checkout、[probe543](probe543) 內的檔案和短 ASCII 的暫存路徑。`src` 與 `base` 來源分別核對 [309 個](probe543/fixed.sha256)和 [306 個](probe543/62ccc07c.sha256) 檔案，請用 LF 原始位元組。實測使用只含這些檔案的封存，程式亦接受目錄。第一次只在授權 QA 主機啟動，下列命令須由已限制 CPU 的終端機執行，全部子程序共用同一個 Windows Job。本機 SMT 0–7 對應四個實體核心，程序與 Job 遮罩皆為 255。測試入口會檢查，不符合就停止。Swift 並行度為 2。其他拓撲不能直接套用這組遮罩。

```powershell
# 將預先核對的測試主機名設定成 QA543_WINDOWS_HOST，從 src 執行，使用全新的輸出目錄
python -Bu -X utf8 ..\probe543\windows543.py ..\base ..\run-base 62ccc07c --deps ..\deps
if ($LASTEXITCODE) { throw 'baseline failed' }
python -Bu -X utf8 ..\probe543\windows543.py . ..\run-fixed fixed --deps ..\deps
if ($LASTEXITCODE) { throw 'candidate failed' }
```

重跑用入口已將測試機名稱換為必要的 `QA543_WINDOWS_HOST`，收錄的 `extra543.py` 使用複測的計時迴圈。保留原有 Job 限制檢查。輸出 `trials` 與 `extra` 的 `cases.tsv` 和 `sha256.tsv`，每個輸出位置只能使用一次。重測時的 `steady` 是相同十個案例的另一份紀錄。
