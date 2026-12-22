# B 段總驗收前的五項修正

最新結果見 [1050 複審修正與測試](Followup1050.md)。以下依序保留 1046 及 1048 當時的行為與實測。

Codex 於 2026-12-21 至 12-22（台灣時間）執行。基底是 [#414 合併點 7883ff5](https://github.com/GangeWang/AI-Room-Native/commit/7883ff5d9625806b805743bc868ded4e4567e7dd)，受測程式為 [4c63d77](https://github.com/GangeWang/AI-Room-Native/commit/4c63d77a29b65f99d401f54d2b84069947fa6b0c)，`macos` 目錄的 Git tree 為 `f87ec3c924b186fef333fc4aeba02352419a6b16`。這份紀錄只涵蓋五項修正與回歸測試。#307 的整輪 Mac 實機流程和 #308 的不變量核對延到修正合併後，用同一個最終版本再做。#372 保留原有跨版紀錄，另待覆核。

以下各節描述 4c63d77。#384、#417、#411 後來由 7aec2f2 補修，行為有變的地方以文末[驗收後補修](#驗收後補修)為準。

## 實際執行結果

[逐名清單](cases.tsv)列出 1,488 個不同測試名稱。橫線表示該目標無此案例，`skipped` 才是有列入且跳過。同名的兩個 Mac 重播套件以模組區分。比較對象是 [#414 受測版 1043](../MacQuitSixth414/README.md) 的四份 XCTest 原始紀錄。逐平台比對完整測試名和結果，沒有舊案消失或狀態改變。另有測試在同名方法內新增斷言。

| 環境 | 通過 | 失敗 | 跳過 | 比 1043 新增 |
|---|---:|---:|---:|---:|
| macOS 27.3 arm64，Xcode 27.0，Apple Swift 6.4 | 1,467 | 0 | 17 | 11 |
| Mac 獨立無畫面宿主 | 373 | 0 | 0 | 0 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1 | 1,010 | 0 | 9 | 8 |
| Windows x64 NTFS，Swift 6.4.3，Git 2.55.0.windows.3 | 855 | 75 | 76 | 7 |

- Windows 全量退出碼 1。所有失敗均已列在[前輪清單](../MacQuitSixth414/exceptions.tsv)，#386 有 66 項、#387 有 1 項、#388 有 6 項、#389 有 2 項。另有 67 個專案交付、引擎及 Git 工作樹測試檢查固定 Unix Git 路徑而跳過，環境有安裝 Git。Windows 本輪測共用 Swift 程式，未跑舊 C# 畫面或 ReFS。
- 三端各有 9 個明確要求連外或實際 CLI 的測試未啟用。Mac 另有 3 個實際指揮和工作室案例、4 個 ZCode 和 1 個雙 VTS 案例。未用正式帳號、未啟動付費模型、未對外推流。實機操作範圍見下文。
- Linux、Windows 各以 SSH 在獨立暫存目錄解包 353 個檔案，核對封包摘要、4 個代表檔及本地清單全部摘要。另跑同一篩選，Linux 37、Windows 24 項全過。Linux release Core、目標相依圖與重播案例檢查通過。Mac 兩項檢查、SwiftPM debug 和 release 的產品、獨立目標、雙語 129 鍵與 Apple 儲存客戶端均通過，Package.resolved 未改。已清除兩台機器本輪的四份暫存編譯目錄。
- 這些數字來自 Codex 的本機及遠端執行。CI 以 PR 當前的 Checks 為準，未計入他人複驗。這輪沒有重簽整段驗收。

### 重跑方式

在受測 commit 的 `macos/` 執行，保留各次完整 stdout 和 stderr。全量以 XCTest 每一個結案事件計數，同時涵蓋 Native 與 Core，不能只取末尾一個套件的統計。

```sh
# Mac
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5
list="$(mktemp)"
swift test list --skip-build > "$list"
bash Scripts/check-replay-cases.sh "$list" AIROOMCoreTests
python3 Scripts/check-core-graph.py
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh debug
bash Scripts/test-swiftpm-consumers.sh release
git diff --exit-code HEAD -- Package.resolved

# Linux，獨立工作目錄
swift package clean
swift test -j 5
swift test list --skip-build > list.log
python3 Scripts/check-core-graph.py
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift build -j 5 -c release --target AIROOMCore
```

```powershell
# Windows，新的 NTFS 測試目錄
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test list --skip-build
```

兩台另跑 `swift test --skip-build --filter "OBSAudioRefreshTests|CLIPlatformTests|LoginFolderTests|ProfileHomeTests|LoungeRoomEngineTests|AccountProbeTests"`。分開記錄全量與篩選的退出碼。

## 安裝版實測

Mac 使用 `./Scripts/package-app.sh` 產出的 0.6.0（1046），暫裝於正式路徑。以獨立的應用程式支援目錄、合成存檔和測試場景啟動。Computer Use 操作畫面，測試工具提供合成輸入、檔案核對及 OBS 監測（`InstalledRecording236/testRealOBSRecordsAndStopsThroughAIROOM`）。結束後復原 0.6.0（1024，eae06e0），原 41 個檔案摘要與簽章均核對通過。原使用者主檔摘要未變，測試用 AI Room、OBS 都已結束。

### #417 先開 OBS 的收音

在 macOS 27.3、OBS 33.0.3 下，保留已有的「AI Room 聲音」來源，種類 `sck_audio_capture`、模式 1、目標 `dev.airoom.native`。在 1043 開啟內建語音，先開 OBS 的兩段 16.650、14.384 秒解碼後全部為零。反過來先開 AI Room 的 19.242、13.610 秒都有聲音。另有一次關閉語音的對照，未拿來判定故障。

1. 先備份設定，載入 QA 場景，確認只擷取指定應用程式。前兩輪讓 OBS 先載入來源再啟動 AI Room。最後一輪先啟動 AI Room 再開 OBS。每輪關閉測試程序後重開。
2. 用兩位合成成員的測試直播，開啟內建語音，由 AI Room 控制開始及結束本機錄影。確認字幕事件、場景切換、OBS 啟停紀錄與輸出檔。三輪各有字幕、一次錄影開始與一次結束，推流次數都是零。
3. 逐段以 ffprobe 核對 H.264 1920×1080、AAC 48 kHz 雙聲道，ffmpeg 嚴格解碼影音，再解出原取樣率的有號 16 位元 PCM，跨左右聲道計數。預期有非零聲音。數值可排除全程靜音，音質與逐字內容沒有另做聽寫評分。

| 先啟動 | 秒數 | 非零樣本數 / 全部樣本 | 絕對峰值 |
|---|---:|---:|---:|
| OBS | 12.984 | 585,220 / 1,240,960 | 25,529 |
| OBS | 13.184 | 584,492 / 1,259,392 | 25,490 |
| AI Room | 14.917 | 585,448 / 1,425,280 | 25,523 |

[逐段雜湊與軌道資料](recordings.tsv)可供本機對照。錄影和完整 OBS 設定不入庫。對單一檔案可執行下列指令。

```sh
ffprobe -v error -show_streams -show_format -of json "$file"
ffmpeg -nostdin -v error -xerror -i "$file" -map 0:v:0 -map 0:a:0 -f null -
ffmpeg -nostdin -v error -xerror -i "$file" -map 0:a:0 -f s16le - |
  python3 -c 'import array,sys; a=array.array("h",sys.stdin.buffer.read()); print(len(a)-a.count(0),len(a),max(map(abs,a)))'
```

OBS 每輪原設定檔和場景集合均切回。三輪相較當次啟動前的 12 檔逐位元相同數為 9、11、12。相較最初基準，兩個場景預覽縮放與視窗幾何、停駐面板有變動。退出 OBS 後核對並還原三檔，最終 12/12 相同。

實作由 Mac 注入 bundle ID。僅在來源名稱、型別、模式、應用程式全相符且查得錄影和推流都未啟用時，查數字屬性 `type`，確認支援模式 1，再用空設定及 `overlay=true` 刷新。沒有重寫音量、靜音或擷取目標。測試替身另核對桌面、不同來源、其他 app、已有錄影或推流、等待期間中止及警告。OBS 版本或不同來源外掛的刷新行為仍需各自驗證。

### #418 退出期間重新啟用

- 合成資料夾可寫時先建立基準，當日開啟過工作台後只把該資料夾從 0700 改為 0500。在嘴型欄修改並關閉首次存檔提醒，按 ⌘Q、取消，重複一次。兩次都回到原欄位，未存標記仍在，無新寫入提醒。還原 0700 再退出重開，讀到 `MouthxyzOpen`。
- 另一次啟動，工位輸入 `seed30` 觸發寫入失敗，保留提醒，從選單結束並取消。原提醒連臨時檔名都未變。關閉它再按 ⌘Q 並取消，工位仍聚焦、文字相同、沒有多出提醒。兩案不可寫期間主檔摘要、修改時間及事件紀錄摘要不變。
- 恢復 0700，貼上 `k` 隨即 ⌘Q。兩次工具呼叫合計約 154 ms，這是操作耗時。新程序讀回 `seed30k`，主檔摘要和時間改變，事件紀錄摘要不變。使用桌面自動化，沒有將這次記為真人鍵盤或輸入法驗收。
- 同日啟用不再多寫每日開場。自動測試另模擬跨日，恢復可寫後會存下新日且解除存檔失敗狀態。

## 附件與目錄

- **#384** 在 Mac 用 `chart.png` 的 0、8、32 位元組前綴、PNG 假裝成 JPG、損壞的 GIF 和 WebP 建立 ZCode 輸入，預期都在送出前失敗，實際相符。完整 PNG、大寫副檔名、JPEG、GIF 和 WebP 通過。保留可讀、鎖定和壞掉的 PDF 案。來源寬高必須為正，整數除法檢查總量不超過 6,400 萬像素。上限測的是數值邊界，不配置巨圖。首幀用最長邊 64 的縮圖解碼，不取內嵌預覽。這個上限會拒收超大圖片，未逐幀檢查動畫，也沒有量測所有格式解碼器的峰值記憶體。
- **#411** 三平台的 `ProfileHomeTests` 測明確路徑、缺值、相對路徑、空白與有資料目錄，以及越界來源。預設讀取沿用 CLI 探測使用的絕對 HOME 或 USERPROFILE，無有效值才回到系統個人目錄。額外在 Mac 以 [HomeDefaults.swift](HomeDefaults.swift) 覆蓋省略參數的真實預設呼叫。令 Foundation 個人目錄指向合成的 account，HOME 指向另一個 selected。account 含合成人格、記憶、模型名及不可讀的登入格式標記，selected 先留空再寫不同內容。兩輪均只取 selected，明確傳入 account 仍讀 account。未讀真實 ZCode 憑證或驗證線上登入。
- **#403** Linux 修正前，同一行程連讀兩次 `defaultFolder` 得到兩個 UUID。修後重用一個隨機目錄，連續為合成的 `/fixture/login` 產生兩次 Codex 登入腳本，路徑、內容、目錄與檔案權限 0700 皆符合預期。沒有執行腳本。測試清除自身產物。這次限制每行程只產生一個預設目錄，未增加跨行程刪除政策，既有使用者登入資料夾不動。

### 在 Mac 重跑 #411 的預設路徑檢查

從 PR 工作樹根目錄執行。使用獨立目錄，不修改原工作樹。[外部執行器](homecheck.py)只從外部依序呼叫兩次單一 XCTest。測試會先確認 Foundation 與 HOME 指向兩份合成資料。測試程序不符、編譯失敗或未跑到指定斷言都不算反向通過。下方是使用相同原始碼的重建步驟，本輪使用已建好的隔離副本並在還原後逐檔比對 Sources 和 Tests。

```sh
set -eu
root="$PWD"
scratch="$(mktemp -d)"
git archive 4c63d77 macos | tar -xf - -C "$scratch"
cd "$scratch/macos"
for f in MemberLife ZCode; do
    git -C "$root" show "7883ff5:macos/Sources/AIROOMCore/$f.swift" > "Sources/AIROOMCore/$f.swift"
done
python3 "$root/docs/verification/BPreflightFive/homecheck.py" before
for f in MemberLife ZCode; do
    git -C "$root" show "4c63d77:macos/Sources/AIROOMCore/$f.swift" > "Sources/AIROOMCore/$f.swift"
done
python3 "$root/docs/verification/BPreflightFive/homecheck.py" after
```

## 反向驗證

下列八項各在 Mac 的隔離副本只改一處，在 `macos` 執行 `swift test -j 4 --filter 類別/方法`。每次只跑表中一案。逐次檢查確實執行該方法且報錯，還原後用相同命令重跑。完成後 `Sources`、`Tests` 皆與 4c63d77 一致。

| 單號與刻意改動 | 實際失敗的測試 | 失敗原因 | 還原後 |
|---|---|---|---|
| #417 略過開場音源刷新 | `OBSAudioRefreshTests/testReloadsOnlyAIroomAudioWithoutOverwritingSettingsBeforeSceneSwitch` | 只觀察到切換場景，少了模式列舉和更新 | 通過 |
| #417 移除應用程式識別碼比對 | `OBSAudioRefreshTests/testSkipsDesktopCustomAndAlreadyActiveOutputs` | 對其他應用的來源也發出請求 | 通過 |
| #417 等待列舉後只檢查連線，不判斷停止 | `OBSAudioRefreshTests/testStopDuringDiscoveryDoesNotRefreshOrSwitchScene` | 已停止仍發出刷新 | 通過 |
| #417 僅要求清單存在 | `OBSAudioRefreshTests/testUnsupportedCaptureModeNeverRetargetsTheInput` | 不支援模式 1 仍刷新且漏警告 | 通過 |
| #417 吞掉來源刷新錯誤 | `OBSAudioRefreshTests/testAudioRefreshErrorIsVisibleAndDoesNotRetargetTheInput` | 預期輸入更新警告卻收到空值 | 通過 |
| #418 取消同日免存判斷 | `WorkbenchEnvironmentTests/testCancellingQuitDoesNotReportAnotherFailureOnActivation` | 空提醒多出寫入錯誤，原有提醒也被替換 | 通過 |
| #384 換回舊檢查，保留尺寸函式供測試編譯 | `AppleAttachmentInspectionTests/testDecoderIdentifiesPNGAndDistinguishesLockedDocuments` | 32 位元組被認成 image/png | 通過 |
| #384 移除像素上限，只看正值 | `ImageInputTests/testBoundedDecodingRejectsOverflowAndInvalidDimensions` | 8001×8000 與 Int.max 邊界被接受 | 通過 |

另外兩組分開計算。#411 在上述隔離副本將 MemberLife、ZCode 兩檔換回 7883ff5，`HomeDefaults/testTwoHomes` 兩次均因讀到 account 資料等差異各失敗 8 個斷言，恢復後各 0 失敗。#403 是 **Linux 實機修前與修後對照**，保留測試、用原來的目錄實作跑 `LoginFolderTests/testDefaultLoginFolderIsStableAcrossRequests` 得路徑不符，修後同名案和實際寫入案都通過。

### 過程中的異常與複查

- 未發布的音源原型曾查應用程式清單，OBS 33.0.3 在錄影前異常退出。報告有 obs-websocket 的 EXC_BAD_ACCESS，未單獨證明根因。捨棄該版本並還原設定，提交版只查數字模式，三次正式錄影均完整結束。
- 最初的隔離目錄測試誤讓 XCTest 啟動自身，已停止衍生程序並清除該次合成目錄。改成單一外部驅動，兩個案例依序執行。反向測試在準備時曾有替換位置失效及拿掉尺寸函式導致編譯失敗，均已修正重跑，不計為有效失敗。
- 靜態複查涵蓋修改前後的分支、停止時序、預設參數及介面。Mac 的應用識別碼由 Native 注入，現有 public 建構入口保留，Core 仍使用可替換的 OBSControlClient。圖片解碼留在 Apple 目標，儲存結構未變。變更檔案均在產品 800 行、測試 1,200 行內，未改 WorkbenchModel 成員或 Windows 尺寸基線。尚未透過不同 OBS 版本或舊版 Windows UI 證實相同行為。

## 驗收後補修

Claude 於 2026-12-22（台灣時間）執行，受測程式為 [7aec2f2](https://github.com/GangeWang/AI-Room-Native/commit/7aec2f28cc9eccf69c6061918c41d7f68659a924)，起點是 1bc393e。原因見 [#419 驗收留言](https://github.com/GangeWang/AI-Room-Native/pull/419#issuecomment-7931916889)。

### 改了什麼

- **#384** ImageIO 會把截斷的 PNG、JPEG 回報為完整，缺的部分以空白補上，因此縮圖解碼擋不住。新增 `ImageContainer`，沿 PNG、JPEG、GIF、WebP 的區塊走到結尾，缺一段就拒絕。單張 GIF 只缺結尾 1 個位元組時像素完整，仍接受。損壞、超過 6,400 萬像素、類型不符改為三種不同說明，原本都顯示「不支援的檔案類型」。
- **#417** 不再因錄影或推流已啟用而略過刷新。這個來源只收 AI Room 自己的聲音，刷新時也還沒有人說話。
- **#411** 生圖收件改讀 `HOME/.codex`。Codex 子程序不會收到 `CODEX_HOME`，所以也不再參考它。

### 測試結果

逐名比對 1bc393e 與補修版，沒有案例由通過變失敗。`testSkipsDesktopCustomAndAlreadyActiveOutputs` 因行為改變而拆成兩個測試，其餘是新增。

| 環境 | 通過 | 失敗 | 跳過 | 新增 / 移除 |
|---|---:|---:|---:|---:|
| macOS 27.3 arm64 | 1,474 | 0 | 17 | 8 / 1 |
| Mac 獨立無畫面宿主 | 374 | 0 | 0 | 1 / 0 |
| Linux x86_64 | 1,014 | 0 | 9 | 5 / 1 |
| Windows x64 NTFS | 857 | 75 | 76 | 3 / 1 |

- Windows 的 75 個失敗與補修前逐名相同，屬 #386 至 #389。
- Linux、Windows 跑的是 d28ff88，與 7aec2f2 只差 `ImageContainer.swift` 和 `ImageInputTests.swift`。兩檔只在 Apple 平台編譯。
- Mac 相依圖、重播清單、SwiftPM debug 與 release 通過，Package.resolved 未變。Linux workflow 的 12 個步驟通過。
- 反向驗證逐一改壞 16 處，每處都有測試失敗，還原後通過。涵蓋容器檢查、錯誤分類、錄影與推流中刷新、等待期間斷線、生圖目錄和預設家目錄。
- 另以本機系統與 App 內建的 3,998 張 PNG、JPEG、GIF、WebP 比對 `ImageContainer`，沒有誤擋。各截成 30%、60%、95% 共 11,994 份，只有 1 份仍被接受。該檔的 `IEND` 之後另有 18,249 位元組雜訊，截斷點落在雜訊內，圖片本身完整。

### OBS 實機

OBS 33.0.3，合成成員與隔離設定，沒有推流。設定檔每輪結束後 12/12 還原。

| 版本 | 先啟動 | 錄影 | 秒數 | 非零樣本數 / 全部樣本 |
|---|---|---|---:|---:|
| 1046 補修前 | OBS | 先手動錄影 | 20.084 | 0 / 1,920,896 |
| 1048 | OBS | 先手動錄影 | 20.350 | 274,212 / 1,947,520 |
| 1048 | AI Room | 先手動錄影 | 14.917 | 273,840 / 1,425,280 |

以同樣 OBS 程式碼的補修前期封裝，另跑先手動錄影和由 AI Room 開錄各一次，也都有聲音。錄影進行中連續刷新 150 次，耗時 17.0 秒，單次最長 118 毫秒，OBS 沒有崩潰，錄影持續且可完整解碼，來源設定不變。這一輪沒有人說話，所以錄音為零，不能當作收音的證據。

### 沒有測的

- 推流中刷新只有自動測試，沒有實際推流。
- 區塊長度完整、但壓縮資料中間損壞的圖片不在檢查範圍。
- 沒有用真實 Codex 帳號生圖。
