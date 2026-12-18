# #286 規劃 17　共用 Core 的獨立建置與測試

Codex 在台灣時間 2026-12-18 至 19 日執行。基準為 #385 合併點 `ed1b40001d3cacb7676a28cf846bfac45adaca98`。**Mac 與 Linux 的全量測試通過。Windows 原生 Debug、Release 的 Core 和 Debug 測試目標編譯成功，但全量測試未通過。** Windows 接入前須先核對 [#388](https://github.com/GangeWang/AI-Room-Native/issues/388) 工作樹邊界。#286 保留至規劃 18 的雙宿主交付驗收。

[具名結果](cases.tsv) · [Windows 失敗與跳過清單](windows.tsv) · [反向操作與結果](reverse.tsv) · [編譯、連結和錄影](builds.txt) · [Windows 分組參數](windows-filters.txt)

## 實測範圍和版本

| 主機 | 從乾淨目錄實跑 | 最終結果 |
|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Apple Swift 6.4 | 主套件、無畫面重播、Release 專項、SwiftPM 外部消費端、CLI、真實 OBS | 全量 1,361 通過、17 跳過、0 失敗。獨立無畫面 322/322。Release 專項 254/254，最後再補跑 25 項。 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1，tmpfs | 共用模組、測試、Swift Crypto 3.15.1、AIROOMFiles 和 Linux C 介面 | Core Debug 和 Release 成功。全量 948 通過、9 跳過、0 失敗。AIROOMFiles 另跑 36/36。 |
| Windows 11 Pro x86_64 MSVC，Swift 6.4.3，Git 2.55.0.windows.3，NTFS | 共用模組、測試、Swift Crypto 3.15.1、WinSDK，原生 Git 子程序 | Core Debug 和 Release 成功。全量 801 通過、76 跳過、80 個測試失敗，退出碼 1。AIROOMFiles 另跑 36/36。 |

兩台非 Mac 主機都使用相同的 334 檔案，共用原始碼、測試、固定測資與腳本，不傳 App、Apple 目標、CLI 入口和編譯產物。傳送前後比對壓縮檔 SHA-256，建立及清理各自的臨時目錄。Mac 全量、反向和 OBS 分開建置，逐檔核對 477 個 macos 檔案。乾淨目錄指沒有舊建置產物，保留主機既有開發工具和套件下載快取。

- 第一版 `macos` Git 樹為 `155e18e576031697b8ae9927cda0db8b34df05ec`。三平台全量、Release、21 次反向、套件與 OBS 實測均依此版本。Windows 全量第一輪 797 通過、76 跳過、84 個失敗。
- 最後一版 `macos` Git 樹為 `6da3704e5ae34aa3441d97d616f6b626f37d4769`，可用 `git rev-parse HEAD:macos` 核對。只改 AttachmentImporterTests、ExportFixture、FilePublicationTests、ProtectedWriteTests 四個測試檔，正式產品、其他測試、腳本及工作流程相同。三台在原建置目錄更新並重跑全量，Mac 另跑無畫面及相關 Release。Windows 四項由失敗改為通過，其餘結果相同。OBS、反向、外部消費端及非 Mac Release 未因這四份測試檔再跑一次。
- [逐項結果](cases.tsv) 的 `base-full` 是本輪重新執行合併點的 1,344 通過和 17 跳過。`full`、`headless`、`linux`、`windows-all` 是第一版，`last-full`、`last-headless`、`linux-final`、`windows` 為最後一版。`windows-final` 指第一版的 556 項分組複測，並非全量。`windows-list` 記錄 SwiftPM 實際列出的案例。`-` 表示該批未跑。不同批次會重複相同案例，請勿加總。
- 比對 [#385](../Media285/cases.tsv) 的 1,692 筆及 [A 段](../ABaseline/cases.tsv) 的 1,508 筆，Mac 全量加無畫面現共 1,700 筆，既有名稱和結果都相同。新增四項 CorePortabilityTests 在兩個目標各跑一次。五份 A 段測資 SHA-256 都未變。

## 程式與自查

| 檢查項 | 做法及取捨 |
|---|---|
| Git 序列化 | Linux 基線在 CommandGit 找不到 DispatchSerialQueue。[GitSerialExecutor](../../../macos/Sources/AIROOMCore/CommandGit.swift) 用同一條序列 DispatchQueue 執行 Swift 的工作。每一組 CommandWorktree 和 OwnerRepository 共用同一個執行器，避免 Git 操作互相重疊，保留建立工作區時的 assumeIsolated 呼叫。兩方交錯 24 次，最高同時執行數為 1。 |
| Foundation 數字 | Windows 基線在 AccountQuota 的 CoreFoundation 停止。[JSONNumber](../../../macos/Sources/AIROOMCore/JSONNumber.swift) 統一辨別 Foundation 橋接的布林型別，用在額度、重設時間及讀檔位移。實測 true、false、0、1、12.5、負數、小數、字串及 null。原本的百分比、重設時間和整數非負位移規則保留。不同 Foundation 實作仍需跑這些橋接測試。 |
| 產品與測試相依 | [SwiftPM 圖譜檢查](../../../macos/Scripts/check-core-graph.py) 檢查共用目標、各測試、兩個本地套件及 Mac 的各產品。Mac 的系統語音、PDF、儲存、舞台留在宿主，正式 body 主動選用語音。Mac 無畫面重播在另一份不含上述宿主的原始碼建置，重新查相依與連結。Linux CI 移除允許失敗，必須建置 AIROOMCore 並執行全套測試。 |
| 測試相容性 | 原先 VTS 的 XCTest 匯入跟著 Mac 條件一起消失。現在兩個非 Mac 主機均可重播替身，專用埠檢查和實機啟動仍由 Mac 執行。Linux 使用正確的 socket 型別和明確建立的測試連結。Windows 在記憶體連線上跑相同指揮室驗證，同時檢查缺少本機監聽和非阻塞輸入時會拒絕。沒有新增跳過。 |

依 SOLID 逐項自查。SRP 和 DIP 上，數字辨識和 Git 排程各有一個具體責任，保留 GitRunning、傳輸和檔案服務的注入點。原有呼叫介面未擴張，真實服務及替身遵循同一合約。OCP、LSP、ISP 對照既有呼叫與測試，沒有為了建置成功加入假的正式服務。比較 `ed1b400` 的產品差異僅 AccountQuota、CommandGit、CommandWorktreeReader 和新增的 JSONNumber。沒有改存檔、授權、命令參數、檔案寫入格式或交付次數。架構、行數和 WorkbenchModel 預算通過。Windows 尚有下述落差，未宣稱完成 #308 的整串核驗。
## 重跑方式

從版本根目錄進入 `macos`。第一次驗證用不帶任何 .build 的新副本。Mac 在合併點和候選都跑 `swift test -j 6`。下列額外命令在候選上實跑。

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift build -j 6 --target AIROOMCore
swift test -j 6
focus='CorePortabilityTests|NativeVTSTests|CommandWorktreeReaderTests|CommandWorktreeGitTests|CommandHubTests|AgentSessionInputTests|CommandWorkerRunTests|InterruptedMaterialTests|AttachmentImporterTests|ProjectFlowCoordinatorTests|ReviewFixesTests|GitProcessRunnerTests|PortableMediaTests|AttachmentInspectionTests|GeneratedImageTests|ScheduleAndReferenceTests|CLIExecutorRoutingTests|PDFPageScaleTests|CodexPDFTests|ZCodeInputTests|ZCodeResumeTests|LiveStageSetupTests|PlatformServicesTests|LiveStageDirectorTests|ArchitectureBudgetTests|VTubeStudioClientTests|VTubeStudioLauncherTests|LiveCueParserTests|OBSShowDirectorTests|LiveStageSettingsTests|LiveSessionTests|LivePresentationTests|OBSTests|LiveBodyToolTests'
swift test -j 6 -c release --filter "$focus"
swift test --package-path Packages/AIROOMFiles -j 5
swift test --package-path Packages/AIROOMCrypto -j 5
bash Scripts/test-material.sh
bash Scripts/test-workspace.sh
bash Scripts/test-execution.sh
bash Scripts/test-media.sh
python3 ../docs/verification/Execution285/companions.py debug release
bash Scripts/test-headless.sh
for cfg in debug release; do
    bash Scripts/test-companions.sh "$cfg"
    bash Scripts/test-swiftpm-consumers.sh "$cfg"
    otool -L ".build/$cfg/airoom-body"
    otool -L ".build/$cfg/airoom-command"
done
# 最後四個測試檔更新後再跑
swift test -j 6
swift test -j 5 -c release --filter 'ProtectedWriteTests|FilePublicationTests|AttachmentImporterTests|InterruptedMaterialTests'
bash Scripts/test-headless.sh
```

Mac 檔案 36、加密 3、附件 15 和跨程序鎖、工作區 23、執行 8、媒體 7 都通過。兩種組態各自用 SwiftPM 外部客戶端驗 129 個雙語鍵、跨產品 API 及 Mac 組裝。另建兩個不帶完整 Core、PDF、App 或語音的獨立 CLI。正式 body 仍連 AVFAudio，command 直接連結的系統框架只有 Foundation。body、command、worktree 三種模式各跑兩次，核對啟動、工具清單、ping、拒收及退出。

Linux 在原生 Swift 工具鏈用以下命令。初次全量有一項失敗，CommandWorkerRunTests 假定系統暫存路徑必定有 `/var` 別名。改為測試自己建立指向實際目錄的連結後，同時檢查兩種路徑，重跑兩輪完整套件都過。

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift package describe --type json
swift build --target AIROOMCore -j 6
python3 Scripts/check-core-graph.py
swiftc -frontend -emit-imported-modules Tests/AIROOMCoreTests/*.swift
swift test -j 6
swift test --skip-build list
swift test --package-path Packages/AIROOMFiles -j 5
swift build -c release --target AIROOMCore -j 5
```

Windows 在 PowerShell 下用已設定的 Swift 工具鏈和 NTFS 測試目錄。SwiftPM 列出 957 個測試，實際都取得狀態。分組參數見 [windows-filters.txt](windows-filters.txt)，一次使用一行的第二欄。過長的單一篩選曾讓 SwiftPM 回報 Windows 錯誤 206，拆成七組後能執行。全量不指定篩選。

```powershell
Set-Location macos
$env:AIROOM_LIVE_CLI='0'
$env:AIROOM_LIVE_VTS='0'
$env:AIROOM_TEST_FILESYSTEM='NTFS'
$env:AIROOM_TEST_GIT=(Get-Command git.exe).Source
swift package describe --type json
swift build --target AIROOMCore -j 6
swift build --build-tests -j 8
swift test --skip-build list
swift test --package-path Packages/AIROOMFiles -j 6
swift build -c release --target AIROOMCore -j 8
swift test --skip-build
```

## Windows 全量結果的解讀

Windows 分組初測 556 項有 22 項失敗，當中以下五項調整測試資料後通過。同組再測 538 通過、1 跳過、17 失敗。隨後執行兩次未篩選全量，數字見上。最終 80 個失敗案例中合計有 130 個錯誤報告，同一案例可以有多個失敗斷言。這 80 個案例在 Mac 和 Linux 逐名皆通過。由於合併基線無法在 Windows 編譯完整 Core，沒有可用的 Windows 全量基準，不能據此把所有失敗都判定為既有或新增。

- 資料夾回滾驗證要保留 NTFS 的常駐鎖檔。只在進入附件鎖的目錄明列 `.airoom-material.lock`，仍逐項檢查整份檔名清單。初測修正附件匯入一項，第一次全量後另修正寫入與發佈四項。
- 中斷復原模擬要能覆蓋目的檔。Windows 的 C rename 回報 -1，改用實際發佈服務後核對來源消失、內容和新舊附件。
- 用分享限制使收據可讀但刪除失敗，驗證錯誤類別和解除後重試。用普通檔案暫佔測試目錄父層的位置，驗證不能檢查副本時拒絕刪除、保留記錄和原稿。既有 Mac/Linux 權限案例仍在。
- 圖片讀取先嘗試限制分享，仍能讀到圖片，留下實際失敗紀錄。改用 LockFileEx 鎖住第一個位元組後，核對讀取失敗分類及沒有寫入。這五項所屬的 71 項專測全部通過。

| 追蹤 | 失敗案例 | 觀察和後續 |
|---|---:|---|
| [#388](https://github.com/GangeWang/AI-Room-Native/issues/388) | 6 | 工作樹的連結邊界、遮蔽和 Git 目錄識別。Windows 宿主接入前必須先確認拒絕條件，不能把編譯通過視為可安全啟用。 |
| [#386](https://github.com/GangeWang/AI-Room-Native/issues/386) | 70 | 程序、指令稿、Git、執行檔查找、直播工具和本機通訊等同類案例。部分測資硬編 Unix 路徑，部分能力尚無 Windows 宿主。歸類依案例責任，未逐個確認根因。 |
| [#387](https://github.com/GangeWang/AI-Room-Native/issues/387) | 1 | 桌面程式連結收到既有磁碟機路徑時回報 invalidDirectory。 |
| [#389](https://github.com/GangeWang/AI-Room-Native/issues/389) | 3 | 工作副本復原及登入指令檔檢查依賴 Unix 權限值，未驗證 Windows ACL。 |

Mac 預設跳過 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、真實 ZCode 4，合計 17。Linux 的 9 項是 Antigravity 4、工作樹沙箱 2、外部模型目錄 2 和線上發行 1。Windows 另有指揮室引擎 34、交付 17、Git 工作樹 16 項固定查找 /usr/bin/git 而跳過，合計 76。Windows 有安裝 Git，ExecutionAdapterTests 已實跑原生 git.exe。沒有用真實模型帳號、登入 ZCode、操作真實 VTS、測 ReFS 或 .NET App。編譯有既有未使用回傳值等警告，未將警告列為通過案例。

## 反向驗證和還原

[逐項表](reverse.tsv) 記錄 21 個改動、指定測試或相依檢查、原因、實際斷言和還原結果。原文欄與暫改欄的 `\n` 表示換行，(remove) 表示移除該段。只改副本，逐項還原檔案後再執行下一項。命中標準是指定案例確實失敗或檢查器明確報出錯誤相依。單純無法編譯、逾時或沒有跑到案例不計。

1. Mac 改動前後都執行 `python3 Scripts/check-core-graph.py` 以及以下指令。兩次都是 94/94，圖譜相同。R01–R13 用逐項表的類別與方法篩選。R08 使兩個 actor 使用不同執行器，最高同時呼叫由 1 變 2。R12 把啟動順序倒過來後實際拋出 portNeverOpened(8002)。R14–R17 每次修改 Package.swift 並重跑圖譜檢查，分別抓到 Core 間接帶入語音、指令橋帶入程序、測試帶入 App、身體 CLI 帶入 Git。
2. Linux R18–R19 用 `swift test -j 4 --filter CorePortabilityTests` 確認原始和還原後各 4/4，暫改時只篩選指定方法。Windows R20–R21 首次單一方法測試無建置輸出，停止這次執行後，每一輪改用 `swift build --build-tests -j 8`，接著 `swift test --skip-build --filter CorePortabilityTests`。確認建置成功、布林及位移案例各自如期失敗，還原後 4/4。兩台均重新核對 334 份檔案雜湊。

```sh
swift test -j 4 --filter 'CorePortabilityTests|CommandWorkerRunTests|CommandHubTests|ArchitectureBudgetTests|CommandWorktreeReaderTests|NativeVTSTests|AttachmentImporterTests|InterruptedMaterialTests|ScheduleAndReferenceTests|ProjectFlowCoordinatorTests|VTubeStudioLauncherTests|LiveHotkeyMatcherTests|AgentSessionInputTests'
```

## OBS 本機錄影

使用 [#385 已提交的實測程式](../Media285/LiveOBSRecordingCheck.swift) 和[相同的隔離步驟](../Media285/README.md#mac-裝置驗證)。從乾淨副本將該檔複製至 `macos/Tests/AIROOMNativeTests/`，在 macos 執行 `swift build --build-tests -j 3`，提供四個專用的 OBS 環境變數後執行 `swift test --skip-build --filter LiveOBSRecordingCheck`。不要使用正式直播設定，已有輸出時不要執行。

OBS 33.0.3 初次啟動無法建立 Metal 裝置，確認無輸出且正常結束逾時後只終止本次測試程序。重開選正常模式。候選版的 WorkbenchModel 接受合成回覆 Cold Start QA277，建立背景及字幕，開始本機錄影，兩次全部中止。工位和直播各取消一次。實際錄影開始和停止各一次，無對外推流。ffprobe 得到 H.264 1920 × 1080、AAC、5.250 秒。`ffmpeg -v error -xerror -i "$movie" -map 0 -f null -` 解碼全部串流成功。場景集合和設定回復，測試 OBS 已退出，原加密存檔雜湊相同。錄影只在本機，SHA-256 見 builds.txt。

以上是 Codex 實測和自查。本頁不代簽其他驗收者，也不將 GitHub Actions 計入本機結果。Linux CI 的版本、建置和測試結果以本 PR 的執行日誌為準。規劃 18 的完整雙宿主對照及 #306、#307、#308 仍待後續處理。
