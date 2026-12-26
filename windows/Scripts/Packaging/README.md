# Windows 桌面版 x64 封裝與切換演練

從儲存庫根目錄用 x64 PowerShell 7.5 以上執行。以下命令使用本機建置目錄，範例假設 E 槽可用。SwiftPM 請用短路徑，且每個工作樹各自一份。

~~~powershell
$build = 'E:\cx\b-w-package'
$dist = Join-Path $build 'dist'
& ./windows/Scripts/New-DesktopPackage.ps1 -ScratchPath "$build/release" -Destination $dist
~~~

成功時會列出 ZIP 和 SHA-256 的位置，旁邊有可直接驗證的 AIROOM 目錄。每輪輸出使用獨立目錄，避免蓋掉已驗過的版本。失敗時保留工作檔方便除錯，只有通過檢查才產生 ZIP 和摘要。舊版的 build.ps1 維持原用途。

## 建置環境

- Windows x64，Swift 6.4.3、.NET SDK 10、Visual Studio 2022 C++ x64 建置工具及 Windows SDK。PowerShell 要找得到 swift、swiftCore.dll、llvm-readobj 和 dotnet。建置前備妥 Package.resolved 和 .NET 專案指定的套件。
- 自訂環境可用 -SwiftRuntime 指向相符的 Runtimes/版本/usr/bin，以 -VCRuntime 指向 VS 的 x64/Microsoft.VC143.CRT 目錄。-NuGetSource 指定可用的套件來源。-Jobs 控制 Swift 平行工作數。
- 只發佈 AIROOMDesktop。Windows 的 SwiftPM 必須同時列出 airoom-host、airoom-command、airoom-body 三個執行目標。缺少任何一個就停止，不會混入舊版身體工具。
- WinUI、.NET 和 VC 執行階段在主程式旁。三個 Swift 程式和實際相依的 Swift、Foundation、ICU、VC 執行階段在 host 目錄。建置腳本檢查 PE 架構，從匯入表遞迴收集 DLL，缺少相依檔就失敗。
- 封裝前會開啟隔離宿主、寫入合成設定、正常結束、重開核對，並檢查兩個工具無參數時只在 stderr 顯示用法。這一步不開視窗。封裝後會逐項核對 ZIP 內的路徑及摘要。這些檢查無法替代簽章或來源查證。

## 核對 ZIP 解壓後的程式

選取本機剛完成的 ZIP，核對摘要並解壓到全新的位置。以下命令在本機檢查所有檔案、有無混入舊核心、只用 Windows 與 System32 的 PATH 能否啟動，以及實際載入的執行階段位置。

~~~powershell
$zip = Get-ChildItem -Path $dist -Recurse -Filter 'AIROOM-*-win-x64.zip' -File |
    Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
if (!$zip) { throw '找不到本機封裝' }
$record = Get-Content -LiteralPath ($zip.FullName + '.sha256') -Raw
if ((Get-FileHash -LiteralPath $zip.FullName).Hash -ne ($record -split '\s+')[0]) { throw '摘要不符' }
$copy = Join-Path $build ('qa-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
Expand-Archive -LiteralPath $zip.FullName -DestinationPath $copy
$app = Join-Path $copy 'AIROOM'
$cases = Join-Path $build 'checks'
& ./windows/Scripts/Test-DesktopPackage.ps1 -Directory $app -ScratchPath $cases
~~~

要檢查實際視窗時，執行下列命令。它短暫開啟新版，核對子程序與 DLL，正常關閉後檢查結束碼及 app.log。所有試用程序都指定自己的 --data、AIROOM_HOST_EXE、使用者資料與暫存環境，不啟動正式版。請勿改用預設資料夾。

~~~powershell
& ./windows/Scripts/Test-DesktopPackage.ps1 -Directory $app -ScratchPath $cases -Window
~~~

## 以舊版資料格式演練

先將舊的 AIROOMCore.dll 編譯到獨立位置。移除舊版之後，可用先前保留的本機驗收 DLL。這個選項要用可載入 .NET 10 程式庫的 PowerShell。未提供 -LegacyCore 時只有逐檔雜湊與獨立解密檢查，沒有舊核心回讀結果。

~~~powershell
$old = Join-Path $build 'legacy'
dotnet build windows/AIROOMCore/AIROOMCore.csproj -c Release -o $old
if ($LASTEXITCODE) { throw '無法建立驗收用的舊核心' }
& ./windows/Scripts/Test-DesktopMigration.ps1 -HostPath "$app/host/airoom-host.exe" -ScratchPath $cases -LegacyCore "$old/AIROOMCore.dll"
~~~

1. 每案新建 Windows 合成帳戶資料夾和測試金鑰，取用 main、0.3.0、PR #111 測資。只讀舊目錄，核對對話、成員、工作副本、附件、保留在舊版的備份、未轉換欄位與暫停排程。
2. 第四案在搬附件時終止該案的宿主。重開後必須拒絕使用半份資料。腳本將中斷樣本留在同次測試目錄，對同一目的地重新搬移。InterruptedMoveTests 另外用本機回收替身驗證真正的清理流程與順序。
3. 新版更名後不能再搬一次覆蓋新資料。回讀舊版時仍須看到舊稱呼、草稿、附件和原排程，且來源檔雜湊全數相同。每案在測試目錄產生 result.json。

真正切換只由擁有者操作。舊版須先完全關閉，保留兩份安裝與舊資料夾。若要退回，先退出新版並保留新版資料，再使用原來的舊程式和原資料。新版新增的內容無法自動帶回舊版。不要將新舊目錄彼此覆蓋，也不要同時啟用兩邊的自動工作。

## 授權與驗證範圍

根目錄 LICENSE.md 是程式條款，素材另見 Assets/ARTWORK_NOTICE.txt。Licenses 含 SwiftPM 套件、NuGet / .NET 執行階段及 [上游授權對照](Notices/sources.json)。對照表保留下載來源和原始 SHA-256，並記錄封裝文字的摘要。相同條款共用一份檔案。文字統一使用 UTF-8、LF，去除行尾空白。VC++ 條款由 [Microsoft 官方文件](https://visualstudio.microsoft.com/license-terms/vs2022-cruntime/) 的段落轉為純文字。

這批來源以 Swift 6.4.3、ICU 76、VC143 和目前的 Swift Crypto 相依為基準。BoringSSL 另比對套件附的版本編號。網路函式庫的條款列出參照版本，沒有逐一證明編進執行階段的實際修訂。工具鏈或相依套件變動時請重查所有對應版本及[可轉散發元件](https://learn.microsoft.com/en-us/visualstudio/releases/2022/redistribution)。本流程僅建立本機候選版，不進行正式資料切換、簽章、遠端上傳或真實帳號驗收。
