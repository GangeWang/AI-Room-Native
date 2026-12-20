# 帳號檢查的家目錄與大型輸出

Codex 於 2026-12-20 以 [#409 合併點 4977ab8](https://github.com/GangeWang/AI-Room-Native/commit/4977ab882be379d8333925e0f170453e736ff85d) 為基準，處理 [#306 的審查](https://github.com/GangeWang/AI-Room-Native/pull/409) 發現的 [#407](https://github.com/GangeWang/AI-Room-Native/issues/407) 和 [#408](https://github.com/GangeWang/AI-Room-Native/issues/408)。下列資料來自本機和原生測試機。測試輸入以 [501 檔 SHA-256 清單](inputs.sha256) 為準。

[Claude 在 #409 的複核](https://github.com/GangeWang/AI-Room-Native/pull/409#issuecomment-7885456628) 指出 GNU `cat` 的測試可能漏掉 Linux 上的管線阻塞。Codex 將正式測試改為 `/bin/dd if="$0.txt" bs=1024` 後，在兩個平台都重現並驗證修復。下表列出 2 秒期限的結果。

| 合成資料 | 原版 Mac、Linux | 修正版 Mac、Linux | 只改回先等待退出 |
|---|---|---|---|
| 65,536 bytes | 已登入 | 已登入 | 已登入 |
| 65,537 bytes | 逾時 | 已登入 | 逾時 |
| 65,582 bytes | 逾時 | 已登入 | 逾時 |
| 276,000 bytes | 逾時 | 已登入 | 這組反向未選取 |

前三列依序為 4,096 行 16 bytes 的模型、額外一個 LF、額外一行 46 bytes 模型。直接解析都成功。最後一列是 6,000 行 46 bytes 的模型，前後各插入一次單行對照。**64 KiB 是這兩台機器在這次測試的邊界**，其他主機可能不同。程式不假定管線容量。64,000 bytes 的解析上限與管線容量分開計算。

## 行為與相容性

- **#407** 工作站和直接探測都優先採用明確的 `home`。省略時選傳入環境的絕對路徑 HOME，Windows 的檔案檢查用 USERPROFILE。缺少可用路徑時採主機預設值。找執行檔、查登入檔與子程序 HOME 都用同一個值。Mac 設定中的 `~/` 也按指定家目錄展開，安裝順序、一般 CLI 的環境白名單與 HOME 優先序沿用原值。
- **#408** 子程序執行期間分段讀取 stdout，EOF 和程序退出共用同一個單調時鐘期限。預設 8 秒，下限 0.2 秒。只讀到合法模型或只關閉輸出都不能提前判定完成。逾時回傳 timedOut，沿用既有的背景終止與兩秒後強制結束機制，範圍為直接子程序。
- 一般狀態只保留原解析器使用的前 64,000 bytes。模型清單以 CR 或 LF 分列，保留未換行的最後一列，分段解析 UTF-8。找到一列合法模型後仍持續排空管線。單列超過 64,000 bytes 時略過整列，沒有其他合法模型則回 notConfirmed。空清單及一般無模型清單仍回 notLoggedIn。這是每列或前綴的保留上限，執行中另有讀取緩衝區及解析器佔用。
- **SOLID 自查** 工作站保留注入值，探測入口統一選家目錄，AIROOMProcesses 負責期限和 I/O，AccountProbeOutput 負責保留與解析。沿用既有模型解析、雙通道讀取及結束程序邏輯，未引入 UI、額外協定或存檔格式變更。代價是 WorkstationServices.init 的 URL 與 OfficialCLIProbe.check 的 String 兩個 home 參數都改成可選，讓省略和傳入預設路徑可以區分。原始碼相容性已抽驗，未驗證舊二進位直接替換。
- 靜態比對原實作與修改後的 CLI 查找、參數、環境白名單、失敗映射、退出及清理順序。這輪七個程式與測試檔案均在專案行數上限內。未改 WorkbenchModel 成員。
- **共用範圍** 探測透過 AIROOMProcesses 的 ProcessOutput 讀 stdout。Git 的 GitProcessIO.exchange 同時處理 stdin、stdout、stderr 及各平台傳輸，保留既有實作。兩處共用介面的成本目前高於收益。

## 驗收結果

逐案列在 [cases.tsv](cases.tsv)，數字依序為通過、失敗、跳過。`-` 表示該批沒有選取。4977ab8 與 9620a07 的 macos 樹相同。基準欄取自 [#306 的同版清單](https://github.com/GangeWang/AI-Room-Native/blob/fb9797dc26bb694b64da090d9134b384867e2e06/docs/verification/BReview306/cases.tsv)。各批有重疊，不相加計算。

| 批次 | 9620a07 | 修正後 |
|---|---:|---:|
| macOS 全量 | 1,407 / 0 / 17 | 1,420 / 0 / 17 |
| Mac 獨立無畫面 | 353 / 0 / 0 | 366 / 0 / 0 |
| Mac Release 定向 | 208 / 0 / 4 | 221 / 0 / 4 |
| Linux 全量 | 982 / 0 / 9 | 994 / 1 / 9 |
| Windows Swift 全量 | 838 / 75 / 76 | 842 / 75 / 76 |

逐一比對原有五批案例，沒有缺項。只有 Linux 的 #395 從通過變為失敗。A 段 1,508 筆凍結結果和 5 個固定檔案的雜湊也一致。Windows 的 75 項失敗仍屬 #386（66）、#387（1）、#388（6）、#389（2），各案見 windows_issue 欄。

**Linux [#395](https://github.com/GangeWang/AI-Room-Native/issues/395)** 在 AntigravityTests.swift 第 81 行比較兩份 44 bytes 的 JSON 原始資料時失敗。這輪未改 Antigravity.swift 和 AntigravityTests.swift。全量後用相同的 Debug 測試執行檔單獨跑 30 次，29 過，第 16 次同處失敗，執行檔前後 SHA-256 相同。Windows 本輪此項通過。Linux 原始失敗保留在 verified-linux-tests。還原後再跑全量， 995 項通過、0 項失敗、9 項跳過，另列 after-linux-tests。#395 獨立追蹤。

三台各有 92 項獨立套件測試通過。檔案 36、加密與雜湊 3、專案副本 23、媒體 7、附件交易 15、執行 8。另檢查寫入互斥。Mac 的 Debug 和 Release 外部客戶端、兩支 companion 和 6 次交握通過。Linux Release 的 AIROOMCore、相依圖與重播清單檢查也通過。[其他檢查與退出碼](checks.txt) 另列，Linux 與 Windows 測完後皆重新讀回並核對 349 個共用檔案。

### 修正前後與反向驗證

1. Mac 與 Linux 先在未修的 4977ab8 各跑 5 項，5 項均失敗，各 12 個斷言。家目錄衝突讓直接探測與工位結果錯誤。一般寫入會讓邊界、短大短清單與長進度列測試逾時。使用合成 CLI，無需模型帳號。重現時在隔離的舊版副本放入本版 [AccountProbeTests.swift](../../../macos/Tests/AIROOMCoreTests/AccountProbeTests.swift)，移除依賴新版 AccountProbeOutput 的兩個方法 testStatusRetainsOnlyTheInterpreterPrefix 和 testModelParsingSpansChunksAndIgnoresOversizedLineTails。Mac 跑 `swift test -j 4 --filter 'AccountProbeTests.testModelListsAcrossPipeBoundary|AccountProbeTests.testShortAndLargeModelListsFinishBeforeTheDeadline|AccountProbeTests.testModelAfterLongProgressAndUnterminatedFinalLine|AccountProbeTests.testWorkstationUsesTheInjectedHomeWithInheritedAndConflictingEnvironments|AccountProbeTests.testProbeChoosesOneHomeForLookupAndChild'`，Linux 同一篩選用 `-j 5`。見 red 與 red-linux-test。
2. 修正後 Mac、Linux 的 AccountProbeTests 各 13/13。Windows 共用 4/4，另 9 項需 POSIX 子程序，條件編譯排除。案例驗指定、繼承、只給環境、空與衝突 HOME、一般 CLI 白名單、輸出保留上限、超長列尾、新行、UTF-8 跨段、無末尾換行、空輸出、錯誤退出、先關閉 stdout、忽略 TERM、父程序退出但其他程序仍持有寫入端。初版未修時另一次舊版測試曾檢查本機預設 DeepSeek 憑證檔是否存在，未讀檔案內容。本輪的未修版篩選排除該案例，修正版只檢查合成家目錄。
3. Mac 另合併 [ProbeChecks.swift](../BReview306/ProbeChecks.swift) 和 [HostProbeChecks.swift](../BReview306/HostProbeChecks.swift) 成 Tests/AIROOMCoreTests/Review306ProbeTests.swift。跑 `swift test -j 3 --filter Review306ProbeTests`。原本使用 cat 和改用 dd 的版本各跑兩次，先用 2 秒，再移除 `, timeout: 2` 採預設 8 秒。四批均為 3/3，含直接指定家目錄 3 組、工位 4 組及 1、6,000、1 行。見 original-2、original-8、ordinary-2、ordinary-8。
4. [reverse.tsv](reverse.tsv) 列出 16 次程式反向驗證的實際替換、失敗原因及復原結果。original 和 temporary 欄的反斜線 n 代表換行。Mac 在隔離副本以 `swift test -j 4 --filter AccountProbeTests/方法名` 逐次驗證。13 項都由指定的 XCTest 斷言失敗，原檔逐次還原後全過，擴大組前後均 52/52。Linux 先做 L02，刻意在讀取前等待並重送退出通知，兩個超出邊界的輸入皆逾時。還原後 1/1。另在 Linux、Windows 各改小保留上限一次，兩台均觀察到 32,000 與預期 64,000 不符。復原結果詳見下方。
5. 額外用無畫面實測的 366 個完整名稱建立 cases.txt，類別與方法以斜線分隔。抽出 test-headless.sh 的名稱確認迴圈，各移除其中一個 AccountProbeTests 名稱。四次均回報指定 Missing workflow 並退出 1，放回後退出 0。詳見 checks.txt。

## 重跑

Mac 為 macOS 27.3（26C62）arm64、Swift 6.4、Git 2.54.0。Linux x86_64 使用 Swift 6.4.3、Git 2.56.1。Windows x86_64 用 NTFS、Swift 6.4.3、Git 2.55.0.windows.3。三台都以獨立目錄執行。Linux 測試目錄先放未修版，重現後覆蓋成完整候選並重建，再核對共用檔案。從專案根目錄核對輸入後，在 macos 下執行。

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

反向驗證在獨立副本進行。Mac 前後完整定向使用 `swift test -j 4 --filter 'AccountProbeTests|CLIPlatformTests|WorkstationHostTests|OfficialCLIAccountChecksTests|ArchitectureBudgetTests|ExecutionAdapterTests'`。Linux 與 Windows 依序用 `-j 5` 和 `-j 8`，L02 改壞及還原以 `AccountProbeTests.testModelListsAcrossPipeBoundary` 篩選。L01 和 W01 改壞時篩選 `AccountProbeTests.testStatusRetainsOnlyTheInterpreterPrefix`，復原後使用 `"AccountProbeTests|CLIPlatformTests|WorkstationHostTests|OfficialCLIAccountChecksTests"`。Linux 還原後 36/36 通過。Windows 的還原結果為 24 通過、1 失敗，唯一失敗的 testZCodeFormatStatusIsCachedUntilAnotherCheck 在基準與本次全量也都回 unsupportedPlatform，列在 #386。再次單獨跑 `swift test --skip-build --filter "AccountProbeTests"` 為 4/4。整組結果與單項還原結果分欄保存。兩台主機都核對過各 349 個輸入的 SHA-256。

Linux 的 #395 在首次全量結束後、反向驗證前，以同一個 Debug 執行檔執行下列指令，逐次確認只選中指定的一個測試。完成所有反向驗證與輸入雜湊檢查後，再跑 `swift test --skip-build`。

```bash
runner=.build/out/Products/Debug-linux-x86_64/AIROOMCoreTests-test-runner
sha256sum "$runner"
for i in {1..30}; do
  "$runner" AIROOMCoreTests.AntigravityTests/testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace
done
sha256sum "$runner"
```

## OBS 與未測範圍

- 依 [既有 OBS 步驟](../Delivery286/Rerun.md#obs) 使用 [LiveOBSRecordingCheck](../Media285/LiveOBSRecordingCheck.swift) 和獨立測試資料，先 `swift build --build-tests -j 3`。確認 OBS、VTS 未啟動且本機 4467、4455 空閒。保留已開啟的正式 App，啟動 OBS 33.0.3 後由測試版 WorkbenchModel 控制錄影。使用合成回覆 Cold Start QA277，字幕和背景均更新，兩次全部中止只各取消直播與工位一次，沒有推流。新錄 MKV 5.269 秒，ffprobe 確認 H.264 1920 × 1080 和 AAC，`ffmpeg -v error -xerror -nostdin -i 檔名.mkv -map 0 -f null -` 全片解碼通過。原 OBS 設定與場景集合已還原，測試啟動的 OBS 已退出。正式 App 持續執行，存檔前後 SHA-256 相同。12 份 OBS 設定檔（含 WebSocket）雜湊完全相同。影片與日誌僅留本機。
- **OBS 注意事項** 本機連線採一次性密碼。啟動至結束約 19.2 秒，實測服務監聽 `*:4467`，OBS 本機日誌含該次啟動參數。退出後確認 4467、4455 都沒有監聽，該密碼已捨棄。請先讀[重跑防護](../BReview306/Rerun.md#obs-與未驗)。證據只記錄布林值，沒有複製原始日誌或密碼。
- Mac 全量跳過 17 項，含 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、正式 ZCode 4。Release 定向跳過其中正式 ZCode 4 項。Linux 跳過 9 項，含 Antigravity 4、工作樹沙箱 2、外部模型目錄 2、線上發行 1。這些實機或連網條件未啟用。Windows 另有 67 項依賴 /usr/bin/git 的測試跳過。逐案見清單。
- 本次並未使用正式模型登入、驗 VTS、對外直播、安裝 App、驗 Windows .NET 宿主或 ReFS。實際供應商是否會列出這麼大的模型清單尚未確認。#307 正式版流程和 #308 不變量簽核另排。
- 此處只列 Codex 自行重跑的結果。Claude 獨立驗證的版本是 #409，尚未以此修正版複審。GitHub CI 依本 PR 實際執行紀錄另計。
