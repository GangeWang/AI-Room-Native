# B 段 #285 規劃 15　程序、Git 與本機通訊

Codex 於 2026-12-18 從 #381 合併點 `25b1a22482e707ac2a027eb6aa9e7c707c5071ca` 執行驗證。以 `git rev-parse HEAD:macos` 核對候選樹 `58d0e83078cf63351d44adf203588089e3b887a6`。本次只交付規劃 15，#285 保持開啟等規劃 16。以下均為我親自執行的項目，遠端 CI 與他人複驗另計。

[逐名結果](cases.tsv) · [反向驗證逐項紀錄](reverse.tsv) · [編譯診斷與動態連結](builds.txt) · [兩支 CLI 的實際交握腳本](companions.py)

## 結果與範圍

| 原生環境 | 已驗證 | 限制 |
|---|---|---|
| macOS 27.3（26C62），arm64，Xcode 27.0（27A266a），Swift 6.4，Apple Git 2.54.0 | 全量 1,344 通過、17 跳過、0 失敗。無畫面 299/299，Release 專項 161/161。Debug 與 Release 的獨立 CLI 及外部 SwiftPM 客戶端通過。OBS 本機錄影、解碼和還原通過。 | 用隔離資料及已建置的候選程式，沒有替換使用者的正式 App。 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1，tmpfs | 建置 AIROOMProcesses、AIROOMGit、AIROOMTransport、AIROOMCommandWire、AIROOMStage 成功。獨立測試 8/8，包含真實 Git、Unix 領域 socket 往返。 | 完整 Core 在基線和最終版都缺 SpeechPlaying 與 CoreGraphics。 |
| Windows 11 Pro x86_64 MSVC，Swift 6.4.3，Git 2.55.0.windows.3，NTFS | 同樣五個目標建置成功，獨立測試 8/8。用真實 git.exe 子程序驗證 stdin、退出狀態、錯誤輸出與失效工作目錄。 | 完整 Core 在兩版都先停於 AccountQuota.swift 缺 CoreFoundation。未測 ReFS、.NET 應用或原生 Windows 管線伺服器。 |

非 Mac 兩台最終主套件來源清單 306 份，SHA-256 相同。各自主機都比對合併點和本版的 SwiftPM 目標圖及實際 Core 建置。第一批相同的編譯錯誤不代表後方已經全部可編譯。WinSDK 仍有原有的 wchar_t 警告。

**Windows 服務界線**。三台都實際啟動 Git 子程序，共用同一組協定測試。Windows 沒有套用 POSIX 程序群組、poll 或 Unix socket。當宿主尚未提供對應能力，內建 Git 限時執行、長連線非阻塞寫入及雙管線輪詢會報不支援，本機連線回 nil 或監聽失敗。獨立測試在 Windows 用拒絕案例替代 POSIX 往返，另用注入的 Git 和連線替身核對結果。完整宿主交付仍由 #286 追蹤。

## 與 #214 對照

[原始重播](../CLIEvents214/README.md)的輸出累積、續談判斷及計次規則保留。[共用執行流程](../../../macos/Sources/AIROOMCore/CLIProcessRunner.swift)仍負責請求預留、取消、驗證、重送和觀察事件。Mac 在 [ApplePDFRenderer](../../../macos/Sources/AIROOMApplePDF/ApplePDFRenderer.swift) 組裝後注入 [CLIExecutors](../../../macos/Sources/AIROOMCore/CLIExecutors.swift)。選擇的執行器以工作覆寫優先，其次採成員設定。每個 runner 持有自己的穩定副本使用紀錄。

下表逐一列出 [#369 指出的八處](https://github.com/GangeWang/AI-Room-Native/pull/369#issuecomment-7827666223)。[路由測試](../../../macos/Tests/AIROOMCoreTests/CLIExecutorRoutingTests.swift)以本機暫存資料夾和替身擷取實際參數與輸入。[整合測試](../../../macos/Tests/AIROOMCoreTests/CLIOutputIntegrationTests.swift)另以可執行測試程式重播。

| 原位置 | 本版位置 | 輸入、預期與實際相符的案例 |
|---|---|---|
| 166 Codex | CLIExecutors 的 appServer 路徑、CodexAppServerRunner | testCodexAppServerRefusalRestartsBeforeTurnDelivery 用 old 拒絕續談，第二次建立 fresh 並只交付一次 FULL HISTORY。依序 attempt、notSent、attempt、delivered、更新 a、更新 ab、completed。 |
| 203 DeepSeek | DeepSeekCLI.copy 和 CLICopy | testBusyDeepSeekCopyFallsBackThenReusesTheOriginalLease 同一成員與目錄重疊執行時，第二次用其他路徑，第一次仍可讀，第三次重用原路徑。 |
| 227 ZCode | ZCodeCLI 的登入查詢與獨立 turn | testZCodeMissingAndUnreadableLoginStayOffTheSharedPipe 區分兩種登入失敗。testOfflineZCodeUsesItsOwnTransportOnceAndReleasesCopy 只送給專用替身一次，沒有接觸真實帳號。原有 ZCodeInputTests 和 ZCodeResumeTests 驗證離線傳輸。 |
| 241 DeepSeek | DeepSeekCLI.run | 三次執行收到三個不同的覆寫檔，模型 deepseek-flash，結束時均刪除。testStreamFailureAndCancellationReleasePatchesAndCopies 驗讀取失敗、取消和再次取用。 |
| 252 Antigravity | AntigravityCLI.run | testAntigravityReceivesAttachmentsAndAnIsolatedTemporaryDirectory 核對含中文檔名的合成附件路徑、提示詞及 --add-dir。 |
| 261 Antigravity | AntigravityCLI.run | TMP、TEMP、TMPDIR 指向同一個 0700 目錄。下次使用不同目錄，成功、失敗及取消後均不殘留。 |
| 269 DeepSeek | DeepSeekCLI.run 呼叫 DeepSeekHarness.environment | 實際準備的唯讀環境含 read-only 與停用遙測標記，沒有 Claude 工作標記。另驗收到 session ID 後禁止錯誤重送。 |
| 271 Claude | ClaudeCLI.run | testClaudeOnlyPassesWorkerEnvironmentInPlace 對 inPlace、readOnly、readFiles、stagedWrite、scratch 各一筆，只有第一筆收到合成標記。故意重複送達回呼，實際每筆只記一次。 |

[CLIAttempt](../../../macos/Sources/AIROOMCore/CLIAttempt.swift)處理共用的工作副本、命令輸入、逐行解析、遮蔽及結果。取消或讀取失敗時仍依序清理覆寫檔、獨立暫存目錄及副本。工作資料夾在查找程式之後消失時，查找一次，沒有啟動、重送或 delivered。另以實際移除目錄測試作業系統拒絕啟動。

## 程序、通訊與授權

- [子程序實測](../../../macos/Tests/AIROOMExecutionTests/ExecutionAdapterTests.swift)以 git hash-object --stdin 讀取 hello 加換行，核對摘要 ce013625…，禁止寫入時得到空內容的 e69de29… 且不回報送達。未知選項保留非零狀態和 stderr。替身回傳二進位 0、255，錯誤狀態 7 和逾時參數原樣傳遞。Unix 另用真正的 Git 限時執行器及 65、66 兩個位元組往返。
- [Git 測試](../../../macos/Tests/AIROOMCoreTests/GitProcessRunnerTests.swift)驗子程序仍持有輸出、拒絕結束的子程序、逾時後清除索引鎖、同時寫入與排空輸出、未讀完輸入提早退出。CommandRoomDeliveryTests 在暫存 bare repository 驗實際本機推送，開 PR 用替身。gh 路徑與環境由 AIROOMGit 提供，Core 決定命令及核准的 repository。合成 gh 檢查十個參數、含空白標題、stdin 內文、四個提示設定及回傳網址。未提供 repository 時拒絕執行。
- CommandHubTests 驗秘密值和工具組必須同時相符、撤銷和重註冊、錯誤參數不進入 handler。CommandLinkTests 驗交錯回覆、斷線與傳送失敗時只結案一次。AgentSessionInputTests 驗讀端停住時取消後丟棄排隊資料，AgentSessionTests 驗工具退出會結束等待，指揮室測試驗核准後才提交及交付順序。

## 如何重跑

從儲存庫根目錄開始。表內批次會重疊，橫線表示該批未執行。合併點以 git archive 另取乾淨 macos 目錄執行 full 和 Debug CLI 交握。下列是候選版的命令。

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='CLIExecutorRoutingTests|ExecutionAdapterTests|CLIEventReplayTests|CLIOutputIntegrationTests|AgentSessionInputTests|CommandHubTests|CommandLink(Client)?Tests|CommandRoomDeliveryTests|CommandWorktree(Git)?Tests|CommandToolServerTests|GitProcessRunnerTests|LineSocketTests|OfficialCLIAccountChecksTests|AccountQuotaTests|ReviewFixesTests|SessionTests|ZCodeResumeTests|ZCodeInputTests|ArchitectureBudgetTests|LiveBodyTests|NativeVTSTests|OBSStudioTests'
swift test -j 6
swift test -j 6 -c release --filter "$focus"
swift test --package-path Packages/AIROOMFiles -j 5
swift test --package-path Packages/AIROOMCrypto -j 5
bash Scripts/test-material.sh
bash Scripts/test-workspace.sh
bash Scripts/test-execution.sh
bash Scripts/test-headless.sh
for cfg in debug release; do
    bash Scripts/test-companions.sh "$cfg"
    bash Scripts/test-swiftpm-consumers.sh "$cfg"
    otool -L ".build/$cfg/airoom-body"
    otool -L ".build/$cfg/airoom-command"
done
python3 ../docs/verification/Execution285/companions.py debug release
```

- [#381 的 1,626 筆](../Identity377/cases.tsv)和 [A 段 1,508 筆](../ABaseline/cases.tsv)均在最終 full 加 headless 的 1,660 筆中逐名同結果，五份基準測資 SHA-256 相同。Mac 全量新增 9 個路由、8 個執行端和 1 個架構測試。無畫面另加入相同 9 個路由與既有 7 個 CLI 整合測試。
- Mac 獨立檔案 32/32、加密 3/3、附件 15/15、工作區與刪除 23/23、執行端 8/8。附件程序鎖確認第二位寫入者先等待，前一程序退出後才繼續。SwiftPM 外部產品和分開編譯的呈現端各驗雙語 129 鍵，另驗公開的 Git、成員身分、舞台編解碼、指揮室訊息、監聽介面、雜湊、選檔、可回復搬移與 Apple 儲存。
- 用真實二進位檔、獨立 HOME、未連線的測試 socket 重播 2024-11-05 協定。逐次送 initialize、tools/list、ping、tools/call，確認 JSON 行尾、ID、無發言權或無連線時回覆錯誤、關閉 stdin 後退出 0。Debug 和 Release 的 body 五個、command 七個、worktree 兩個工具名稱與合併點一致。
- [test-companions.sh](../../../macos/Scripts/test-companions.sh)以相同原始碼在沒有完整 Core、App、PDF 或語音的套件分別建置兩個產品。正式 body 直接使用語音，連結 AVFAudio。未裝語音模組的獨立版拒絕說話要求。正式 command 只直接連結 Foundation 這個系統框架，原有 AVFAudio、CoreGraphics、ImageIO、CryptoKit 均已移除。兩支都沒有直接連結 SwiftUI、AppKit 和 PDFKit。實際連結透過 otool 檢查。

Linux 從 macos 目錄執行下方 shell 命令。Windows 在 Mac 先執行 `bash Scripts/test-execution.sh --stage Execution`，連同主套件來源複製到獨立測試位置後，從該主套件目錄開 PowerShell 執行下一組命令。原生建置均以同一版上傳封裝雜湊比對，主機只用暫存副本。

```sh
bash Scripts/test-execution.sh
swift package describe --type json
for target in AIROOMProcesses AIROOMGit AIROOMTransport AIROOMCommandWire AIROOMStage; do
    swift build -j 4 --target "$target"
done
swift build --target AIROOMCore -j 4
```

```powershell
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 4 --package-path Execution
swift package describe --type json
foreach ($target in 'AIROOMProcesses','AIROOMGit','AIROOMTransport','AIROOMCommandWire','AIROOMStage') {
    swift build -j 4 --target $target
}
swift build --target AIROOMCore -j 4
```

## 反向驗證與還原

[逐項反向表](reverse.tsv)保留原文、暫改、指定失敗案例、原因與還原。檔案路徑從 macos 起算，表內反斜線 n 表示換行。只在隔離副本套用單列替換，執行 `swift test -j 5 --filter '類別/方法'`，核對指定案例真正失敗，還原原文後才改下一列。沒有以編譯錯誤充當命中。

- Mac 的 R01–R13、R15–R19、R21、R22 共 20 次均命中。另有 R14a 單獨移除 CLIAttempt 的取消檢查，外層 runObserved 仍會先檢查取消，測試照樣通過。保留這筆沒有命中的結果。第一批還原前後 `swift test -j 5 --filter "$focus"` 各 161/161。
- R14b 同時移除兩層檢查才觀察到讀取錯誤蓋過取消。MCP 換行的 R20 案例屬於 LiveBodyToolTests，最初篩選未含該類別，移到補測批。R14b、R20、R23–R27 共七次都在指定案例失敗，七案在乾淨版及還原後都通過。460 份 macos 檔案逐一還原並比對 SHA-256。
- R28、R29 各在 Linux、Windows 的 Execution 複本用 git hash-object 實跑。拿掉寫入完成回呼後，啟動、送達、解除、EOF 從預期的 [1, 1, 1, 1] 變成 [1, 0, 1, 1]。復原後兩台各 8/8。Windows 早期試跑重用同一建置目錄，修改後仍通過，無法確認原因。正式反向驗證改以 `--scratch-path work-start`、`work-mutate`、`work-restore` 各自乾淨建置，另驗替換及復原雜湊。
- 最終版總計 30 次改動，29 次出現預期失敗，另一次確認外層守門仍有效。前一候選的試跑不重複計入。

## OBS 本機實錄

依 [#214 實機流程](../CLIEvents214/README.md)，先核對正式加密主檔及 OBS 設定，將 LiveOBSRecordingCheck 放進相同原始碼的隔離測試副本。使用 OBS 33.0.3、獨立測試埠、合成場景、CLI 替身與 `Cold Start QA277`，由本版 WorkbenchModel 在 AI Room 控制錄影。驗背景、字幕，工位和直播同時工作時連續中止兩次，各取消一次。錄影啟停各一次，沒有推流。

前一候選以背景方式啟動 OBS 時 Metal 初始化失敗，介面無回應。核對 PID、時間、埠及沒有輸出後，正常結束逾時，才強制退出該實體。一般模式重開錄得 5.250 秒。最終候選改用前景啟動，一次完成。未更改圖形設定，啟動差異的根因未確認。

最終錄影為 MKV、1920 × 1080、H.264／AAC、5.205 秒。全片解碼成功，OBS 已結束，原 profile、場景集合與正式加密主檔雜湊核對通過。檔案只留本機，SHA-256 為 `7be0c7f5555ba4c4517c9fa6078bd76fb091bfd5a2cfefa988c393ead16d8bb8`。

```sh
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv
ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -
```

## 靜態複查與未驗項目

- SRP、DIP、ISP。程序和管線、Git 和 gh、socket 與 WebSocket 拆成各自的執行模組。Core 保留命令、權限、重試、結果與工作提交，指揮室和直播可注入監聽器。執行器共用工作副本邏輯，只有使用共用輸入管線的三種程式接收 CLIStream。Codex 和 ZCode 各有原有傳輸。新增執行器需更新集中選擇處。代價是多了 SwiftPM 目標及保持既有 Core 名稱的 typealias，已驗來源相容性，未承諾二進位相容。
- 比對 #381 及 A 段 `06b37de` 的相關路徑。I4、I12 寫入與工作守門、I17 續談拒絕才重送、I19 附件交易、I20 送達及 I21 離線附件規則維持。I14 檔案及 WorkbenchModel 成員預算通過。完整不變量審查留 #308。複查時補移 gh 與助手程式查找，補上兩個 SwiftUI 畫面的 MemberID 定義模組匯入，最終版重新跑上述驗證。
- 17 個維持預設跳過的整合案例為 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、ZCode 4。未連真實模型帳號，未以真實雲端或實際直播代替合成測試。ZCode 只做離線驗證。
- 規劃 16 仍須處理語音預設組裝、平台圖片和 PDF、VTS 啟動及媒體實機驗收。這次只拆出 body 需要的共享身分、舞台與可選語音依賴。完整非 Mac Core 與各宿主實作由 #286 追蹤，ReFS 另列 #382。
