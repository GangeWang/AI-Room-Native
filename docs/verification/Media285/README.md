# B 段 #285 規劃 16　隔離媒體及平台服務

Codex 於 2026-12-18 實測，基線為 #383 合併點 `01d690a32376214c19e436bf9d2e6a5368622ebf`。候選版以 `git rev-parse HEAD:macos` 核對 `9808c0b79cae88024c92899b94fa072e5a6b4b82`。本頁只記錄我執行的檢查。GitHub CI 和其他人的審查另計。

[逐名結果](cases.tsv) · [反向驗證](reverse.tsv) · [裝置與獨立診斷](devices.txt) · [連結、目標圖與編譯結果](builds.txt)

**已知失敗**。獨立離線診斷在兩版都發現一個截斷的 PNG 會被 ZCode 前置檢查放行，見 [#384](https://github.com/GangeWang/AI-Room-Native/issues/384)。這次保留原行為，另案修正。Linux、Windows 的完整 Core 編譯尚未通過，留 #286。下列測試通過數不包含這兩類失敗。

## 實測總覽

| 環境 | 項目 | 結果 |
|---|---|---|
| macOS 27.3（26C62），arm64，Xcode 27.0（27A266a），Swift 6.4 | 基線和候選全量 | 基線 1,344 通過、17 跳過。候選 1,357 通過、17 跳過、0 失敗。每個既有測試的結果都相同。 |
| 同一台 Mac | 無畫面、Release、獨立套件 | 無畫面 318/318、Release 專項 148/148、檔案 36/36、加密 3/3、工作區與專案 23/23、附件 15/15 及程序鎖、執行端 8/8、媒體 7/7。 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1，tmpfs | 原生目標與隔離套件 | AIROOMStage 建置成功。實際舞台與替身重播 7/7、執行端 8/8、檔案 36/36，合計 51/51。 |
| Windows 11 Pro x86_64 MSVC，Swift 6.4.3，Git 2.55.0.windows.3，NTFS | 原生目標與隔離套件 | AIROOMStage 建置成功，同三批共 51/51。實際使用 git.exe、NTFS 及 WinSDK。 |

- full 和 headless 加總 1,692 筆具名結果，逐名包含 [#383 的 1,660 筆](../Execution285/cases.tsv)及 [A 段的 1,508 筆](../ABaseline/cases.tsv)。五份 A 段測資的 SHA-256 皆不變。各批會重複執行同一案例，表中 `-` 表示該批未執行。新增的 13 個全量案例來自舞台與頁面計算 7、檔案檢查替身 3、Apple 真實解碼 1、圖片讀取 2。
- 預設跳過的 17 項為 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、真實 ZCode 4。雙 VTS 已在實機另跑通過，另外 16 項未啟用。沒有使用外部模型、ZCode 帳號或對外推流，也沒有重裝使用者的 App。
- 非 Mac 兩台的 315 個主要來源檔 SHA-256 清單相同。各自額外打包正式來源的媒體與執行重播，驗封裝雜湊。Linux 驗了 Unix socket、Git 限時執行及 POSIX 權限。Windows 另驗不支援的 Unix 介面拒收及 NTFS 檔案身分。Windows 未測符號連結、ReFS（#382）與 .NET App。
- 兩台都實跑 `swift build --target AIROOMCore -j 4`。Linux 基線缺 SpeechPlaying 和 CoreGraphics，這兩處已解除。中途發現 UpdateCheck 需要 FoundationNetworking，條件匯入後完整編譯到 CommandGit.swift 第 8 行，缺 DispatchSerialQueue。CommandWorktree 與 OwnerRepository 依賴同一個序列執行器，需在 #286 一併處理並驗證順序。Windows 基線與候選都先停於 AccountQuota.swift 第 2 行缺 CoreFoundation。無法由最先出現的錯誤推論後續編譯結果。

## 改動及複查

| 責任 | 所在位置與核對項目 |
|---|---|
| Mac 組裝 | [AIROOMAppleStage](../../../macos/Sources/AIROOMAppleStage/AppleStage.swift) 提供系統語音、VTS 安裝位置與啟動、迴圈網路連線、OBS 和舞台預設建構。Mac 客戶端若使用這些便捷建構式或 SpeechPlayer，需加入及匯入 AIROOMAppleStage。共用端可以直接提供 speech、launcher、makeClient 和 OBS client。 |
| 舞台邏輯 | [LiveStageDirector](../../../macos/Sources/AIROOMCore/LiveStageDirector.swift) 和 [啟動順序](../../../macos/Sources/AIROOMCore/VTubeStudioLauncher.swift) 保留發言者、字幕、重連、單次啟動、排序和逾時。SpeechPlaying 在 AIROOMStage，AIROOMCore 保留型別別名。AIROOMSpeech 只在 Mac 目標清單中，正式 body 仍主動引用。通知、選檔、視窗和 OBS 背景的宿主操作維持在 App。 |
| 圖片與 PDF | [MediaInspection](../../../macos/Sources/AIROOMCore/MediaInspection.swift) 保留旋轉、等比例縮放、整數像素與置中。ApplePDFRenderer 保留裁切、繪製、文字權限與 JPEG 編碼。[AppleAttachmentInspector](../../../macos/Sources/AIROOMApplePDF/AppleAttachmentInspector.swift) 以系統解碼器回報狀態。ZCode 仍依原順序檢查數量、名稱、類型、大小、內容及收件確認。金鑰和登入邏輯未改。 |
| 檔案與讀取限制 | [AIROOMFiles](../../../macos/Packages/AIROOMFiles/Sources/AIROOMFiles/MediaFiles.swift) 處理頁圖的獨立目錄與不覆蓋寫入、來源讀取、私人附件與圖片。Core 仍決定目錄邊界、5 MiB 參考圖和 20 MiB 生成圖限制、拒收及儲存時機。新測試讓讀取器回傳虛擬內容，驗 inline 圖不讀檔、相似前綴的其他目錄不觸發讀取、挑選後仍只在記憶體。 |

自查 SRP、DIP、ISP 及退化風險。語音、附件檢查、頁面渲染、檔案和啟動各有單獨介面或回呼。取捨是 Mac 便利建構式移到明確的宿主產品，呼叫端要匯入該產品。對照 #383 和 A 段 `06b37de` 的相關流程，沒有更改存檔鍵、I4 寫入守門、I17 續談條件、I19 附件提交和 I21 收件規則。I14 檔案與 WorkbenchModel 預算通過。完整不變量核驗仍由 #308 追蹤。

## 重跑一般測試

從儲存庫根目錄進入 macos。基線用同樣的 Debug 全量命令在合併點獨立副本執行。

```sh
cd macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='PortableMediaTests|AttachmentInspectionTests|GeneratedImageTests|ScheduleAndReferenceTests|CLIExecutorRoutingTests|PDFPageScaleTests|CodexPDFTests|ZCodeInputTests|ZCodeResumeTests|LiveStageSetupTests|PlatformServicesTests|LiveStageDirectorTests|ArchitectureBudgetTests|VTubeStudioClientTests|VTubeStudioLauncherTests|LiveCueParserTests|OBSShowDirectorTests|LiveStageSettingsTests|LiveSessionTests|LivePresentationTests|OBSTests|LiveBodyToolTests'
swift test -j 6
swift test -j 6 -c release --filter "$focus"
swift test --package-path Packages/AIROOMFiles -j 5
swift test --package-path Packages/AIROOMCrypto -j 5
bash Scripts/test-material.sh
bash Scripts/test-workspace.sh
bash Scripts/test-execution.sh
bash Scripts/test-media.sh
bash Scripts/test-headless.sh
for cfg in debug release; do
    bash Scripts/test-companions.sh "$cfg"
    bash Scripts/test-swiftpm-consumers.sh "$cfg"
    otool -L ".build/$cfg/airoom-body"
    otool -L ".build/$cfg/airoom-command"
done
python3 ../docs/verification/Execution285/companions.py debug release
```

- Debug 和 Release 分別建置不含完整 Core、App、PDF 或語音的兩個 CLI。正式 body 直接連結 AVFAudio，command 只直接連到 Foundation 這個系統框架。各實際啟動 body、command 和 worktree 三個模式，核對交握、工具清單、ping、未授權拒收和退出，六組都符合基線。SwiftPM 外部客戶端編譯新增的 Mac 舞台 API，重跑原有 129 鍵雙語和各產品相容測試。
- [無畫面重播](../../../macos/Scripts/test-headless.sh) 不含 Apple 語音、舞台、PDF、儲存或 App 目標，檢查測試執行檔未直接連結 UI、AVFoundation、AVFAudio、CoreGraphics、ImageIO 和 PDFKit。[獨立媒體套件](../../../macos/Scripts/test-media.sh)直接編入正式導演、舞台狀態、啟動器、媒體計算及正式 VTS 客戶端。用替身提供聲音、連線及埠狀態，驗中止、重播、啟動順序、逾時、驗證與主動斷線。
- Mac 以 two-pages.pdf 驗第一頁 TULIP-431，頁標依序為 1、2，JPEG 兩張各 1800 × 1200，原始附件保留，回收本次頁圖。另驗 90／180／270 度、偏移裁切、放大與縮小、鎖定、累計 32 頁、取消及失敗清理。ZCode 測試僅使用合成資料和離線回覆。

Linux 在 macos 目錄執行下方命令。Windows 的兩份純原始碼套件用相同的 --stage 命令先在 Mac 建立，再連同共用原始碼傳送，從同一層 PowerShell 執行。兩版都驗套件圖與最後的完整建置。

```sh
bash Scripts/test-media.sh --stage Media
bash Scripts/test-execution.sh --stage Execution
swift test -j 4 --package-path Media
swift package describe --type json
swiftc -frontend -emit-imported-modules Tests/AIROOMCoreTests/*.swift
swift test -j 4 --package-path Execution
swift test -j 4 --package-path Packages/AIROOMFiles
swift build -j 4 --target AIROOMStage
swift build --target AIROOMCore -j 4
```

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 4 --package-path Media
swift package describe --type json
swift test -j 4 --package-path Execution
swift test -j 4 --package-path Packages/AIROOMFiles
swift build -j 4 --target AIROOMStage
swift build --target AIROOMCore -j 4
```

## Mac 裝置驗證

以候選版的獨立副本執行，逐檔比對 473 個 macos 檔案。除以下測試檔外不改正式來源。三項都從專案程式碼啟動或控制，沒有操作正式直播。重跑前先確認本機裝置可用、OBS 無輸出、VTS 未開，並使用隔離的錄影環境。若已有使用中的服務，不要強制關閉或切換其設定。

```sh
cd macos
cp ../docs/verification/Media285/{NativeMediaChecks,LiveOBSRecordingCheck}.swift Tests/AIROOMNativeTests/
swift build --build-tests -j 5
swift test --skip-build --filter NativeMediaChecks/testSpeechEndsStopsAndCanSpeakAgain
AIROOM_LIVE_VTS=1 swift test --skip-build --filter NativeVTSLiveTests/testLiveLauncherBringsUpBothPortsInOrder
AIROOM_LIVE_VTS=1 swift test --skip-build --filter NativeMediaChecks/testEachStudioRespondsClosesAndReconnects
# OBS 需先備妥下方設定及四個環境變數
AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck
```

- [系統語音](NativeMediaChecks.swift) 讓同一個 SpeechPlayer 讀「AI Room, audio check.」，以「AI Room cancellation test. 」重複五次並在首次非零回呼停止，再讀「Audio resumed.」。實際 2.874、0.161、1.184 秒，依序有 53/55、1/4、31/34 筆正值，結尾都回到零。中止後一秒內返回且能再播。驗的是播放流程和嘴形數值，未做人工聽感判定。
- VTube Studio 1.35.10 由專案依序開啟兩個實例，啟動案例 22.389 秒通過。依 [VTS 公開 API](https://github.com/DenchiSoft/VTubeStudio) 發送 `APIStateRequest`，8001 與 8002 各連兩回，四次都核對回傳 ID、active、關閉後讀取失敗。只結束本次啟動的兩個程序，確認兩埠都已釋放。沒有要求外掛權杖或控制真人模型。驗證流程和非預期斷線使用替身。
- [OBS 33.0.3](LiveOBSRecordingCheck.swift) 初次啟動 Metal 初始化失敗，尚未產生輸出。核對為本次程序且無推流或錄影，正常結束逾時後終止該程序，重開選正常模式再測成功。測試前 OBS 設定和場景集合都是 Untitled，專用設定為 AI Room QA 65，集合為 AI Room QA Voice 65。僅在本機程序環境提供 `AIROOM_OBS_QA_PORT`（本輪 4467）、`AIROOM_OBS_QA_PASSWORD`、`AIROOM_OBS_QA_RECORDINGS`（專用錄影目錄）和 `AIROOM_OBS_QA_ARTIFACT`（未使用的輸出路徑前綴）。不提交密碼和影音。
- 以合成回覆「Cold Start QA277」走 WorkbenchModel 真實舞台與 OBS 連線。確認背景及字幕、錄影開始、連按兩次全部中止，工位和直播各取消一次，OBS 只開始和停止各一次，推流零次。切回原設定及場景集合、確認輸出已停、關閉測試程序，原本的加密狀態檔雜湊不變。`ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json "$movie"` 得 H.264 1920 × 1080、AAC、5.269 秒。`ffmpeg -v error -xerror -i "$movie" -f null -` 完整解碼成功。檔案 SHA-256 見 [devices.txt](devices.txt)。

## 反向驗證與還原

[逐項清單](reverse.tsv) 每行列出檔案、原文與暫改文字、命中的失敗案例、原因、斷言及復原結果。單次只替換一項，必須編譯成功且指定測試真的失敗才算命中。每次還原原始碼再進行下一項，最後核對來源雜湊和重跑整組。三平台共 27/27 命中。沒有在交付分支保留變異。

1. Mac 在乾淨副本從 macos 執行 `swift test -j 5 --filter "$focus"` 和 `swift test -j 5 --package-path Packages/AIROOMFiles --filter MediaFilesTests`。中間依 R01–R25 的測試名稱過濾，R22–R25 用檔案套件。R01–R07 驗旋轉、置中、縮放、無效尺寸與實際 PDF 渲染，R08–R12 驗鎖定、型別與檔頭，R13–R19 驗舞台、語音和 VTS，R20–R25 驗圖片讀取和檔案操作。改動前及全部還原後均為 148/148 加 4/4。
2. Linux R26 和 Windows R27 在 Media 的同名來源將旋轉判斷由 `rotation % 180 != 0` 改成 `rotation % 90 != 0`。先後執行 `swift test -j 4 --package-path Media --filter PortableMediaTests/testRotatedAndFractionalCropBoxesKeepTheirCenter`，兩台都先成功再因 90／270 度寬高不符失敗。還原後移除篩選各 7/7。Windows 三次分別指定 `--scratch-path work-start`、`work-mutate`、`work-restore`，避免快取沿用。

## #384 獨立失敗案例

新測試嘗試把 chart.png 截到前 32 bytes，發現無法解碼但前置檢查仍接受。另存 [TruncatedImageCheck.swift](TruncatedImageCheck.swift)，用 #383 合併點和候選分別重跑。兩版皆在 32 bytes 的 `XCTAssertEqual(accepted, decoded)` 失敗。完整圖 1,931 bytes 都可解碼且被接受，8 bytes 都無法解碼且被拒。此離線診斷不在上方一般測試的數字內。後續修正應納入常態測試，並考慮大圖解碼上限。

在兩份新副本把本 PR 的診斷檔放入 `macos/Tests/AIROOMCoreTests/`，從各自的 macos 目錄執行對應一行。

```sh
swift test --filter TruncatedImageCheck                         # 01d690a
swift test -Xswiftc -DMEDIA_16 --filter TruncatedImageCheck     # 本 PR
```
