# #306 重跑與判定

## 候選與環境

- Mac 為 macOS 27.3（26C62）arm64、Xcode 27.0（27A266a）、Swift 6.4。Linux x86_64 為 Swift 6.4.3、Git 2.56.1。Windows x86_64 使用 NTFS、Swift 6.4.3、Git 2.55.0.windows.3。
- 版本 0.6.0，`9620a0719304d0722d1ed82951821c65a5cad66e`。macos 樹 `c04b706a918fdde9712b9c23370ca6df36013031`，產品 Sources 樹 `5022f4cb62c9d26e488d43169e2c6c23eefd8723`。核對過 [499 筆輸入](../Delivery405/inputs.sha256)，與 #405 驗證版相同。已使用各自乾淨目錄重新執行。
- 正式測試和額外探測分開執行。探測僅在增加指定測試檔的目錄中執行，詳細結果見 [Probes.md](Probes.md)。

## Mac

在倉庫根目錄執行。第一個版本是 A 段合併點，第二個版本為 #406 的前一版。這兩版只跑 Mac 全量與無畫面。候選在不同目錄執行後續各組。

```bash
set -euo pipefail
repo="$PWD"
run="$(mktemp -d)"
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
for rev in 06b37de 7055e76 9620a07; do
  mkdir "$run/$rev"
  git archive "$rev" macos AGENTS.md .github | tar xf - -C "$run/$rev"
done
for rev in 06b37de 7055e76; do
  (cd "$run/$rev/macos" && swift test -j 5 && bash Scripts/test-headless.sh)
done
cd "$run/9620a07"
shasum -a 256 -c "$repo/docs/verification/Delivery405/inputs.sha256"
cd macos
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'SavedStateCompatibilityTests|LaunchSequenceTests|StopAllTests|CLIPlatformTests|WorkstationTests|CoreTests.CoreTests|ClaudeDesktopLayoutTests|OfficialCLIAccountChecksTests|WorkstationHostTests|ZCodeTests|DeepSeekHarnessTests|ArchitectureBudgetTests|SecurityTests|CLIExecutorRoutingTests|CLIOutputIntegrationTests|ExecutionAdapterTests|AccountQuotaTests|QuotaProcessTests|ZCodeResumeTests|CallEventTests|DeskReplayTests|DeliveryReplayTests|LiveShowEngineTests|WorkbenchHostBindingTests|AgentSessionTests|AgentSessionReplyTests'
for mode in debug release; do
  bash Scripts/test-swiftpm-consumers.sh "$mode"
  bash Scripts/test-companions.sh "$mode"
done
python3 "$repo/docs/verification/Execution285/companions.py" debug release
swift test list --skip-build > "$run/cases.txt"
bash Scripts/check-replay-cases.sh "$run/cases.txt" AIROOMCoreTests
swift test --skip-build --filter 'AIROOMCoreTests\.DeliveryReplayTests/'
```

以下六組使用另一份相同的候選套件。Mac 和 Linux 均執行。

```bash
for suite in workspace media material execution; do
  bash "Scripts/test-$suite.sh"
done
swift test --package-path Packages/AIROOMFiles -j 4
swift test --package-path Packages/AIROOMCrypto -j 4
```

公開介面核對用上述兩版 Debug 建置。從倉庫根目錄以 `git diff -M --name-status 06b37de 9620a07`、`git diff -M --numstat 06b37de 9620a07` 和 `git log --first-parent --reverse 06b37de..9620a07` 對照 changes.tsv。每個 PR 依合併提交相對第一父提交的路徑歸屬，改名時納入前後兩個名稱。

```bash
for rev in 06b37de 9620a07; do
  moddir="$run/$rev/macos/.build/out/Products/Debug"
  mkdir "$run/$rev/symbols"
  xcrun swift-symbolgraph-extract -module-name AIROOMCore \
    -target arm64-apple-macosx14.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -I "$moddir" -F "$moddir" -minimum-access-level public -output-dir "$run/$rev/symbols"
done
```

合併同一目錄的全部 symbols.json，取 pathComponents 鍵下的 kind 和 declarationFragments 的 spelling 集合，空白正規化後比較。api.tsv 的 absent 只表示路徑未在新 Core 圖中出現，還要查型別別名和 Apple 組裝端。測試移植到其他 Xcode 時需調整建置目錄。

## 非 Apple 主機

只傳相同的 macos 套件輸入，移除 AIROOMNativeTests、AIROOMNative、AIROOMBody、AIROOMCommand、AIROOMApplePDF、AIROOMAppleStage、AIROOMAppleStorage、AIROOMSpeech，不傳快取。Linux 和 Windows 各 347 個共用檔案。打包核對 SHA-256，解包後確認主機、工作目錄和 Swift 工具鏈。額外套件另用新目錄，將頂層 Package.resolved 複製到 Packages/AIROOMCrypto，避免獨立解析引入不同版本。

Linux 在共用套件根目錄執行。

```bash
python3 Scripts/check-core-graph.py
swift test -j 5
swift test list --skip-build > list.log
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift test --skip-build --filter 'DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|MemberRosterTests.testStateFromBeforeTheSplitStillReads'
swift build -j 5 -c release --target AIROOMCore
```

Windows 用 PowerShell 分別執行，保留每項結果和退出碼。獨立測試來源先在 Mac 用 `bash Scripts/test-名稱.sh --stage 目錄` 為 material、workspace、execution、media 產生臨時套件，本輪放在獨立副本的 Scripts/isolated-名稱。沒有更動 Windows 系統 Git 設定。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test list --skip-build
swift test --skip-build --filter "DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|MemberRosterTests.testStateFromBeforeTheSplitStillReads"
swift test --package-path Packages/AIROOMFiles -j 6
foreach ($suite in 'material','workspace','execution','media') {
    swift test --package-path "Scripts/isolated-$suite" -j 6
}
swift run --package-path Scripts/isolated-material MaterialLockCheck
swift test --package-path Packages/AIROOMCrypto -j 6
```

## 判定及反向驗證

[cases.tsv](cases.tsv) 以模組、類別和方法完整名稱做聯集，共 1,866 名、37 組。包含 Windows 專用的 NTFS 真檔 ID 案例。短橫線代表未選取，skipped 是框架跳過。abase 為 06b37de，base 為 7055e76，verified 為候選。unit 是額外獨立套件。rev、restoreone、restored 記錄反向驗證前或復原後結果。obs/launch1 是單獨加入的錄影測試。windows_issue 指本次 Windows 全量失敗歸屬。批次之間有重疊。

[reverse.tsv](reverse.tsv) 記錄本次實際代換內容，來源欄可回查各批驗證。Mac 每次只在獨立副本套用一列，以 `swift test -j 4 --filter '類別/方法'` 跑指定案例。Packages 下的個案另傳 `--package-path Packages/套件名稱`。每次確認只有指定案例執行且失敗，還原原始檔、比對位元組並重跑原條件。M06 使用目前的 manifest.matches 呼叫點。M31 僅改測試資料。前後另用 `DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|ArchitectureBudgetTests` 執行 37 項。

Linux 和 Windows 第一次以同一執行檔改第 16 點的預期取消次數，用 `swift test --skip-build --filter DeliveryReplayTests.testRecordedDeskAndRecovery`。第二次暫停轉存後的舊檔清理，以對應平台的平行度編譯並執行 `DeliveryReplayTests.testThreeLegacyFilesOnTwoColdStarts`。前者恢復後跑原案例，後者還原後重建上述 28 項定向。最後由遠端各讀回 347 個輸入檔，全部雜湊一致。[gates.tsv](gates.tsv) 是另取三台清單、一次改錯其中一個完整名稱，再以 Mac Bash 驗證會報缺少該項，還原清單後通過。這 18 次不計入 35 次 XCTest 反向驗證。

## OBS 與未驗

**錄影前先確認連線範圍與日誌。** [Claude 的補充](https://github.com/GangeWang/AI-Room-Native/pull/409#issuecomment-7885456628) 及 Codex 後續實測都看到 OBS 33.0.3 使用 IPv4 參數時監聽 `*:4467`。AI Room 透過回環位址連線，OBS 仍可能接受其他介面的連入。請在可信或已隔離的測試網路進行。先確認連接埠空閒、WebSocket 驗證已開啟，使用專用 QA 設定和每次全新的臨時密碼。

OBS 會把 `--websocket_password` 的啟動參數寫進本機日誌，執行期間的程序參數也可能可見。禁止帶入正式密碼。僅記錄驗證是否啟用與還原結果，分享前遮蔽敏感值，避免附原始日誌。驗收完結束本次開啟的 OBS，確認埠已關閉、原場景和設定已還原，捨棄這次的密碼。若已有錄影或推流，保留該實例。

依 [#404 的本機錄影方法](../Delivery286/Rerun.md#obs) 在獨立候選加入 [LiveOBSRecordingCheck](../Media285/LiveOBSRecordingCheck.swift)，執行 `swift build --build-tests -j 3` 和 `AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck`。確認 OBS 與 VTS 未執行、專用連接埠未使用。原本開啟的正式 AI Room 保留，由測試副本經回環位址連接 4467，使用臨時密碼和 QA 設定。ffprobe 查影音軌後，用 `ffmpeg -v error -xerror -nostdin -i "$movie" -map 0 -f null -` 解碼。檢查原設定、場景集合與正式存檔雜湊。[摘要](checks.txt) 只保留無敏感資料的輸出和影片雜湊。

- Mac 17 個跳過為 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、正式 ZCode 4。Release 定向跳過正式 ZCode 4 項。
- Linux 9 個跳過為 Antigravity 4、工作樹沙箱 2、外部模型目錄 2、線上發行 1。Windows 另有 67 項以 /usr/bin/git 為條件，指揮室引擎 34、交付 17、工作樹 16。該機已裝 Git。
- 未在非 Apple 主機重建 06b37de 或 7055e76。本輪沒有重新安裝正式 App、操作正式版八頁流程、動用已登入的模型、測真實鑰匙圈或 VTS、對外直播、驗 ReFS 或 .NET 宿主。正式安裝版和逐項不變量分屬 #307、#308。
- Mac 全量建置仍有 CommandWorktree、DeskWorkspaceTests 的未使用回傳值與 QuotaAndStateTests 的多餘預設值警告。非 Apple 工具鏈另有測試替身的 Sendable 與 Windows SDK 相關警告。沒有將這些警告算成 XCTest 失敗。
