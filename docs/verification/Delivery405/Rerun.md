# #405 重跑與證據

在同一版的乾淨工作樹，從根目錄執行 `shasum -a 256 -c docs/verification/Delivery405/inputs.sha256` 可核對本次候選的套件、工作流程和架構規格共 499 個輸入。基準為 `7055e76`。請使用獨立目錄重跑，不要將 [#404 產生器](../Delivery286/Rerun.md) 的臨時測試加到這一版，否則會和正式類別重複。

## macOS

在 `macos` 目錄執行。基準跑全量與獨立無畫面。候選用另一個目錄跑下列各組，六個獨立套件同樣在乾淨副本執行。測試清單的第一欄使用完整的類別與方法名。

```bash
set -euo pipefail
unset AIROOM_LIVE_VTS AIROOM_LIVE_CLI
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'SavedStateCompatibilityTests|LaunchSequenceTests|StopAllTests|CLIPlatformTests|WorkstationTests|CoreTests.CoreTests|ClaudeDesktopLayoutTests|OfficialCLIAccountChecksTests|WorkstationHostTests|ZCodeTests|DeepSeekHarnessTests|ArchitectureBudgetTests|SecurityTests|CLIExecutorRoutingTests|CLIOutputIntegrationTests|ExecutionAdapterTests|AccountQuotaTests|QuotaProcessTests|ZCodeResumeTests|CallEventTests|DeskReplayTests|DeliveryReplayTests|LiveShowEngineTests|WorkbenchHostBindingTests|AgentSessionTests|AgentSessionReplyTests'
cases="$(mktemp)"
swift test list --skip-build > "$cases"
bash Scripts/check-replay-cases.sh "$cases" AIROOMCoreTests
swift test --skip-build --filter 'AIROOMCoreTests\.DeliveryReplayTests/'
for suite in workspace media material execution; do
  bash "Scripts/test-$suite.sh"
done
swift test --package-path Packages/AIROOMFiles -j 4
swift test --package-path Packages/AIROOMCrypto -j 4
for mode in debug release; do
  bash Scripts/test-swiftpm-consumers.sh "$mode"
  bash Scripts/test-companions.sh "$mode"
done
python3 ../docs/verification/Execution285/companions.py debug release
```

[獨立腳本](../../../macos/Scripts/test-headless.sh) 複製三份歷史 JSON 到測試目標下的 Fixtures，保留 `#filePath` 的相對位置。SwiftPM 排除編譯該目錄，執行時仍會讀取。腳本檢查依賴圖、otool 連結和 HeadlessReplayTests 測試清單，再跑全組。

## Linux 和 Windows

兩台都從各自的臨時目錄執行。候選傳送 347 個共用檔案，包含 macos 下的 Package.swift、Package.resolved、Scripts、Packages、Tests 和 Sources，略過 AIROOMNativeTests 以及 Sources 下的 AIROOMNative、AIROOMApplePDF、AIROOMAppleStage、AIROOMAppleStorage、AIROOMBody、AIROOMCommand 和 AIROOMSpeech。基準少了新腳本與 DeliveryReplayTests.swift，共 345 份。解包前比對封包 SHA-256，反向驗證還原後再逐檔比對。兩台的 `Package.resolved` 都與原版相同。

Linux 從套件目錄執行。

```bash
python3 Scripts/check-core-graph.py
swift test -j 5
swift test list --skip-build > list.log
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift test --skip-build --filter 'AIROOMCoreTests\.DeskReplayTests/'
swift test --skip-build --filter 'AIROOMCoreTests\.DeliveryReplayTests/'
swift test --skip-build --filter 'AIROOMCoreTests\.WorkstationHostTests/'
swift build -j 5 -c release --target AIROOMCore
```

Windows 在 NTFS 上用 PowerShell，分開記錄每個命令的退出碼。全量仍有已知失敗，請保留未經篩選的結果。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test list --skip-build
swift test --skip-build --filter "DeliveryReplayTests"
swift test --skip-build --filter "DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|MemberRosterTests.testStateFromBeforeTheSplitStillReads"
```

### #395 的控制對照

Windows 基準和候選各在自己的目錄，用相同的 [AntigravityTests.swift](../../../macos/Tests/AIROOMCoreTests/AntigravityTests.swift#L81) 測預設參數和空附件陣列是否產生完全相同的位元組。候選使用反向復原後重建的版本。第一次直接啟動 runner 缺動態庫，另一次臨時腳本替換路徑時也誤改 SDKROOT，兩次都沒有測試結果，已排除。成功的重跑只在子程序環境補 Swift 6.4.3 內附的 XCTest、Testing 目錄。兩組各核對 30 次都執行一個指定案例，前後檔案 SHA-256 未變。各次結果見 [checks.txt](checks.txt)。

```powershell
$runner = '.build/out/Products/Debug-windows-x86_64/AIROOMCoreTests-test-runner.exe'
$lib = (Resolve-Path (Join-Path $env:SDKROOT '../../Library')).Path
$case = 'AIROOMCoreTests.AntigravityTests/testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace'
$oldPath = $env:PATH
try {
    $env:PATH = "$lib/XCTest-6.4.3/usr/bin64;$lib/Testing-6.4.3/usr/bin64;$oldPath"
    Get-FileHash -LiteralPath $runner
    1..30 | ForEach-Object { & $runner $case }
    Get-FileHash -LiteralPath $runner
} finally {
    $env:PATH = $oldPath
}
```

## 反向驗證

[reverse.tsv](reverse.tsv) 每列對應一次實際反向操作，含修改位置、原文和代換值、失敗方法、斷言原因和還原結果。多行代換中的 `\n` 表換行。一次只在獨立副本改一項。程式必須編譯成功，且指定 XCTest 真正失敗才算命中。每次回復原始位元組後重跑。

- Mac R1–R8、R7b、R7c 用 `swift test -j 4 --filter 'DeliveryReplayTests/方法名'`。R7 在第二次啟動前把臨時 state.aesgcm 換成損毀資料，第一份舊檔即拋錯，所以 R7b、R7c 分別只破壞後兩個版本。前後以 `swift test -j 4 --filter 'DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|ArchitectureBudgetTests'` 各驗 37 項。
- Linux L1 和 Windows W1 改外部 JSON，前後以 `swift test --skip-build --filter "DeliveryReplayTests.testRecordedDeskAndRecovery"` 跑同一執行檔。L2、W2 拿掉成功轉存後的清理，用 `swift test -j 5 --filter "DeliveryReplayTests.testThreeLegacyFilesOnTwoColdStarts"`，Windows 改為 `-j 8`。兩台還原後用同樣的平行度加 `--filter "DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|MemberRosterTests.testStateFromBeforeTheSplitStillReads"` 各驗 28 項。
- MG、LG、WG 各六項。分別取三台的 `swift test list --skip-build` 清單，按行正規化換行符號，每次只在一個完整方法名後附加 `Renamed`。在 Mac 用 `bash Scripts/check-replay-cases.sh 清單檔 AIROOMCoreTests` 應回報該名稱遺失並退出 1。每次換回完整清單都退出 0。這組是檢查腳本的反向驗證，沒有當成 18 次 XCTest。

## OBS 與未驗範圍

使用 [#404 的 OBS 步驟](../Delivery286/Rerun.md#obs) 和相同的 [LiveOBSRecordingCheck.swift](../Media285/LiveOBSRecordingCheck.swift)，從本次候選另建隔離套件。保留已開啟的正式 App，確認原先沒有 OBS、VTS 或佔用的測試埠。新開 OBS 33.0.3，使用本機 4467 埠、臨時密碼和既有 QA 場景與設定。執行 `swift build --build-tests -j 3` 和 `AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck`。核對影像、聲音與停錄後以 `ffmpeg -v error -xerror -nostdin -i "$movie" -map 0 -f null -` 完整解碼。錄影檔留本機，長度與雜湊見 checks.txt。

- Mac 17 個跳過為 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、實際 ZCode 4。Linux 沿用其中 Antigravity、工作樹沙箱、外部模型目錄和線上發行 9 個。Windows 多 67 項要求 /usr/bin/git，含指揮室引擎 34、交付 17、工作樹 16。該機已安裝 Git。無新增跳過。
- 沒有驗收正式安裝版全流程、真實登入與供應商回覆、正式鑰匙圈、VTS、公開直播、Windows .NET 宿主或 ReFS。Swift 6.3.3 和 GitHub 雲端執行環境未在本機重現。

## 逐案結果欄位

[cases.tsv](cases.tsv) 含 1,865 個不同名稱、30 組結果。按模組、類別和方法比對，未選取用短橫線，skipped 是 XCTest 跳過。base 來自合併版，first 是第一次 Mac 定向，verified 是正式候選。rev/start、rev/restored、rev/last 是 Mac 反向前、第一輪還原、補測後還原。restoreone 是取消次數復原，restored 是轉存清理復原。obs/launch1 為隔離錄影，windows_issue 標示全量失敗的追蹤單。各組會重複選取相同測試，通過數不加總。
