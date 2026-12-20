# 帳號檢查的家目錄與大型輸出

Codex 於 2026-12-20 以 [9620a07](https://github.com/GangeWang/AI-Room-Native/commit/9620a0719304d0722d1ed82951821c65a5cad66e) 為基準，處理 [#306 的審查](https://github.com/GangeWang/AI-Room-Native/pull/409) 發現的 [#407](https://github.com/GangeWang/AI-Room-Native/issues/407) 和 [#408](https://github.com/GangeWang/AI-Room-Native/issues/408)。下列資料來自本機和原生測試機。測試輸入以 [501 檔 SHA-256 清單](inputs.sha256) 為準。

## 行為與相容性

- **#407** 工作站和直接探測都優先採用明確的 `home`。省略時選傳入環境的絕對路徑 HOME，Windows 的檔案檢查用 USERPROFILE。缺少可用路徑時採主機預設值。找執行檔、查登入檔與子程序 HOME 都用同一個值。Mac 設定中的 `~/` 也按指定家目錄展開，安裝順序、一般 CLI 的環境白名單與 HOME 優先序沿用原值。
- **#408** 子程序執行期間分段讀取 stdout，EOF 和程序退出共用同一個單調時鐘期限。預設 8 秒，下限 0.2 秒。只讀到合法模型或只關閉輸出都不能提前判定完成。逾時回傳 timedOut，沿用既有的背景終止與兩秒後強制結束機制，範圍為直接子程序。
- 一般狀態只保留原解析器使用的前 64,000 bytes。模型清單以 CR 或 LF 分列，保留未換行的最後一列，分段解析 UTF-8。找到一列合法模型後仍持續排空管線。單列超過 64,000 bytes 時略過整列，沒有其他合法模型則回 notConfirmed。空清單及一般無模型清單仍回 notLoggedIn。這是每列或前綴的保留上限，執行中另有讀取緩衝區及解析器佔用。
- **SOLID 自查** 工作站保留注入值，探測入口統一選家目錄，AIROOMProcesses 負責期限和 I/O，AccountProbeOutput 負責保留與解析。沿用既有模型解析、雙通道讀取及結束程序邏輯，未引入 UI、額外協定或存檔格式變更。代價是WorkstationServices.init 的 URL 與 OfficialCLIProbe.check 的 String 兩個 home 參數都改成可選，讓省略和傳入預設路徑可以區分。原始碼相容性已抽驗，未驗證舊二進位直接替換。
- 靜態比對原實作與修改後的 CLI 查找、參數、環境白名單、失敗映射、退出及清理順序。這輪七個程式與測試檔案均在專案行數上限內。未改 WorkbenchModel 成員。

## 驗收結果

逐案列在 [cases.tsv](cases.tsv)，數字依序為通過、失敗、跳過。`-` 表示該批沒有選取。基準欄取自 [#306 的同版清單](https://github.com/GangeWang/AI-Room-Native/blob/fb9797dc26bb694b64da090d9134b384867e2e06/docs/verification/BReview306/cases.tsv)。各批有重疊，不相加計算。

| 批次 | 9620a07 | 修正後 |
|---|---:|---:|
| macOS 全量 | 1,407 / 0 / 17 | 1,419 / 0 / 17 |
| Mac 獨立無畫面 | 353 / 0 / 0 | 365 / 0 / 0 |
| Mac Release 定向 | 208 / 0 / 4 | 220 / 0 / 4 |
| Linux 全量 | 982 / 0 / 9 | 994 / 0 / 9 |
| Windows Swift 全量 | 838 / 75 / 76 | 842 / 75 / 76 |

原有五批案例逐一比對，沒有缺項或結果改變。A 段 1,508 筆凍結結果和 5 個固定檔案的雜湊也一致。Windows 的 75 項失敗仍屬 #386（66）、#387（1）、#388（6）、#389（2），各案見 windows_issue 欄。原有間歇項 #395 本次通過，未認定已解決。

三台各有 92 項獨立套件測試通過。檔案 36、加密與雜湊 3、專案副本 23、媒體 7、附件交易 15、執行 8。另檢查寫入互斥。Mac 的 Debug 和 Release 外部客戶端、兩支 companion 和 6 次交握通過。Linux Release 的 AIROOMCore、相依圖與重播清單檢查也通過。[其他檢查與退出碼](checks.txt) 另列，Linux 與 Windows 測完後皆重新讀回並核對 349 個共用檔案。

### 修正前後與反向驗證

1. Mac 先在未改產品程式的 9620a07 副本加入第一版的八個測試，3 通過、5 失敗，共 11 個斷言失敗。家目錄選擇影響工位、直接探測、只傳環境的登入檔檢查。兩組大型輸出在期限內讀不完。舊版忽略測試 HOME，曾走到本機預設 DeepSeek 憑證檔的存在性判斷，未讀取檔案內容。重現舊版請使用沒有正式資料的獨立帳號。兩個互斥的合成家目錄應回不同狀態，兩者都落到同一個預設位置時必有一個斷言失敗。
   - 要重跑修正前的測試，在 9620a07 複製本版 AccountProbeTests.swift，先去除 testStatusRetainsOnlyTheInterpreterPrefix、testModelParsingSpansChunksAndIgnoresOversizedLineTails、testAnExitedParentDoesNotWaitForeverForAnotherWriter、testTimeoutReapsAChildThatIgnoresTermination 四個後續新增的方法。執行 `swift test -j 5 --filter AccountProbeTests`。
2. 修正後正式 [AccountProbeTests](../../../macos/Tests/AIROOMCoreTests/AccountProbeTests.swift) 在 Mac 和 Linux 各 12 項全過，Windows 的 4 項共用測試全過。涵蓋預設環境、明確覆寫、空白及衝突 HOME、只給環境、一般白名單、短大短清單、長進度列、無換行、空資料、非零退出、先關 stdout、延遲退出、其他程序持有寫端、忽略 TERM、資料上限及跨段模型。Windows 的 8 項 POSIX 替身測試由條件編譯排除，未列入跳過數。
3. Mac 的另一份副本合併 #409 的 ProbeChecks.swift 和 HostProbeChecks.swift 成 Tests/AIROOMCoreTests/Review306ProbeTests.swift。用 `swift test -j 3 --filter Review306ProbeTests` 跑原本的 2 秒，再移除 `, timeout: 2` 跑預設 8 秒。直接指定家目錄 3 組、工作站 4 組及 1、6,000、1 行（46、276,000、46 bytes）兩輪都回 authenticated。測試不消耗模型額度。
4. [reverse.tsv](reverse.tsv) 列出每次替換、失敗原因及還原結果。Mac 在隔離副本以 `swift test -j 4 --filter AccountProbeTests/方法名` 單獨執行，original 和 temporary 欄的反斜線 n 代表換行。12 項都由指定的 XCTest 斷言失敗，原檔逐次還原後全過。整組改前改後均為 51/51。Linux 和 Windows 各將保留上限從 64,000 改成 32,000，實際值不符預期而失敗。還原後連同相鄰測試分別為 35/35 和 24/25（原有 #386），Windows 另跑新增套件為 4/4。共 14 次程式反向驗證。
5. 額外用無畫面實測的 365 個完整名稱建立 cases.txt，類別與方法以斜線分隔，取 test-headless.sh 的名稱確認迴圈執行。分別去掉 testExplicitHomeAndEnvironmentOnlyUseTheSameLocalSignInSource 和 testModelParsingSpansChunksAndIgnoresOversizedLineTails，均回報 Missing workflow 並退出 1，每次放回後退出 0。這兩次只測清單檢查。

## 重跑

Mac 為 macOS 27.3（26C62）arm64、Swift 6.4、Git 2.54.0。Linux x86_64 使用 Swift 6.4.3、Git 2.56.1。Windows x86_64 用 NTFS、Swift 6.4.3、Git 2.55.0.windows.3。三台都以獨立目錄執行。從專案根目錄核對輸入後，在 macos 下執行。

```bash
shasum -a 256 -c docs/verification/AccountProbes407/inputs.sha256
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'SavedStateCompatibilityTests|LaunchSequenceTests|StopAllTests|AccountProbeTests|CLIPlatformTests|WorkstationTests|CoreTests.CoreTests|ClaudeDesktopLayoutTests|OfficialCLIAccountChecksTests|WorkstationHostTests|ZCodeTests|DeepSeekHarnessTests|ArchitectureBudgetTests|SecurityTests|CLIExecutorRoutingTests|CLIOutputIntegrationTests|ExecutionAdapterTests|AccountQuotaTests|QuotaProcessTests|ZCodeResumeTests|CallEventTests|DeskReplayTests|DeliveryReplayTests|LiveShowEngineTests|WorkbenchHostBindingTests|AgentSessionTests|AgentSessionReplyTests'
for mode in debug release; do
  bash Scripts/test-swiftpm-consumers.sh "$mode"
  bash Scripts/test-companions.sh "$mode"
done
python3 ../docs/verification/Execution285/companions.py debug release
swift test list --skip-build > cases.txt
bash Scripts/check-replay-cases.sh cases.txt AIROOMCoreTests
swift test --skip-build --filter AccountProbeTests
```

Mac 額外在一份暫存副本，把 [checks.txt](checks.txt) 的 previousCallShapes 函式插入 test-swiftpm-consumers.sh 產生的 Consumer/main.swift 的 import 區之後，跑 Debug。編譯器檢查原函式型別、傳入與省略 home 的呼叫。該函式僅用於編譯，沒有啟動正式 CLI。

Mac 和 Linux 分別在另一份副本跑六組獨立套件。Linux 的 AIROOMFiles、AIROOMCrypto 用 `-j 5`。非 Apple 主機沿用 [#306 的傳輸範圍](https://github.com/GangeWang/AI-Room-Native/blob/fb9797dc26bb694b64da090d9134b384867e2e06/docs/verification/BReview306/Rerun.md)，不傳 Apple 宿主和快取。兩台額外套件副本均將同版 Package.resolved 複製進 Packages/AIROOMCrypto。

```bash
for suite in workspace media material execution; do bash "Scripts/test-$suite.sh"; done
swift test --package-path Packages/AIROOMFiles -j 4
swift test --package-path Packages/AIROOMCrypto -j 4
```

Linux 共用套件在原生環境執行下列指令。

```bash
python3 Scripts/check-core-graph.py
swift test -j 5
swift test list --skip-build > list.log
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift test --skip-build --filter AccountProbeTests
swift build -j 5 -c release --target AIROOMCore
```

Windows 的四份獨立套件先在 Mac 以 `bash Scripts/test-名稱.sh --stage Scripts/isolated-名稱` 準備好再傳送。以下 PowerShell 指令在 Windows 分別執行，以各自的退出碼判定。主套件預期仍有既有失敗。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test list --skip-build
swift test --skip-build --filter "AccountProbeTests"
swift test --package-path Packages/AIROOMFiles -j 5
foreach ($suite in 'material','workspace','execution','media') {
    swift test --package-path "Scripts/isolated-$suite" -j 6
}
swift run --package-path Scripts/isolated-material MaterialLockCheck
swift test --package-path Packages/AIROOMCrypto -j 5
```

反向驗證在獨立副本進行。Mac 前後完整定向使用 `swift test -j 4 --filter 'AccountProbeTests|CLIPlatformTests|WorkstationHostTests|OfficialCLIAccountChecksTests|ArchitectureBudgetTests|ExecutionAdapterTests'`。Linux 與 Windows 依序用 `-j 5` 和 `-j 8`，改壞時篩選 `AccountProbeTests.testStatusRetainsOnlyTheInterpreterPrefix`，復原後使用 `"AccountProbeTests|CLIPlatformTests|WorkstationHostTests|OfficialCLIAccountChecksTests"`。Windows 的還原結果為 24 通過、1 失敗，唯一失敗的 testZCodeFormatStatusIsCachedUntilAnotherCheck 在基準與本次全量也都回 unsupportedPlatform，列在 #386。再次單獨跑 `swift test --skip-build --filter "AccountProbeTests"` 為 4/4。整組結果與單項還原結果分欄保存。批次腳本原本預期擴大組退出 0，碰到這個既有失敗後停止。我另外執行兩台還原後的雜湊比對，沒有把整組改判通過。

## OBS 與未測範圍

- 依 [既有 OBS 步驟](../Delivery286/Rerun.md#obs) 使用 [LiveOBSRecordingCheck](../Media285/LiveOBSRecordingCheck.swift) 和獨立測試資料，先 `swift build --build-tests -j 3`。確認 OBS、VTS 未啟動且本機 4467、4455 空閒。保留已開啟的正式 App，啟動 OBS 33.0.3 後由測試版 WorkbenchModel 控制錄影。使用合成回覆 Cold Start QA277，字幕和背景均更新，兩次全部中止只各取消直播與工位一次，沒有推流。新錄 MKV 5.317 秒，ffprobe 確認 H.264 1920 × 1080 和 AAC，`ffmpeg -v error -xerror -nostdin -i 檔名.mkv -map 0 -f null -` 全片解碼通過。原 OBS 設定與場景集合已還原，測試啟動的 OBS 已退出。正式 App 持續執行，存檔前後 SHA-256 相同。影片與原始日誌只留本機。
- Mac 全量跳過 17 項，含 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、正式 ZCode 4。Release 定向跳過其中正式 ZCode 4 項。Linux 跳過 9 項，含 Antigravity 4、工作樹沙箱 2、外部模型目錄 2、線上發行 1。這些實機或連網條件未啟用。Windows 另有 67 項依賴 /usr/bin/git 的測試跳過。逐案見清單。
- 本次並未使用正式模型登入、驗 VTS、對外直播、安裝 App、驗 Windows .NET 宿主或 ReFS。實際供應商是否會列出這麼大的模型清單尚未確認。#307 正式版流程和 #308 不變量簽核另排。
- 此處只列 Codex 自行重跑的結果。#409 的 CI 和他人審查只涵蓋 #306 報告，未計為此修正的 CI 或複審。
