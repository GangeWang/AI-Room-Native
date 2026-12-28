# Windows 桌面版 x64 封裝與切換演練

若已完成 [Windows 快速建置](../../README.md#使用共用-swift-核心的-windows-x64-候選版)，直接跳到[核對 ZIP](#核對-zip-解壓後的程式)。第一次使用請先準備下列路徑，再選擇[建置新包](#建置新包)或[離線驗收現有包](#離線驗收現有包)。

## 準備路徑

使用 Windows x64 PowerShell 7.5 以上。若目前目錄不在儲存庫根目錄，請依提示輸入含 `Package.swift` 和 `windows` 的根目錄路徑，可用完整或相對路徑。含空白或中文也請直接輸入，不加引號。全程保留同一個 PowerShell 工作階段，任一步失敗就先停下。

~~~powershell
$repo = $PWD.ProviderPath
$entry = 'windows/Scripts/New-DesktopPackage.ps1'
if (!(Test-Path -LiteralPath (Join-Path $repo $entry) -PathType Leaf)) {
    $repo = (Get-Item -LiteralPath (Read-Host '儲存庫根目錄') -ErrorAction Stop).FullName
}
if (!(Test-Path -LiteralPath (Join-Path $repo 'Package.swift') -PathType Leaf)) { throw '找不到 Package.swift，請核對儲存庫根目錄。' }
$pack = (Get-Item -LiteralPath (Join-Path $repo $entry) -ErrorAction Stop).FullName
$scripts = Split-Path -Parent $pack
$build = [IO.Directory]::CreateTempSubdirectory('ar-').FullName
~~~

每輪會在本機暫存區新建一個目錄。儲存庫和建置區都宜用短的本機 NTFS 路徑。SwiftPM 會建立多層目錄，部分 Win32 工具在完整路徑達約 260 字元時會失敗。若暫存區太深或要換磁碟機，可將上一段最後一行換成以下命令，輸入可寫入、尚不存在的短路徑。每個工作樹各用一份，勿指定安裝或個人資料目錄。

~~~powershell
$build = (New-Item -ItemType Directory -Path (Read-Host '新建置目錄完整路徑') -ErrorAction Stop).FullName
~~~

## 建置新包

封裝前可以在儲存庫根目錄執行 `& ./windows/Scripts/Packaging/Test-BuildPaths.ps1`，以合成路徑和區段清單檢查防護。這個測試不會產生 ZIP。

封裝會檢查桌面程式本身的執行檔、組件、資源索引和兩份執行設定，以及三個 Swift 工具。若找到已知的原始碼、建置、輸出或使用者目錄前綴，或無法確認 Swift 工具沒有偵錯區段，就會在建立 ZIP 前停止。請使用乾淨的建置目錄重建，並核對編譯器的路徑對應與偵錯選項。這項檢查涵蓋 UTF-8 和 UTF-16LE 中的已知路徑，不保證能找出任意字串或廠商元件的內嵌資料。

檢查器找到目錄名稱時，若後面還有字母、數字、組合標記、底線、句點、連字號或一般空白，就視為名稱仍在延續。例如檢查 `E:\work\repo` 時，會擋下 `E:\work\repo;next`，並放行 `E:\work\repo-old\a`、`E:\work\repo2\a`、`E:\work\repo.pdb` 及 `E:\work\repo backup\a`。

這種比對有兩個限制。為了保留含空白的同層目錄，`root E:\work\repo built` 這類文字也會放行。檢查器只掃描解碼後的文字，沒有解析 .NET 組件的字串資料。若字串常值剛好等於目錄，下一筆字串的長度欄位可能被解讀成名稱的一部分。實測下一筆字串長度為 0 到 62 個字元時，63 種長度中有 52 種會漏掉這個目錄。

請先確認[建置環境](#建置環境)。此步驟可能需要連網。只驗現有 ZIP 的人請跳到[離線驗收現有包](#離線驗收現有包)。

~~~powershell
$dist = Join-Path $build 'dist'
& $pack -ScratchPath (Join-Path $build 'b') -Destination $dist
~~~

成功時會列出 `AI-Room-Native-<版本>-windows-x64.zip` 和同名的 `.zip.sha256` 摘要檔，旁邊有可直接驗證的 AIROOM 目錄。檔名沿用 [Windows 發版規則](../../../docs/RELEASING.md)，版本取自儲存庫根目錄的 `VERSION`。要留存時請將 ZIP 與摘要檔一起另存。失敗時保留工作檔方便除錯。此步驟不會建立標籤或發布版本。成功後直接[核對 ZIP](#核對-zip-解壓後的程式)。

資料擁有者請先看[切換與退回](Cutover.zh-Hant.md)。同一份說明會放在 ZIP 內的 AIROOM.exe 旁。

## 建置環境

- Windows x64，Swift 6.4.4、.NET SDK 10、Visual Studio 2022 C++ x64 建置工具及 Windows SDK。PowerShell 要找得到 `swift`、`swiftCore.dll`、`llvm-readobj`、`dotnet` 和 `git`。本版 [Windows CI](../../../.github/workflows/windows.yml) 使用 windows-2022 與 .NET SDK 10.0.405。
- 自訂環境可用 `-SwiftRuntime` 指向相符的 `Runtimes/版本/usr/bin`，以 `-VCRuntime` 指向 VS 的 `x64/Microsoft.VC143.CRT` 目錄。請用完整路徑。`-Jobs` 控制 Swift 平行工作數，預設 6，接受 1 到 128。
- 新建置目錄可能需要取得 SwiftPM 和 NuGet 相依套件。`Package.resolved` 固定版本，`-NuGetSource` 只指定 `dotnet publish` 使用的套件來源。封裝腳本沒有 `--offline` 選項。要在離線環境跑全量測試，請另依[離線驗收說明](../windows-tests.md)預備相依套件和快取。
- 只發佈 AIROOMDesktop。Windows 的 SwiftPM 必須同時列出 airoom-host、airoom-command、airoom-body 三個執行目標。缺少任何一個就停止，不會混入舊版身體工具。
- WinUI、.NET 和 VC 執行階段在主程式旁。三個 Swift 程式和實際相依的 Swift、Foundation、ICU、VC 執行階段在 host 目錄。建置腳本檢查 PE 架構，從匯入表遞迴收集 DLL，缺少相依檔就失敗。
- 封裝前會開啟隔離宿主、寫入合成設定、正常結束、重開核對，並檢查兩個工具無參數時只在 stderr 顯示用法。這一步不開視窗。封裝後會逐項核對 ZIP 內的路徑及摘要。這些檢查無法替代簽章或來源查證。

## 離線驗收現有包

使用與建置時同一提交的原始碼，完成[準備路徑](#準備路徑)後，指定只存放這一組本機 ZIP 和摘要檔的目錄。驗收現有包不需要 Swift 工具鏈或 .NET SDK。只使用來源可信的本機成品，摘要無法證明檔案來源。

~~~powershell
$dist = (Get-Item -LiteralPath (Read-Host 'ZIP 和摘要檔所在目錄') -ErrorAction Stop).FullName
~~~

## 核對 ZIP 解壓後的程式

先確認只有一包、檔名與摘要都符合，再解壓到新目錄核對 `package.json` 的版本。接著腳本會核對檔案清單、有無混入舊核心、只用 Windows 與 System32 的 PATH 能否啟動，以及實際載入的執行階段位置。預設會啟動隔離宿主與兩個工具，不開視窗。

~~~powershell
$version = (Get-Content -LiteralPath (Join-Path $repo 'VERSION') -Raw -ErrorAction Stop).Trim()
$packages = @(Get-ChildItem -LiteralPath $dist -Recurse -File -Filter 'AI-Room-Native-*-windows-x64.zip' -ErrorAction Stop)
if ($packages.Count -ne 1 -or $packages[0].Name -cne "AI-Room-Native-$version-windows-x64.zip") {
    throw '請確認本輪只有一個 Windows x64 候選包，且版本符合 VERSION。'
}
$zip = $packages[0]
$record = (Get-Content -LiteralPath ($zip.FullName + '.sha256') -Raw -ErrorAction Stop).Trim()
$hash = (Get-FileHash -LiteralPath $zip.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
if ($record -cne ($hash + '  ' + $zip.Name)) { throw 'ZIP 摘要或檔名不符，未解壓。' }
$copy = Join-Path $build ('qa-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
Expand-Archive -LiteralPath $zip.FullName -DestinationPath $copy -ErrorAction Stop
$app = Join-Path $copy 'AIROOM'
$manifest = Get-Content -LiteralPath (Join-Path $app 'package.json') -Raw -ErrorAction Stop |
    ConvertFrom-Json -AsHashtable -ErrorAction Stop
if ($manifest.version -isnot [string] -or $manifest.version -cne $version) { throw '封裝內的版本與 VERSION 不符，未啟動宿主。' }
$cases = Join-Path $build 'checks'
& (Join-Path $scripts 'Test-DesktopPackage.ps1') -Directory $app -ScratchPath $cases
~~~

看到 `PASS x64 package and Windows-only PATH` 後，如需檢查實際視窗，再執行下列命令。它短暫開啟新版，核對子程序與 DLL，正常關閉後檢查結束碼及 `app.log`。視窗與宿主使用隔離的 `--data`、`AIROOM_HOST_EXE`、使用者資料與暫存環境。請勿直接雙擊 `AIROOM.exe`，那會使用目前帳號的資料。

~~~powershell
& (Join-Path $scripts 'Test-DesktopPackage.ps1') -Directory $app -ScratchPath $cases -Window
~~~

## 以舊版資料格式演練

先完成上面的 ZIP 檢查。下列命令只取用儲存庫內的合成測資，驗證逐檔雜湊和獨立解密，不必安裝舊程式或啟動正式版。

~~~powershell
$migration = Join-Path $scripts 'Test-DesktopMigration.ps1'
$hostExe = Join-Path $app 'host/airoom-host.exe'
& $migration -HostPath $hostExe -ScratchPath $cases
~~~

若要再用舊核心回讀，請從[準備路徑](#準備路徑)起就使用可載入 .NET 10 程式庫的 PowerShell。以下命令將舊核心編譯到本輪獨立目錄，還原相依套件可能需要連網。已有保留的本機驗收 DLL 時，先執行第一行檢查環境，再把 `$old` 設成該 DLL 所在目錄的完整路徑，執行最後一行即可。已載入其他版本的舊核心時請先開新的 PowerShell 工作階段。

~~~powershell
if ([Environment]::Version.Major -lt 10) { throw '舊核心回讀需要使用 .NET 10 以上的 PowerShell。' }
$old = Join-Path $build 'legacy'
dotnet build (Join-Path $repo 'windows/AIROOMCore/AIROOMCore.csproj') -c Release -o $old
if ($LASTEXITCODE) { throw '無法建立驗收用的舊核心' }
& $migration -HostPath $hostExe -ScratchPath $cases -LegacyCore (Join-Path $old 'AIROOMCore.dll')
~~~

1. 每案新建 Windows 合成帳戶資料夾和測試金鑰，取用 main、0.3.0、PR #111 測資。只讀舊目錄，核對對話、成員、工作副本、附件、保留在舊版的備份、未轉換欄位與暫停排程。
2. 第四案在搬附件時終止該案的宿主。重開後必須拒絕使用半份資料。腳本將中斷樣本留在同次測試目錄，對同一目的地重新搬移。InterruptedMoveTests 另外用本機回收替身驗證真正的清理流程與順序。
3. 新版更名後不能再搬一次覆蓋新資料。回讀舊版時仍須看到舊稱呼、草稿、附件和原排程，且來源檔雜湊全數相同。每案在測試目錄產生 result.json。

真正切換只由擁有者操作。舊版須先完全關閉，保留兩份安裝與舊資料夾。若要退回，先退出新版並保留新版資料，再使用原來的舊程式和原資料。新版新增的內容無法自動帶回舊版。不要將新舊目錄彼此覆蓋，也不要同時啟用兩邊的自動工作。

## 維護與排除問題

- 只用空的輸出目錄。新版程式和 host 三個工具必須出自同一次建置，不能拿上次的 DLL 或身體工具填補失敗的步驟。保留上一版的完整安裝目錄與 ZIP，方便退回。
- 試用不應只指定 --data。舊資料位置仍由 APPDATA 和 LOCALAPPDATA 決定，驗收腳本會一起隔離並指定本次的 AIROOM_HOST_EXE。檢查正式啟動問題時，留意開發用環境是否還指向其他建置的宿主。
- C++ 的 VC 元件來自 Visual Studio 的 x64/Microsoft.VC143.CRT。主程式旁放該版本的可轉散發 CRT，Swift 程式旁按匯入表收集 MSVCP140、VCRUNTIME140、VCRUNTIME140_1 等相依項。GDI+、WinHTTP、WinMM、OLEAUT32 與 WinRT 的 API 集合由 Windows 提供。不要把 System32 的檔案搬進封裝。
- 更換工具鏈後，先用 llvm-readobj --coff-imports 查看三個程式與新增 DLL 的匯入表。只有確認是目標版本 Windows 內建元件，才調整 Runtime.ps1 的系統元件清單。其餘新增相依須查明來源、架構及授權。動態載入的功能還需實際測試，例如語音、PDF 轉頁與直播背景。
- 發佈驗證請保留版本、來源提交、SHA-256、隔離目錄的 result.json 和經遮蔽的異常紀錄。package.json 是逐檔清單，生成後不應在封裝內改檔。日誌、測試資料、金鑰與匯出檔不得放進發行包。

| 狀況 | 下一步 |
| --- | --- |
| 沒有 Windows 的某個執行目標 | 確認分支、Package.swift 的 Windows 產品清單與三個工具都已納入。 |
| 缺少 runtime DLL 或架構錯誤 | 核對 Swift 工具鏈與 Runtimes 版本、VC x64 位置及相依清單，修正後重建整包。 |
| 授權檔雜湊不符 | 比對來源版本及下載原文，審查差異後更新條款與 sources.json，勿只改摘要。 |
| 看到視窗但驗證失敗 | 查看驗收輸出的 Window profile 內 app/app.log，核對是否有核心重開、載入外部 DLL 或非正常退出。 |
| 搬移中斷或偵測到已有資料 | 依[切換與退回](Cutover.zh-Hant.md)處理，勿把自動化測試指向這些資料。 |

## 授權與驗證範圍

根目錄 LICENSE.md 是程式條款，素材另見 Assets/ARTWORK_NOTICE.txt。Licenses 含 SwiftPM 套件、NuGet / .NET 執行階段及 [上游授權對照](Notices/sources.json)。對照表保留下載來源和原始 SHA-256，並記錄封裝文字的摘要。相同條款共用一份檔案。文字統一使用 UTF-8、LF，去除行尾空白。VC++ 條款由 [Microsoft 官方文件](https://visualstudio.microsoft.com/license-terms/vs2022-cruntime/) 的段落轉為純文字。

這批來源以 Swift 6.4.4、ICU 76、VC143 和目前的 Swift Crypto 相依為基準。BoringSSL 另比對套件附的版本編號。網路函式庫的條款列出參照版本，沒有逐一證明編進執行階段的實際修訂。工具鏈或相依套件變動時請重查所有對應版本及[可轉散發元件](https://learn.microsoft.com/en-us/visualstudio/releases/2022/redistribution)。本流程僅建立本機候選版，不進行正式資料切換、簽章、遠端上傳或真實帳號驗收。
