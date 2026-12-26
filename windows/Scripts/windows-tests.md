# Windows x64 離線驗收

在儲存庫根目錄用 PowerShell 執行。先確認已有 Swift 6.4.3、Windows SDK 和 C++ 工具、.NET 10、Python 3、Git for Windows。測試會建置桌面版，並用合成資料啟動測試宿主。請給暫存目錄和建置目錄各自足夠的空間，宜使用 NTFS 和短路徑。

```powershell
$base = git merge-base HEAD origin/main
$work = Join-Path $env:TEMP "air-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
python -B -X utf8 -m unittest discover -s windows/Scripts -p 'test_checker.py' -v
python -B -X utf8 windows/Scripts/test_windows.py --base $base --scratch "$work\b" --logs "$work\logs"
```

第一次建置需要取得 SwiftPM 與 NuGet 相依套件。若要完全從本機建置，請重用已有 `checkouts/swift-crypto` 和 `checkouts/swift-asn1` 的 `--scratch` 位置，確認使用者的 NuGet 快取也齊全，在第二條 Python 命令加上 `--offline`。每次用新的 `--logs` 資料夾，避免把前一次的紀錄當成本次結果。無論是否加上 `--offline`，模型與真人服務的選用測試都保持關閉。

## 判讀結果

- `graph.txt` 核對套件邊界。主套件、AIROOMFiles、AIROOMCrypto 各有 `-build.txt`、`-list.txt`、`-test.txt`。三者通過檢查後，`windows-results.tsv` 保留每個 Swift 案例的真實結果。
- 每個找到的 Swift 測試都應開始並結束一次，且保留 B 基準中可在 Windows 執行的案例。`windows-exceptions.tsv` 只允許列名案例出現指定情況。`1314` 指建立符號連結缺少 Windows 權限時的單一錯誤，`live` 指需要真實外部服務的略過。一般斷言失敗、程序崩潰、遺失案例與新增略過一律報錯。例外案例成功時仍顯示通過。
- 與 `--base` 指定的原提交逐行比對，名單只可縮短。首次加入檔案時以既定清單的 SHA-256 核對。CI 用 PR 的基準或推送前的 main。
- `desktop.txt` 記錄 x64 建置。`client.trx` 必須至少 15 項、全數通過並包含 `RealHostTests`。`pins.txt` 檢查套件鎖定檔。檢查失敗時可先讀 `unexpected.txt` 和對應原始日誌。
