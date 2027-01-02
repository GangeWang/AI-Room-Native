# #541 三平台附件鎖重播

這裡的三個檔案應放在同一目錄。使用 `replay.py`、`ArchiveProbe.swift` 和 `Package.swift.in`。以已包含 #541 的存放庫副本作為第一個參數，第二個參數是不存在的新目錄。需要 Python 3.10 以上、支援該候選的 Swift 工具鏈、專案原有的兩個共用套件，以及非 Mac 主機上已由主線設定的本機離線依賴。`swift-crypto` 5.4.0、`swift-asn1` 1.8.1 沿用專案的 `Package.resolved`。程式只接受本機 Git 來源。Windows 請使用既有的四實體核心配置、Job 遮罩 255 及短 ASCII 暫存路徑，所有並行工作共用同一組核心。

## Linux 或 Mac

```bash
# 從新的候選根目錄執行，qa 請用這次已建立的專用目錄
python3 -Bu "$tools/portable541/replay.py" "$PWD" "$qa/m541"
```

## Windows

下例的目前目錄是獨立候選根目錄，上一層放 `normal31.py` 及 `portable541`。先由主線核對實體核心對應，沿用相同主機、目錄與離線環境設定。

```powershell
$target = Join-Path (Split-Path -Parent $PWD.Path) "m541"
python -Bu ..\normal31.py python -Bu ..\portable541\replay.py . $target
```

入口先檢查 Job 的有效 CPU 上限，再檢查自己啟動的 Swift、主測試及持鎖程序是否加入受限 Job、遮罩是否一致。所有編譯限 `-j 2`。不要直接在未受限的 Windows 終端機啟動建置。

## 比對結果

- `inputs.json` 是獨立建置的原始碼與雜湊。使用 Core 的正式程式碼、正式 `MaterialTransaction` 和專案已有的假 CLI、測試保護器及測試匯出實作。這個重播只測排隊與互斥，不測登入與正式金鑰。建置及兩次執行分別記錄在 `build.log`、`app-2000.log` 和 `app-6700.log`。Windows 另有 `cpu.json`。
- `2000` 案先存入 `base`，讓另一個程序拿著同一目錄的鎖，再送出 `first`、含合成草稿的備份和匯出、最後的 `last`。主執行緒在 100 毫秒計時後應於 1 秒內回應。解鎖前沒有提早回報或寫入，放鎖後兩份副本皆為 `first`，主檔為 `last`，草稿仍在。`revisions` 應依序為 `base, first, first, last`，第二個 `first` 是包含草稿的備份。
- `6700` 案等到 6 秒以上應回報兩筆存檔、備份和匯出逾時，不能出現半份副本。放鎖後重新確認存檔才變成 `last`，`revisions` 只包含 `base, last`。這是正常有使用者的情況。意外斷線超時另外由 `HostSessionTests/testEOFWaitsForTheLastAcceptedDraftWhenTheArchiveIsBusy` 覆蓋。
- 兩案都應印出 `PASS` 且最後一行是 `ARCHIVE_ORDER_OK`。`owner-*.log` 可能為空，子程序離開狀態由入口檢查。每次重跑都用新的目錄。產生的測試資料不應提交。
