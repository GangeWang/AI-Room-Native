# PR #410 複核與帳號探測修復

Codex 於 2026-12-20 以 [#410 初版 d228b7b](https://github.com/GangeWang/AI-Room-Native/commit/d228b7bff080184d0e1bf4c858bf7fe57de63d72) 對照本次修正。依 [Claude 的複核](https://github.com/GangeWang/AI-Room-Native/pull/410#issuecomment-7887368407) 處理 #395、預設家目錄和 CR 分列覆蓋，保留 #407、#408 的原修復。初版對 #409 合併點 `4977ab8` 的[原始驗收與反向證據](https://github.com/GangeWang/AI-Room-Native/tree/d228b7bff080184d0e1bf4c858bf7fe57de63d72/docs/verification/AccountProbes407) 獨立保存。以下是 Codex 這次自行重跑的結果，GitHub CI 與其他人的複審另計。

## 本次修正與驗收

### #395 比較 JSON 內容，另驗單行格式

原本直接比較兩次序列化的位元組。即使內容相同，物件鍵排序也可能不同。這次只改 [AntigravityTests](../../../macos/Tests/AIROOMCoreTests/AntigravityTests.swift)。省略附件、明傳空陣列兩者都必須解碼成完整的 `{"event":"user","message":{"content":"hi"}}`，且僅有一個結尾 LF，前面不能出現實際的 CR 或 LF。即使兩個呼叫一起輸出錯誤內容，測試也會失敗。Antigravity.userMessage 正式程式未改。另查 ClaudeStreamInput.userMessage 的 MemberDeskTests，已有解析後的欄位比對。

每一版各平台使用同一份 Debug 執行檔單獨重跑 30 次。每次核對只選中該測試，執行前後再核對執行檔雜湊。舊版失敗均在 AntigravityTests.swift 第 81 行，兩邊各 44 bytes。Mac 也在第 5 次重現。這些次數只描述本輪觀察。

| 平台 | d228b7b 通過 | 本版通過 |
|---|---:|---:|
| Mac | 29/30 | 30/30 |
| Linux | 29/30 | 30/30 |
| Windows | 13/30 | 30/30 |

[逐次結果](repetitions.tsv) 和 [執行檔 SHA-256](checks.txt) 附於本目錄。重跑時使用下列篩選，先在各自副本完成 SwiftPM Debug 編譯。Mac 用 `xcrun xctest -XCTest "$caseName" .build/out/Products/Debug/AIROOMCoreTests.xctest`，Linux 用 `.build/out/Products/Debug-linux-x86_64/AIROOMCoreTests-test-runner "$caseName"`。Windows 在 SDK 的 XCTest 與 Testing 執行庫位於 PATH 的 PowerShell 執行 `& .build/out/Products/Debug-windows-x86_64/AIROOMCoreTests-test-runner.exe $caseName`。三者的 caseName 皆為 `AIROOMCoreTests.AntigravityTests/testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace`。

### #407 家目錄一致性

`OfficialCLIProbe.check` 和 `CommandPlan.resolveExecutable` 共用 CLIHost.resolvedHome。明確指定的 home 優先，省略時取同一次呼叫環境的絕對路徑 HOME，無法使用時才取主機預設值。Windows 本機登入檔走 USERPROFILE。Mac、Linux 會用這個值展開 `~/` 和組合搜尋路徑。帳號探測子程序同樣取得選定的 HOME。一般 CLI 的環境白名單、搜尋順序與工作站參數的作用範圍不變。

- 正式測試使用兩個獨立目錄與同名替身。一個回已登入，另一個回未登入。只傳環境時必須找到前者，明確覆寫 home 時必須找到後者。另驗缺少 HOME 與相對路徑的回退。舊版 Mac 只加入新案例並略去兩個呼叫新 helper 的斷言，原版探測通過，查找回 executableMissing。本版兩條路徑均通過。
- Mac 額外用 [LaunchHomeProbe.swift](LaunchHomeProbe.swift) 在另一個測試程序驗證不傳任何 home 或 environment。初版仍缺少 CLIHost.resolvedHome。重跑 oldmac 三個案例時，在初版隔離副本放入新版 AccountProbeTests.swift，移除兩個直接呼叫此 helper 的斷言，以 `swift test -j 4 --filter "AccountProbeTests.testProbeAndExecutionResolveTheSameHome|AntigravityTests.testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace|AccountProbeTests.testCarriageReturnSeparatesAModelFromAnOversizedLine"` 確認查找失敗。另以 LaunchHomeProbe 單獨驗證程序預設值。初版探測為 authenticated，查找為 executableMissing。本版探測與執行找到同一支暫存替身，子程序確認 HOME 相同並退出 0。正式 App 和系統家目錄均未變更。
- **SOLID 與相容性** 家目錄的優先序只維護一份，程序控制留在 AIROOMProcesses，輸出解析留在 AccountProbeOutput。沿用注入參數，未增加協定、改動 UI、存檔或 WorkbenchModel。這次 `resolveExecutable` 的 home 從 String 改成可選，省略和明確傳入預設目錄才能分開。相對於 main，探測入口及 WorkstationServices.init 的 home 也改為可選。以外部 SwiftPM 客戶端編譯舊呼叫形式與原函式型別。未驗舊二進位直接替換。

複驗程序的 HOME 時，在乾淨副本將本目錄的 LaunchHomeProbe.swift 放入 macos/Tests/AIROOMCoreTests，從 macos 執行。僅使用新建的暫存目錄。macOS 可能把 `/private/var` 和 `/var` 表示成不同路徑。替身用 `-ef` 核對是否指向同一個目錄，測試也在解析兩端的符號連結後才比對檔案路徑。

```bash
swift build --build-tests -j 3
qa_home="$(mktemp -d)"
qa_home="$(cd "$qa_home" && pwd -P)"
stub="probe-$(uuidgen)"
cat > "$qa_home/$stub" <<'STUB'
#!/bin/sh
if [ "$HOME" -ef "${0%/*}" ]; then
    echo '{"loggedIn":true}'
    exit 0
fi
echo '{"loggedIn":false}'
exit 9
STUB
chmod 700 "$qa_home/$stub"
HOME="$qa_home" QA410_EXPECTED_HOME="$qa_home" QA410_FILENAME="$stub" \
    swift test --skip-build --filter LaunchHomeProbe
```

### #408 與 CR 邊界

- 使用 dd 每次寫 1,024 bytes，65,536、65,537、65,582、276,000 bytes 皆能完成。Mac、Linux 刻意改回先等退出再讀，邊界組在 65,537 與 65,582 bytes 逾時，復原後通過。這是這兩台主機觀察到的管線邊界，與解析器的 64,000 bytes 保留上限分開計算。
- 新測試在有效模型列後單獨送 CR，再送 64,001 bytes 且沒有 LF。前一列必須仍判為已登入。只認 LF 會把前後當成超長單列捨棄，回 notConfirmed。這就是 Claude 的 X10。三台反向都能抓到。正式解析器本來就支援 CR，本輪只補測。
- [#386](https://github.com/GangeWang/AI-Room-Native/issues/386) 已補上 Windows 原生探測的前置條件，包含原生讀取、退出期限、輸出排空與逾時回收。現況仍在 CLI 查找階段拒絕，不可把共用測試通過當成原生 CLI 啟動成功。

## 全量與反向驗證

[逐案清單](cases.tsv) 以完整名稱比對。表中數字為通過、失敗、跳過。`-` 表示該批未選取。不同批次有重疊。

| 批次 | d228b7b | 本版 |
|---|---:|---:|
| Mac 全量 | 1,420 / 0 / 17 | 1,422 / 0 / 17 |
| 獨立無畫面 | 366 / 0 / 0 | 368 / 0 / 0 |
| Mac Release 定向 | 221 / 0 / 4 | 223 / 0 / 4 |
| Linux 全量 | 994 / 1 / 9，重跑 995 / 0 / 9 | 997 / 0 / 9 |
| Windows NTFS 全量 | 842 / 75 / 76 | 843 / 75 / 76 |

- 舊案例逐名比對沒有新增失敗。Windows 75 項仍屬 #386（66）、#387（1）、#388（6）、#389（2）。帳號組 Mac、Linux 各 15/15，Windows 共用 5/5，另 10 個 POSIX 案例由條件編譯排除。Mac 另用 Release 重跑 AntigravityTests 及 AccountProbeTests，30/30。
- 三台各自六組獨立套件全過，每台 92 項，涵蓋 36 個檔案、3 個加密與雜湊、15 個附件交易、23 個工作副本、8 個執行和 7 個媒體案例。跨程序互斥、Linux Release Core、Mac Debug 與 Release 的外部 SwiftPM 客戶端、兩支 companion 和六次交握通過。A 段凍結的 1,508 個案例和五份測資不變。
- [29 次反向驗證](reverse.tsv) 逐次改壞一處，指定測試失敗後還原再跑。Mac 21 次、Linux 5 次、Windows 3 次。表內 original 與 temporary 的反斜線 n 代表換行。Mac 用 `swift test -j 4 --filter 類別/方法`，Linux、Windows 分別用 `-j 5`、`-j 8` 和 `--filter 類別.方法`。不計入僅編譯失敗或未選中案例。Mac 前後定向均為 69/69，含 AccountProbeTests、AntigravityTests、CLIPlatformTests、WorkstationHostTests、OfficialCLIAccountChecksTests、ArchitectureBudgetTests 和 ExecutionAdapterTests。
- Linux、Windows 最後一次還原後執行前五組，結果為 Linux 53/53、Windows 38/41。Windows 失敗的 testZCodeFormatStatusIsCachedUntilAnotherCheck、testAConversationAgyNoLongerKnowsStartsOverWithTheFullHistory 和 testZeroTurnFailuresDoNotResendHistoryOrReplaceTheOriginalError 皆為 #386 既有案例。另以 `swift test --skip-build --filter "AccountProbeTests|AntigravityTests"` 複驗，Linux 30/30、Windows 18/20，後者仍有上述兩個 Antigravity 原生 CLI 案例失敗。Windows 再以 `swift test --skip-build --filter "AccountProbeTests|AntigravityTests.testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace"` 單跑 6 項全過。兩台皆讀回比對 349 份輸入，與驗收前 SHA-256 一致。
- 額外將無畫面實測的 368 個名稱寫入 cases.txt，類別與方法以斜線分隔。只取 test-headless.sh 的名稱檢查迴圈，分別移除所列六個 AccountProbeTests 名稱，各自回報指定 Missing workflow，復原後退出 0。
- Mac 依 [#306 原始診斷](../BReview306/Probes.md)，合併 ProbeChecks.swift 與 HostProbeChecks.swift 到另一份副本的 Tests/AIROOMCoreTests/Review306ProbeTests.swift。cat 與 dd 兩種替身各跑 2 秒和預設 8 秒，四批 `swift test -j 3 --filter Review306ProbeTests` 均 3/3，詳見 [checks.txt](checks.txt)。

## 重跑

Mac 為 macOS 27.3（26C62）arm64、Swift 6.4、Git 2.54.0。Linux x86_64 使用 Swift 6.4.3、Git 2.56.1。Windows x86_64 用 NTFS、Swift 6.4.3、Git 2.55.0.windows.3。三台都以獨立目錄執行。Linux 和 Windows 測試目錄先放 d228b7b，單跑 #395 及 30 次重現後換成本版的同一組檔案，重建並核對所有共用輸入。從專案根目錄核對輸入後，在 macos 下執行。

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
swift test --skip-build -c release --filter "AntigravityTests|AccountProbeTests"
```

Mac 額外在一份暫存副本，把 [checks.txt](checks.txt) 的 previousCallShapes 與 referenceForLookup 函式插入 test-swiftpm-consumers.sh 產生的 Consumer/main.swift 的 import 區之後，跑 Debug。編譯器檢查原函式型別、傳入與省略 home 的呼叫。該函式僅用於編譯，沒有啟動正式 CLI。

Mac 和 Linux 分別在另一份副本跑六組獨立套件。Linux 的 AIROOMFiles、AIROOMCrypto 用 `-j 5`。非 Apple 主機沿用 [#306 的傳輸範圍](https://github.com/GangeWang/AI-Room-Native/blob/fb9797dc26bb694b64da090d9134b384867e2e06/docs/verification/BReview306/Rerun.md)，不傳 Apple 宿主和快取。兩台額外套件副本均將同版 Package.resolved 複製進 Packages/AIROOMCrypto。

```bash
for suite in workspace media material execution; do bash "Scripts/test-$suite.sh"; done
swift test --package-path Packages/AIROOMFiles -j 4
swift test --package-path Packages/AIROOMCrypto -j 4
```

Linux 共用套件在原生環境執行下列指令。第一次執行 Release 測試會編譯測試執行檔，只建置 AIROOMCore 不會產生這些檔案。

```bash
python3 Scripts/check-core-graph.py
swift test -j 5
swift test list --skip-build > list.log
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift test --skip-build --filter AccountProbeTests
swift test -j 5 -c release --filter "AntigravityTests|AccountProbeTests"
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

## 複審後照文件重跑

Codex 於 2026-12-20 依 [Claude 複審](https://github.com/GangeWang/AI-Room-Native/pull/410#issuecomment-7888236519) 修正上述步驟。產品與正式測試沿用 `d4f25c1`，另開乾淨副本，直接抽取本頁的兩段 Bash 指令執行。以下補驗與前面的全量分開記錄。

- macOS 27.3 arm64，Swift 6.4。使用預設 mktemp 目錄，經 pwd -P 取得 /private/var 路徑。修正後的檢查放入 `d228b7b` 時探測成功、實際查找如預期回 executableMissing。放入 `d4f25c1` 時 1/1 通過，輸出 probe=authenticated、identicalBinary=true、childExit=0。
- 反向對照只改回 `d4f25c1` 的舊版重跑指令和 LaunchHomeProbe。相同產品程式在 /private/var 下重現 notLoggedIn 與 Unrelated executable selected。還原兩份修正後再跑，1/1 通過。
- Linux x86_64，Swift 6.4.3。全新目錄無預先建置，從相依圖開始執行上面 Linux 的七條命令。Debug 全量 997 通過、9 跳過、零失敗，重播名稱檢查通過，帳號組 15/15。Release 首次建置與測試 30/30，再建置 AIROOMCore 成功。三組逐名對照 cases.tsv 的 verified-linux-tests、verified-linux-focus、verified/extra 均相符。共用輸入 349 項和 Package.resolved 雜湊一致。
- 依下方方法另跑一次 LiveOBSRecordingCheck。OBS 33.0.3 本機錄影 5.269 秒，全片解碼成功，沒有推流。原場景、12 份設定檔、正式 App 存檔均核對還原，專用埠已關閉。
- 另有直接讀檔時的家目錄邊界疑問，留給 [#411](https://github.com/GangeWang/AI-Room-Native/issues/411) 追蹤。這次只驗證執行檔查找，未擴大讀取帳號、人格或記憶資料的範圍。

## OBS 與未測範圍

- 依 [既有 OBS 步驟](../Delivery286/Rerun.md#obs) 使用 [LiveOBSRecordingCheck](../Media285/LiveOBSRecordingCheck.swift) 和獨立測試資料，先 `swift build --build-tests -j 3`。確認 OBS、VTS 未啟動且本機 4467、4455 空閒。保留已開啟的正式 App，啟動 OBS 33.0.3 後由測試版 WorkbenchModel 控制錄影。使用合成回覆 Cold Start QA277，字幕和背景均更新，兩次全部中止只各取消直播與工位一次，沒有推流。新錄 MKV 5.250 秒，ffprobe 確認 H.264 1920 × 1080 和 AAC，`ffmpeg -v error -xerror -nostdin -i 檔名.mkv -map 0 -f null -` 全片解碼通過。原 OBS 設定與場景集合已還原，測試啟動的 OBS 已退出。正式 App 持續執行，存檔前後 SHA-256 相同。12 份 OBS 設定檔（含 WebSocket）雜湊完全相同。影片與日誌僅留本機。
- **OBS 注意事項** 本機連線採一次性密碼。啟動至結束約 17.4 秒，實測服務監聽 `*:4467`，OBS 本機日誌含該次啟動參數。退出後確認 4467、4455 都沒有監聽，該密碼已捨棄。請先讀[重跑防護](../BReview306/Rerun.md#obs-與未驗)。證據只記錄布林值，沒有上傳原始日誌或密碼。
- Mac 全量跳過 17 項，含 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、正式 ZCode 4。Release 定向跳過其中正式 ZCode 4 項。Linux 跳過 9 項，含 Antigravity 4、工作樹沙箱 2、外部模型目錄 2、線上發行 1。這些實機或連網條件未啟用。Windows 另有 67 項依賴 /usr/bin/git 的測試跳過。逐案見清單。
- 本次並未使用正式模型登入、驗 VTS、對外直播、安裝 App、驗 Windows .NET 宿主或 ReFS。實際供應商是否會列出這麼大的模型清單尚未確認。#307 正式版流程和 #308 不變量簽核另排。
- 此處只列 Codex 自行重跑的結果。Claude 上次複核的是 d228b7b，後續複審另計。GitHub CI 依本 PR 實際執行紀錄另計。
