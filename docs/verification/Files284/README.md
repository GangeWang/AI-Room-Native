# B2 · #284 規劃 14 第一批　選檔授權與檔案替換

Codex 於 2026-12-18 在 #373 合併點 `b88eb4caf3bf7517b764ee56ac4d9141f0c474c7` 上驗證 0.6.0 候選。用 `git rev-parse HEAD:macos` 核對原始碼樹 `a770acf3659ea7136fdd7c538eeda3039604632e`。以下是本輪親自執行的結果，GitHub Actions 和他人審查另計。

[逐名結果](cases.tsv) · [逐項反向驗證](reverse.tsv) · [編譯診斷](builds.txt) · [套件用法](../../../macos/README.md#三平台檔案操作)

## 三平台實測

| 原生環境 | 獨立 AIROOMFiles | AIROOMCore |
|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Swift 6.4 | Debug、Release 各 10/10 | 全量 1,288 通過、17 跳過、0 失敗。無畫面 240/240 |
| Linux x86_64，Swift 6.4.3 | 10/10，主套件單建該目標成功 | 基底缺 ScopedFileAccess、SpeechPlaying 與 CoreGraphics。候選剩後兩項，整體仍編譯失敗 |
| Windows x86_64 MSVC，Swift 6.4.3 | 10/10，主套件單建該目標成功，WinSDK 有警告 | 兩版都先停在 AccountQuota.swift 第 2 行缺 CoreFoundation，無法判定後續是否還有其他錯誤 |

Linux 與 Windows 的候選使用 SHA-256 清單相同的 273 份檔案，包含 Package.swift、兩個獨立套件、Core、Presentation、共用測試與測資。兩台都在乾淨暫存目錄執行，確認目標圖包含兩個套件，排除 Apple 儲存、PDF 和桌面 App。Linux 另按 [CI](../../../.github/workflows/core-linux.yml) 驗證共用測試匯入。兩台都對合併點另跑第一行和最後一行。以下從 macos 目錄執行，Windows 將平行度改為 6。

```sh
swift package describe --type json
swift test --package-path Packages/AIROOMFiles -j 4
swift build --target AIROOMFiles -j 4
swift build --target AIROOMCore -j 4
```

[十個案例](../../../macos/Packages/AIROOMFiles/Tests/AIROOMFilesTests/FileTests.swift)涵蓋普通與受授權 URL 的回傳值、巢狀拋錯時逆序釋放、缺檔和變更後重新讀取、中文空格與表情符號檔名的新建和替換、來源消失、目的地為非空目錄、拒絕網路 URL、零位元組與字面檔名、使用者資料目錄和替換符號連結。三台都實際建立連結，確認原指向檔案未變。授權的開始與結束順序用替身注入，未實際操作沙盒選檔或書籤授權。

- 開發中 Linux、Windows 曾把內含 NUL 的路徑與字面 `a%00b` 混淆，應拒絕的替換竟成功。Mac 另觀察到空路徑，回傳錯誤類型也不符。新套件在呼叫系統前同時檢查空路徑及 URL 編碼，來源與目的地都要通過。三台重跑皆拒絕無效名稱、保留三份原資料，且仍可替換合法的字面檔名。
- Windows 在載入 WinSDK 時警告 `wchar_t` 的宣告位置不同。另建空目錄執行 `swift package init --type library --name FileSDKProbe`，將唯一的來源改成下列兩行，再用 `swift build -j 3`。同一警告重現，建置成功。直接對 FilePublication.swift 執行 `swiftc -typecheck` 則沒有警告。未關閉診斷或更換工具鏈。詳見[兩版診斷](builds.txt)。

```swift
import WinSDK
public let winMove = MoveFileExW
```

## Mac 測試及重跑

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
swift test --package-path Packages/AIROOMFiles
swift test -c release --package-path Packages/AIROOMFiles
swift test --package-path Packages/AIROOMCrypto
filter='PlatformServicesTests|ProtectedWriteTests|InterruptedMaterialTests|AttachmentImporterTests|DeskDraftCoordinatorTests|ScheduleAndReferenceTests|HeadlessDeskHostTests|BackupCenterTests|BackupPreviewTests|StateRestorerTests|ArchitectureBudgetTests|FilePublicationTests|StorageBoundaryTests'
swift test -j 5 --filter "$filter"
swift test -c release -j 5 --filter "$filter"
```

- [cases.tsv](cases.tsv) 各欄有重疊，橫線表示該批沒有執行。full 和 headless 的 1,545 個具名結果包含 [#373 的 1,541 項](../Crypto284/cases.tsv)與 [A 段的 1,508 項](../ABaseline/cases.tsv)，逐名同結果。[五份基準測資](../ABaseline/baseline.json) SHA-256 均未變。新增兩個整合案例，在兩個測試目標各跑一次。
- base 是合併點副本用同一篩選條件跑出的 88/88。focus 是開發中 Debug 90/90，補上檔名檢查後再跑全量與 Release 專項，release 90/90。獨立加密套件另計 3/3。外部 SwiftPM 客戶端在 Debug 和 Release 經由 Core 引用選檔協定及雜湊服務皆成功，Apple 儲存、129 鍵雙語與兩種引用方式也通過。
- [整合測試](../../../macos/Tests/AIROOMCoreTests/FilePublicationTests.swift)先保存舊主檔與一份舊附件，再加入 first.txt 和 second.txt。在實際準備主檔、兩份附件及安裝連結後，刻意讓最後一次替換拋出無寫入權限。核對四次呼叫順序、來源權限 0600、錯誤類型、舊主檔逐位元組一致、舊附件仍可讀、重載成功，新連結與暫存目錄已移除。另一例在設定權限時拋錯，確認完全沒有進入替換且原檔未變。

## 反向驗證

隔離副本先執行下列兩批，依 [reverse.tsv](reverse.tsv) 一次只將一列的原文改成暫改欄，欄位中的反斜線 n 代表換行。R01–R09 在獨立套件、R10–R14 在主套件執行，將篩選條件換成該列的類名與方法名。逐次確認指定 XCTest 真的失敗，再立即還原該檔。表中記錄原因與首個錯誤摘要，已去除本機路徑與隨機 ID。

```sh
swift test -j 5 --package-path Packages/AIROOMFiles
swift test -j 5 --filter 'FilePublicationTests|ProtectedWriteTests|InterruptedMaterialTests|PlatformServicesTests'
```

14/14 命中。涵蓋未釋放、誤釋放與過早釋放、錯誤 URL、吞掉替換失敗、複製殘留、跟隨連結、漏檢空路徑、選錯目錄、權限順序、漏傳替換服務、主檔繞過服務、未回收連結和未先安裝附件。還原後整批重跑 10/10 和 22/22，與起始的 32 個結果一致。重跑前後均核對 422 份檔案雜湊相符。

## OBS 與範圍

依 [本機錄影步驟](../CLIEvents214/README.md)在同源隔離副本加入本機 LiveOBSRecordingCheck，使用暫存資料、測試金鑰及 CLI 替身。OBS 33.0.3 首次啟動時 Metal 初始化失敗，未開始錄影，程序自行退出。第二次選正常模式重啟成功。未更改圖形設定，首次失敗根因未確認。

WorkbenchModel 實際連線並切換 QA 場景，輸入 Cold Start QA277，錄到背景和字幕。工位與直播同時執行時連續中止兩次，各取消一次。錄影啟停各一次，無推流，原 OBS 設定檔與場景集合還原，正式安裝版維持開啟，加密主檔 SHA-256 未變。以下查得 5.184 秒、1920 × 1080、H.264／AAC，完整解碼通過。影片僅留本機，SHA-256 為 `0cfcccd714a9c27bce512cc9e1378603c096d1843788ada810664fc8d17d9c97`。

```sh
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv
ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -
```

預設跳過仍為 12 項外部 CLI、模型、發行和指揮室整合、1 項雙 VTS、4 項 ZCode 真實帳號。未啟動上述外部整合、登入鑰匙圈或做公開直播。未更換正式安裝版，未驗跨磁碟區移動、斷電持久性或 Windows App 換核。Windows 使用實機指令，本批 CI 加入 Mac、Linux 獨立套件測試。非 Mac 的完整 Core 建置與全量驗收留 #286。

## 結構與後續

- SRP、DIP 和介面隔離。原本 Core 直接配對 Mac 授權並呼叫 POSIX rename。現在無外部依賴的 AIROOMFiles 負責平台操作，Core 透過原協定及單一可注入的替換函式決定存檔流程。暫存與最後替換使用同一實作，不必引入整套檔案管理介面。新增一個本機套件，外部原始碼可照舊使用 AIROOMCore.ScopedFileAccess，未驗證預編譯二進位 ABI。
- 核對合併點差異與自 `06b37de` 起的累積變更。Mac 只有取得授權才在操作結束後釋放。普通路徑按既有權限存取。資料目錄正常時與舊版相同，找不到會拋錯。Mac、Linux 使用 rename，Windows 使用 MoveFileExW 和 MOVEFILE_REPLACE_EXISTING。未先刪除目的檔，也未加入跨磁碟區複製。Core 繼續負責加密、權限、順序及復原，存檔格式不變。
- 對照 I4–I6、I18–I19 的儲存、還原與附件規則，未變更上層守門、專案刪除或議題建立流程。I14 預算檢查涵蓋兩個獨立套件。其餘不變量以差異和既有測試核對，未作完整人工複驗。
- #284 保持開啟。下一批處理 MaterialTransaction 的檔案身分、鎖、硬連結與清理，再處理工作副本、垃圾桶及復原紀錄。#371、#372、#374 分開追蹤。#286 在解除平台相依後重跑完整 Core。
