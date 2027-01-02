# #535 重跑方式

從這份驗收資料夾開啟終端機。先核對 [候選檔案](inputs.tsv) 中的 11 份檔案。重播只用私人測試資料與新建副本。不要在日常工作的原始碼目錄內插入中斷點。所有原始碼操作都針對本地檔案，不推送或更新遠端。

## macOS

在包含本頁與 [probe](probe) 的路徑執行。若驗收資料夾放在倉庫外，請把 `repo` 改成實際的原始碼路徑。

```sh
probe="$PWD/probe"
repo="$(git rev-parse --show-toplevel)"
out="$(mktemp -d "${TMPDIR%/}/original535.XXXXXXXX")"
cd "$repo"
swift test -j 2 --scratch-path "$out/build" --disable-automatic-resolution --filter 'OriginalRetentionTests|InterruptedPreparationTests|ProjectWriteRecoveryTests|DeskWorkspaceTests|DeskLockedSnapshotTests|DeskUndoCleanupTests|WorkspaceReceiptTypeTests|WorkspaceTypeChangeTests|ArchitectureBudgetTests'
python3 -Bu "$probe/reverse535.py" "$out/reverse"
git diff --check
```

首項應有 150 項 Core 與 9 項架構測試通過。反向腳本把 AIROOMFiles 套件和完全相同的 OriginalRetentionTests 複製到新資料夾，先跑 4 項對照，再對 [反向清單](reverse.tsv) 中的 10 項 macOS 變化各移除一條檢查、編譯、執行指定測試、逐位元還原來源、重編並重跑。移除後只有指定案例應失敗，還原後應通過。最後再跑 4 項對照。記錄保存在 `$out/reverse/mutations.json` 和同層日誌，暫時的套件副本會自動移除。若沒有本機套件快取，須先備妥 Package.resolved 的兩個版本。

## Windows 11 x64

以下以受測配置示範。兩個不同的 NTFS 磁碟為 C 和 E，Swift 6.4.4 x64、Visual Studio 2022 工具鏈與 Python 3.12 已可使用。建置與重播均在同一個 Windows Job 內限制四個實體核心。範例使用新開的 PowerShell 工作階段，CPU 0–7 的同核心配對要與實測相同。移至其他機器時先對照 `probe/cpu-31-map.py` 的實際拓樸。不同配對不能直接套用這份遮罩。

### 建立一次性副本

在含有待測提交的本機倉庫執行，預設選取 HEAD。工作階段先切到這份驗收資料的目錄。

```powershell
$ErrorActionPreference = 'Stop'
$proof = (Get-Location).Path
$repo = (git rev-parse --show-toplevel)
$tag = 'o535-' + [guid]::NewGuid().ToString('N').Substring(0,8)
$lab = Join-Path 'E:\' $tag
$other = Join-Path $env:LOCALAPPDATA "Temp\$tag"
if ($other -notlike 'C:\*' -or (Test-Path $other) -or (Test-Path $lab)) { throw 'Choose new folders on two volumes' }
foreach ($letter in 'C','E') {
    if ((Get-Volume -DriveLetter $letter).FileSystem -ne 'NTFS') { throw 'Expected NTFS' }
}
$proc = Get-Process -Id $PID
$proc.ProcessorAffinity = [intptr]255
$proc.Refresh()
if ($proc.ProcessorAffinity.ToInt64() -ne 255) { throw 'CPU mask' }
$env:NUMBER_OF_PROCESSORS = '4'
$env:SWIFTPM_MAX_CONCURRENT_OPERATIONS = '2'
$env:CL_MPCount = '2'
$env:OMP_NUM_THREADS = '2'
$env:AIROOM_LIVE_CLI = '0'
$env:AIROOM_LIVE_VTS = '0'
New-Item -ItemType Directory -Path $lab,$other | Out-Null
$src = Join-Path $lab 'src'
New-Item -ItemType Directory -Path $src | Out-Null
[IO.File]::WriteAllText((Join-Path $lab '535-review.txt'),$lab)
Copy-Item -Path "$proof\probe\*" -Destination $lab
git -C $repo archive --format=tar --output="$lab\input.tar" HEAD
if ($LASTEXITCODE -ne 0) { throw 'Cannot export HEAD' }
tar.exe -xf "$lab\input.tar" -C $src
if ($LASTEXITCODE -ne 0) { throw 'Cannot unpack candidate' }
$env:TEMP = $other
$env:TMP = $other
Set-Location -LiteralPath $src
function Confirm-OriginalCandidate {
    foreach ($row in (Import-Csv -Delimiter "`t" -LiteralPath "$proof\inputs.tsv")) {
        if ((Get-FileHash -LiteralPath $row.path).Hash -ne $row.sha256) { throw $row.path }
    }
}
Confirm-OriginalCandidate
```

`normal31.py` 會複查配對、設定 Job 限制、移除測試程序本身的備份與還原特權，最後抽查子程序的處理器遮罩。設定只影響此次測試工作階段及其子程序。主機識別已從交付版移除，改驗證一次性目錄標記和沒有 .git 的匯出副本。執行前請核對副本名稱和目的磁碟。

### 聚焦測試、程序重播、逐案反向

實測的外部套件已先從本機快取放在私人建置目錄。若另有離線套件來源，先將該份 SwiftPM 的 Git 來源導向本機指定版本。確認鎖定的套件版本為 swift-asn1 1.8.1、swift-crypto 5.4.0，完整修訂值以 Package.resolved 為準。下列第一項只解析該鎖定檔。

```powershell
python -Bu ..\normal31.py swift package -j 2 --scratch-path ..\b2 --disable-automatic-resolution resolve
if ($LASTEXITCODE -ne 0) { throw 'Pinned package preparation failed' }
foreach ($mode in 'focus','replay','native') {
    $logName = "$lab\$mode-job.log"
    python -Bu ..\normal31.py python -Bu ..\windows535.py --mode $mode --scratch ..\b2 --logs "..\$mode" --other "$other" *> $logName
    $result = $LASTEXITCODE
    Confirm-OriginalCandidate
    Get-Content -LiteralPath $logName -Tail 12
    if ($result -ne 0) { throw "See $logName" }
}
```

- `focus` 用 SwiftPM 的 `-j 2` 跑 [Windows 案例](windows.tsv)。主組 182 項用 C 槽 TEMP，另 7 項 WindowsFileTreeTests 在 E 槽的臨時目錄執行。測試程式與 C 槽 TEMP 分卷，才能驗到跨磁碟刪除。雲端標籤在受測機器的 C 槽會回 Win32 363。
- `replay` 在私人副本中暫加 [測試入口](probe/DeskCrashProbe535.swift) 和限於第二項編輯的中斷點，暫時同步副本內 Package.resolved 的 originHash，編譯 Probe535。請查看 `replay/replay.json` 和 `replay/replay/<案例>/` 的程序輸出。預期 [14 個案例](replay.tsv) 各自有寫入中止碼 83、重開回傳 0、兩個目標還原、四個相似檔案未動、零個額外名稱。占用或替身案例第一次重開應報保留位置與保留紀錄，解除後再試通過。
- `native` 在同一份私人原始碼副本中建立只給驗證用的條件，每次在新程序指定一個 `QA535_TEST_REMOVAL` 值，執行 [反向清單](reverse.tsv) 指定的 XCTest。每個負例必須只有指定的測試失敗。下一個新程序移除該變數，重跑同一項必須通過。詳細記錄在 `native/mutations.json`、`*-removed.log`、`*-restored.log`。最後撤回所有暫時條件、逐位元比對原始檔、重新編譯並重跑 18 項收據及 Windows 原件測試。
- 每個目錄只用一次。若只重跑一個階段，指定全新的 `--logs` 目錄。不要同時在同一個 `src` 或 scratch 執行其他測試。

### 還原與重跑失敗的案例

測試腳本在結束時檢查每個暫改檔是否仍為測試寫入的內容，確認後還原原始位元組。回到 `src` 再執行 `Confirm-OriginalCandidate`。若中途終止了控制程序或比對失敗，保留舊目錄供分析。從同一個提交建立全新的副本與 scratch，核對清單後重新執行。這能避免以未還原的測試條件驗收。

要獨立確認單一原件案例，從乾淨的 Windows 私人副本執行以下指令。其他案例可依 [清單](windows.tsv) 將最後一個點換成斜線當篩選器。

```powershell
python -Bu ..\normal31.py swift test -j 2 --disable-automatic-resolution --scratch-path ..\b2 --filter 'WindowsOriginalRecoveryTests/testExchangePreservesCustomRulesStreamsDatesAndLookalikes'
```

這組操作只用合成檔案。結束後保存需要的日誌，關閉新開的 PowerShell。回收本次新建資料夾時只處理本次的 `$lab` 與 `$other`，保留工作中的倉庫與使用者資料。
