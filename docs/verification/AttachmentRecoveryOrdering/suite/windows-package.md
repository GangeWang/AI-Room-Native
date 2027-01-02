# Windows 封裝與搬遷驗證

[封裝摘要](package.json) · [四組搬遷](migration.json) · [工作退出碼及子程序遮罩](cpu.tsv)

這是本機 QA 封裝，沒有發布或用來更換正式安裝。測試 ZIP 版本標示 0.7.1，130,424,436 位元組，解開 611 檔。SHA-256 為 `4FF679AB61F506A82CC42AD44A4AC3981690DF8C816A627B538DB888B9EEBE52`。

1. 在全新的 Windows 私有資料夾，以同一份候選執行 `windows/Scripts/Packaging/Test-BuildPaths.ps1`。以 `dotnet build windows/AIROOMDesktop/AIROOMDesktop.csproj -c Release -p:Platform=x64 -maxcpucount:4 -p:UseSharedCompilation=false -nodeReuse:false` 做 x64 Release 建置。此機全部程序另有四核心的 Job 上限。
2. PowerShell 7.7.0 用 `windows/Scripts/New-DesktopPackage.ps1`，指定現有隔離的 SwiftPM 建置目錄、新的目的地、Jobs 4 與本機 NuGet 快取。核對 ZIP 和旁邊的 SHA-256，解壓縮後再以 `Test-DesktopPackage.ps1` 核驗安裝結構、Host、資源與授權檔。沒有人工啟動 WinUI 視窗。
3. **額外封裝反向**。只在試驗副本把 BoringSSL 授權來源版號從 `d6467d08` 換成 `0226f304`，`Copy-DesktopNotices` 按預期指出與鎖版的 swift-crypto 不符。還原原始位元組後重跑成功，兩份 Swift 套件授權與原始相依檔案相符。這項額外檢查獨立於功能反向總數。
4. 在隔離位置以 Release 建置舊版 AIROOMCore，讓 `Test-DesktopMigration.ps1` 使用解壓縮後的 Host 與舊版程式庫。0.3.0、PR #111、目前格式及目前格式中斷重試共四案。四份原件都未改變，能用舊版讀回，也能驗證新版編輯。中斷案保留現有檔案，重試沒有覆寫。其他三案沒有製造中斷。
