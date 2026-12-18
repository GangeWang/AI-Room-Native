# B1 · #214 各執行器的回覆與續談

Codex 於 2026-12-18（台灣時間）在 macOS 27.3（26C60）arm64、Xcode 27.0（27A266a）、Swift 6.4 上驗證。這是 0.6.0 的獨立工作樹，起點 `28efcdc`，初審版本 `git rev-parse e6a03e6:macos` 為 `362dba4d16a9c95defc586a299471d3ddc0c25d5`。保留原安裝版。以下為我的本機結果，未計入 CI 或其他審查人的測試。

[逐名結果](cases.tsv) · [16 組反向驗證與實際錯誤](reverse.tsv) · [A 段基線](../ABaseline/README.md) · [事件重播](../../../macos/Tests/AIROOMCoreTests/CLIEventReplayTests.swift) · [執行器整合](../../../macos/Tests/AIROOMCoreTests/CLIOutputIntegrationTests.swift)

## 範圍與比對

- 從 `06b37de` 累積到候選，正式原始碼只改 [CLIEvents.swift](../../../macos/Sources/AIROOMCore/CLIEvents.swift) 與 [CLIProcessRunner.swift](../../../macos/Sources/AIROOMCore/CLIProcessRunner.swift)。#367 的相容測試、0.6.0 樣本與 #368 的版號已在起點。基線五份測資 SHA-256 一致。
- SRP、OCP 與 DIP。原本多家格式共用一個分支表，成功結果還要回程序層分辨。現在依執行器選一次私有解析器，讓格式、續談拒絕與成功結果的差異一起維護。共用部分仍負責逐行解碼、最後遮蔽及程序生命週期。代價是一次協定派送和共用輸出欄位，新增執行器仍須在初始化時明確選擇。執行器的工作目錄、環境、命令與程序接線留給 #285。
- ISP、LSP。私有協定只暴露輸出、收取事件、失效判定和結算。採用各自的值型別保留複製後獨立累積的行為，對外仍可讀取原本的欄位。移除縮排、註解和新欄位前綴後，四段 JSONL 事件處理主體與 `06b37de` 對應內容相同。另用原版和新版重播確認輸出。
- [不變量](../../../invariants.md) I17 與候選 I24 是本次重點。取消、逾時、寫入後才通知交付、保留同一取消狀態及最多重送一次的控制流程不變。I14 的六項架構檢查和四項 WorkbenchStopAllTests 通過。對照其餘 I1–I13、I15–I16、I18–I21 與候選 I22–I23，沒有改動存檔、確認與還原、權杖、工作入口或房間目標。這部分是差異審查及既有測試，B 段完整不變量驗收仍由 #308 追蹤。
- 已知限制。仍保留非 agy 執行器原有的 `No conversation found` 判斷。Claude 的零回合、零 API 耗時且無輸出也會獨立觸發，沒有把 agy 專用的精確字串條件套給其他家。Swift 6.4 仍對原版就有的 CLIProcessRunner.swift 第 174 行捕捉非 Sendable 的 self 發出警告，該段未改。

## 輸入與預期

1. Claude 以 init、兩段「茶」、夾有工具的文字區塊和錯誤結果重播。只顯示兩段文字，串流與完整區塊各自累計。把標準錯誤訊號與零回合、零耗時訊號分開測，已收到文字時不能僅靠後者重送。另測未換行的末筆、回報模型優先、空回覆、未回報模型及合成字串在更新和結果兩處遮蔽。
2. DeepSeek 在回報 ID 前後送同一個 unknown session，只有前者接受重送。忽略思考，保留串流、final 和非完成狀態的錯誤。未指定模型須回報預設模型。
3. agy 分別重播錯誤 ID、已有文字、成功卻無文字、成功卻換 ID。空回覆先回報英文提示。換 ID 時輸入依序為 DELTA 和 FULL HISTORY，只重建一次，回傳 fresh、done、指定模型及未續接。
4. Codex 舊 JSONL 驗更新、結束與錯誤優先序。正式路徑以本機程式回放 App Server 的 thread/resume 拒絕、thread/start、turn/start 與完成，第一次未交付，第二次只送完整歷史，更新由 a 到 ab，模型 actual。ZCode 仍走自己的 runTurn，驗 JSONL 不收件及既有離線回覆、續談、回合邊界。
5. 用 observer 在 Claude 回報 notReached 時取消。預期 attempt、delivered、notReached 後停止，收到 cancelled，不能再有第二次 attempt。整合案例以暫存程式和獨立資料夾執行。

## 批次與重跑

[逐名表](cases.tsv) 的 `-` 表示該批沒有此案例。新增 13 項與原有 1,508 項合計 1,521 項，另列兩個只在隔離副本執行的實機檢查。各批有重疊。

| 欄位 | 實測 |
|---|---|
| old111、reverse/original | 原版重點 111/111。先在原版測 12 項新案例，再加入空回覆與遮蔽案例，在另一副本用原版兩個來源檔重跑全部 13/13 |
| post、reverse/initial | 重構後重點 68/68，包括 Core 65、Native 3。反向副本改回候選、動手改錯前 13/13 |
| full、headless | 預設 1,273 通過、17 跳過、0 失敗。獨立無畫面 231/231。逐名核對原有 1,508 項，名稱和結果均無退步 |
| reverse/restored、release | 還原後 13/13。Release 重點 141/141，皆與 Debug 同名同結果 |
| catalog、obs/agy-live | 預設跳過的 17 項另跑 7 項，Claude、Codex 模型目錄及發布資訊 3/3，agy 實機 4/4 |
| obs/agy、obs/launch1 | agy 失效重建與續談 1/1，OBS 本機錄影 1/1 |

以下從候選的 macos 目錄執行。old111 在 `28efcdc` 使用同一段篩選。SwiftPM 外部套件 Debug 和 Release 均通過 129 鍵雙語比對，涵蓋套件產品和獨立呈現目標。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
old='AntigravityTests|ClaudeErrorResultTests|CoreTests|DeepSeekHarnessTests|MemberDeskTests|SessionTests|ZCodeResumeTests|ZCodeReplyLineTests|ZCodeTurnScopeTests|CodexPDFTests'
swift test --filter "AIROOMCoreTests[.]($old)/"
swift test --filter 'CLIEventReplayTests|CLIOutputIntegrationTests|AntigravityTests|DeepSeekHarnessTests|SessionTests|AntigravityFeedbackTests|ClaudeErrorResultTests|ReviewFixesTests'
swift test
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
swift test -c release -j 5 --filter "AIROOMCoreTests[.]($old|CLIEventReplayTests|CLIOutputIntegrationTests|AntigravityFeedbackTests|ReviewFixesTests)/"
```

### 反向驗證

另製一份可丟棄的 macos 副本，逐檔核對 406 份內容。將 CLIEvents.swift 和 CLIProcessRunner.swift 換回 `28efcdc` 版本跑 13 項，再放回候選重跑。逐列執行 [reverse.tsv](reverse.tsv)，每次只將 Sources/AIROOMCore 下該檔唯一的「原文」改為「暫改」，以 `swift test -j 5 --filter '測試欄的類名/方法名'` 執行。確認每一列都有對應 XCTest 失敗，逐次還原檔案並比對原始位元組。16/16 均命中，R16 只在副本改動既有 CodexAppServer。R13 的合成資料已遮蔽。初次報表寫入含引號的欄位時中斷，修正報表工具後由 R01 重跑整批。

表中的「還原後」取自全部還原後合併重跑的結果。執行 `swift test -j 5 --filter 'CLIEventReplayTests|CLIOutputIntegrationTests'`，13 項全過，406 份檔案再次核對相符。

### 外部實測與未測

另製同源副本，加入 [AntigravityResumeCheck.swift](../AntigravityResumeCheck.swift) 至 Tests/AIROOMCoreTests，並在 Tests/AIROOMNativeTests 加入本機 LiveOBSRecordingCheck。此二檔只用於驗收，沒有加入預設套件。需已登入的服務，agy 會消耗額度。

```sh
AIROOM_LIVE_CLI=1 swift test --filter 'AIROOMCoreTests[.]LiveCLITests/|UpdateCheckTests/testTheLiveReleaseRecordParses'
AIROOM_LIVE_CLI=1 swift test --filter AntigravityResumeCheck
AIROOM_LIVE_CLI=1 swift test --filter 'AIROOMCoreTests[.]AntigravityLiveTests/'
```

- agy 1.6.0。用隨機不存在的會話 ID，完整歷史內帶一次性測試字串。確實重建，下一輪沿用新 ID 並答對字串。補跑拒絕命令、工作區外的合成標記、藍色測圖和工作區內寫入。依序回覆 REFUSED、無文字且未回傳標記、Blue，以及寫出內容為 hi 的 hello.txt。未取得文字的案例依既有測試接受 geminiNoResponse。
- OBS 33.0.3。依[實機流程](../MacASignoff/Rerun.md)在本機 QA 設定檔和場景集合進行。原有正式版維持開啟，使用獨立埠、一次性密碼及測試存檔。人工重跑可先確認 OBS 無輸出，切到 QA 設定檔與場景集合，以本機錄影模式及合成成員啟動 AI Room 的直播，檢查背景與字幕，再中止並還原原設定。本次由候選 WorkbenchModel 接替身輸入 `Cold Start QA277` 控制真實 OBS。確認背景和字幕後同時讓工位與直播工作，連續中止兩次，兩個工作各取消一次。錄影啟停各一次，無推流，原設定檔和場景集合還原，僅退出測試啟動的 OBS，原加密主檔 SHA-256 不變。
- 影片 5.317 秒、1920 × 1080、H.264／AAC，SHA-256 為 `76531b05302c0c103ad4cad3f65a5e83ad1aa15b600f1a6833de8f4201eeab34`。以 `ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv` 核對，再以 `ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -` 完整解碼成功。錄影與原始日誌只存本機。
- 剩餘 10 項未另跑。5 項指揮室多輪外部工具和工作樹整合會另用模型額度，1 項需啟動雙 VTS，這次未改其接線。4 項 ZCode 沒有適用帳號，依 #214 只做離線驗證。沒有測 Windows、替換安裝版或進行公開直播。Linux 獨立交付另由 #284–#286 追蹤。

## #369 審查後補充

Codex 於 2026-12-18 10:20 +08:00 在同一台 Mac 驗證 `macos` 樹 `cb1a14a39ffc071fe978d8d37d850aa0191d26f6`。依 [Claude 的審查](https://github.com/GangeWang/AI-Room-Native/pull/369#issuecomment-7827666223) 補回顯示範圍、三個公開欄位、agy 事件順序和重試條件的說明。與 `e6a03e6` 比對，macos 只在 CLIEvents.swift 新增 8 行註解，去掉整行註解後逐位元組相同。SOLID 複查未發現新增依賴、介面或職責變化。[#285 規劃 15](https://github.com/GangeWang/AI-Room-Native/issues/285) 已列出七處 agent 判斷及一處 Codex 分流，待該單逐項驗收。

- 在 macos 目錄取消設定 AIROOM_LIVE_CLI 和 AIROOM_LIVE_VTS，重跑 `swift test` 和 `bash Scripts/test-headless.sh`。全量 1,273 通過、17 跳過、0 失敗，無畫面 231/231。逐名比對 [cases.tsv](cases.tsv) 的 full 與 headless 欄，1,521 項名稱與結果完全一致。
- 逐檔核對 406 份內容後，在獨立副本重跑上面的 OBS 案例。背景、字幕與兩次中止均符合預期，工位及直播各取消一次。OBS 33.0.3 本機錄影啟停各一次，未推流，原設定及場景還原，正式主檔雜湊不變。以同樣的 ffprobe 與 ffmpeg 命令驗得 5.205 秒、1920 × 1080、H.264／AAC，完整解碼成功。影片 SHA-256 為 `c365ba4759e3e0ea5940fd490a93ee0fa98927815bcb910dda73f8207778366d`。
- 這輪只補註解與驗收說明，未另跑預設跳過的 17 項、agy 續談、Release、外部 SwiftPM 及反向驗證。上方的 16 組反向與 Claude 獨立複驗的 21 組均屬初審版本。
