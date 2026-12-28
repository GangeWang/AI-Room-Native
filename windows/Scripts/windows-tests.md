# Windows x64 離線驗收

在儲存庫根目錄用 PowerShell 執行。先確認已有 Swift 6.4.4、Windows SDK 和 C++ 工具、.NET 10、Python 3、Git for Windows。測試會建置桌面版，並用合成資料啟動測試宿主。請給暫存目錄和建置目錄各自足夠的空間，宜使用 NTFS 和短路徑。

要做完整驗收，請把 Swift 建置目錄和系統暫存目錄放在兩個不同的本機磁碟機。暫存磁碟機需支援 8.3 短檔名。測試會在建置目錄旁建立跨磁碟機的測試資料，兩者同碟會讓 `testAWriteIsNotAcceptedOnTheOtherDrive` 略過，檢查器會報錯。只有一個磁碟機時，可以分項測試，完整結果請看具備兩個磁碟機的 Windows CI。

在已取得 `origin/main` 的儲存庫根目錄執行。以下使用一個新的建置資料夾，第一次會取得 SwiftPM 與 NuGet 相依套件。請輸入現有、可寫入、無目錄連接的短路徑，避免使用正式資料夾。

```powershell
$base = git merge-base HEAD origin/main
if ($LASTEXITCODE -or !$base) { throw '找不到 main 的共同基準。' }
$parent = Read-Host '請輸入與系統暫存目錄不同磁碟機的建置父目錄完整路徑'
if ($parent -notmatch '^[a-z]:[\\/]') { throw '請使用含磁碟機代號的完整路徑。' }
$parent = [IO.Path]::GetFullPath($parent)
$drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($parent))
if ($drive.Name -eq [IO.Path]::GetPathRoot([IO.Path]::GetTempPath()) -or
    $drive.DriveType -notin 'Fixed', 'Removable' -or !(Test-Path -LiteralPath $parent -PathType Container)) {
    throw '請選另一個本機磁碟機上已存在的建置父目錄。'
}
$work = Join-Path $parent "air-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
python -B -X utf8 -m unittest discover -s windows/Scripts -p 'test_checker.py' -v
if ($LASTEXITCODE) { throw 'Windows 測試檢查器未通過。' }
python -B -X utf8 windows/Scripts/test_windows.py --base $base --scratch "$work\b" --logs "$work\logs"
if ($LASTEXITCODE) { throw "請查看 $work\logs 的測試日誌。" }
```

在同一個 PowerShell 工作階段重用 `$work` 與 `$base`，將新結果寫到另一個資料夾。重新開啟 PowerShell 後，請先將 `$work` 設為先前產生的完整路徑，再重新取得 `$base`。執行前請確認 `$work\b` 已有 `checkouts/swift-crypto`、`checkouts/swift-asn1`，且 NuGet 快取齊全。

```powershell
$logs = Join-Path $work "logs-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
python -B -X utf8 windows/Scripts/test_windows.py --offline --base $base --scratch "$work\b" --logs $logs
if ($LASTEXITCODE) { throw "請查看 $logs 的測試日誌。" }
```

`--offline` 限定本機磁碟上的完整路徑。工作樹、建置目錄、套件原始碼、紀錄與 NuGet 快取的上層和目錄本身都要是一般資料夾。快取使用 `NUGET_PACKAGES`，未設定時使用 `$HOME\.nuget\packages`。網路磁碟、UNC、目錄連接、網址、檔案、混入第二個來源或 MSBuild 變數都會被拒絕。Git 限用檔案傳輸，NuGet 只從該快取還原。這些檢查適用於受信任的本機工具和相依套件，未在系統層封鎖網路。GitHub Actions 會另行取得工具及相依套件。所有模式都停用需要真人帳號或服務的測試。

選跑第一條 Python 單元測試只需要測試檢查器。整套驗收直接建置 `AIROOMDesktop.csproj` 和測試 `AIROOMClient.Tests.csproj`，不需要舊的 Windows C# 核心、舊版主程式、身體工具、測試專案或其建置腳本。舊版密碼匯出案例使用版本庫內的合成樣本。

## 判讀結果

- `graph.txt` 核對套件邊界。主套件、AIROOMFiles、AIROOMCrypto 各有 `-build.txt`、`-list.txt`、`-test.txt`。三者通過檢查後，`windows-results.tsv` 保留每個 Swift 案例的真實結果。
- 每個找到的 Swift 測試都應開始並結束一次。`windows-required.tsv` 固定保留第 12 階段主套件的 1,433 個完整測試名稱，其中 `B` 是原有 Windows 基準 1,169 項，`12` 是另外 264 項。清單依完整名稱排序，按 UTF-8 與 LF 核對 SHA-256，只記錄必要案例。新增測試由 Swift 自動列舉，不必另補清單。CI 在獨立 checkout 移除文件後執行，這份清單不依賴文件目錄。
- `windows-exceptions.tsv` 只允許列名案例出現指定情況。`1314` 指建立符號連結缺少 Windows 權限時的單一錯誤，`live` 指需要真實外部服務的略過。一般斷言失敗、程序崩潰、遺失案例與新增略過一律報錯。例外案例成功時仍顯示通過。
- 與 `--base` 指定的原提交逐行比對，名單只可縮短。首次加入檔案時以既定清單的 SHA-256 核對。CI 每次都與 PR 的基準或推送前的 main 比對，不沿用另一個基準的檢查結果。
- `desktop.txt` 記錄 x64 建置。`client.trx` 逐一核對原有 15 個完整測試名稱，包括兩個 `RealHostTests`。若同名報告已存在，本次另用 `client-識別碼.trx`。所有案例均須通過，新增測試也不能略過，總數要與報告一致。
- `windows-manifest.txt` 記錄 Windows 上的 `swift package dump-package`。一旦 Windows 有 `airoom-body`，就必須有 `RealBodyTests.cs`、與宿主同目錄的 `airoom-body.exe`，以及啟動參數和通訊這兩項 `RealBodyTests` 的通過紀錄。只有測試原始檔而缺少 Windows 目標時也會失敗。
- `pins.txt` 檢查套件鎖定檔。檢查失敗時可先讀 `unexpected.txt` 和對應原始日誌。
