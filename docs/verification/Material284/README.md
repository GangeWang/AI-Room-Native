# B2 · #284 規劃 14B　附件交易與中斷復原

Codex 於 2026-12-18 在 #375 合併點 `6ea99b6e5f855b0f4ede73699a83d4530f052d6b` 上驗證 0.6.0 候選。執行 `git rev-parse HEAD:macos` 可核對原始碼樹 `6f85992ff5e7fe9fd694e4833e5e4e34f01d7f49`。以下只列本輪親自執行的結果，GitHub Actions 與他人審查另計。

[逐名結果](cases.tsv) · [反向驗證](reverse.tsv) · [編譯與程序鎖結果](builds.txt) · [跨版本重跑腳本](compatibility.sh)

## 驗證範圍

| 原生環境 | 獨立 AIROOMFiles | 只載入附件交易與檔案套件 | 完整 Core |
|---|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Swift 6.4 | Debug、Release 各 17/17 | 9/9，跨程序互斥及中斷交接通過 | 全量 1,297 通過、17 既有跳過、0 失敗。無畫面 254/254 |
| Linux x86_64，Swift 6.4.3 | 17/17，目標建置成功 | 9/9，跨程序互斥及中斷交接通過 | 基底與候選仍缺 SpeechPlaying 及 CoreGraphics |
| Windows x86_64 MSVC，Swift 6.4.3 | 17/17，目標建置成功 | 9/9，跨程序互斥及中斷交接通過 | 兩版均先停在 AccountQuota.swift 找不到 CoreFoundation，無法據此排除更後面的錯誤 |

### 實際驗了什麼

1. [平台檔案](../../../macos/Packages/AIROOMFiles/Tests/AIROOMFilesTests/TransactionFilesTests.swift)使用中文、空格、表情符號和字面 `%00` 路徑。測試建立暫存目錄、禁止覆寫回執、同檔身分、硬連結衝突、重複移除、懸空符號連結、錯誤傳遞。合成磁碟編號核對跨磁碟同號不相等。Mac、Linux 核對 0700，Windows 另驗拒絕以符號連結當鎖檔。
2. [九個交易案例](../../../macos/Tests/AIROOMCoreTests/MaterialTransactionTests.swift)實際建立新舊附件，檢查同名衝突、舊版明文交易與同內容換檔、已提交後清理重試、兩筆連結其中一筆刪除失敗後再試、同名目錄被替換、回執為符號連結、附件目錄被換成符號連結、狀態檔被換成目錄及鎖定失敗。核對保留的檔案內容、連結去留、待重試清單與暫存目錄。另把這九案放回合併點副本，沒有替換舊產品程式，9/9 通過。
3. [程序鎖](../../../macos/Tests/MaterialReplay/main.swift)讓兩個獨立程序在同一根目錄呼叫正式的 `MaterialTransaction.locked`。第一個持鎖，第二個發出已準備進入的訊號，等待 500 毫秒，確認兩個程序都在且第二個尚未進入。第一個在鎖內直接 `exit(0)`，不執行 Swift 的 defer。第二個取得鎖後寫入標記，兩個程序正常退出。三台皆印出 LOCK_OK。R21 拿掉 Mac 的 flock 時實際出現 overlappingWriters。
4. [Mac 跨版交接](compatibility.sh)從 Git 取出 #375 的交易類別與錯誤型別，分別編譯舊版、候選兩個執行檔。舊寫新讀與新寫舊讀各驗 `state.json`、`state.aesgcm` 兩種名稱，在主檔移出暫存目錄前後各中斷一次。每次復原兩遍，核對提交前移除該次連結，提交後保留原位元組，暫存清空。8/8 通過。此處使用合成位元組，驗的是交易回執與提交點。加密及匯出另由完整測試的 InterruptedMaterialTests 等案例覆蓋。

## 重跑

從 macos 目錄執行。Linux 與 Windows 候選採用同一份 278 檔 SHA-256 清單，含主套件清單、AIROOMFiles、AIROOMCrypto、Core、Presentation、共用測試、測資及本次重播工具。均先核對主機與暫存目錄。兩台都核對 SwiftPM 相依圖，Linux 另核對共用測試匯入。Windows 平行度為 6，Linux 為 4。最後一行也對合併點執行。Linux 另用 `-Xswiftc -no-color-diagnostics` 保留可比對的完整錯誤行。

```sh
swift package describe --type json
swift test --package-path Packages/AIROOMFiles -j 4
swift build --target AIROOMFiles -j 4
bash Scripts/test-material.sh
swift build --target AIROOMCore -j 4
```

在沒有 Bash 的 Windows 主機，用 Mac 的 `bash Scripts/test-material.sh --stage /path/to/new/Replay` 產生純原始碼目錄。連同測試用來源一起傳到空的暫存目錄。核對壓縮檔雜湊後解開，在 Windows 原生 SwiftPM 執行下列兩行，取代上一段的 Bash 指令。重播套件直接複製正式的 MaterialTransaction.swift，不需要預先編過整個 Core。Mac、Linux CI 也已加上同一支腳本。

```powershell
swift test --package-path Replay -j 6
swift run --package-path Replay MaterialLockCheck
```

Mac 另跑以下各批。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'FilePublicationTests|ProtectedWriteTests|InterruptedMaterialTests|MaterialTransactionTests|StorageBoundaryTests|BackupCenterTests|BackupPreviewTests|StateRestorerTests|DeskDraftCoordinatorTests|ArchitectureBudgetTests|HeadlessDeskHostTests|AttachmentImporterTests|ScheduleAndReferenceTests|RoundtableFolderTests'
swift test -c release --package-path Packages/AIROOMFiles
swift test --package-path Packages/AIROOMCrypto
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
bash ../docs/verification/Material284/compatibility.sh
```

[逐名表](cases.tsv)的欄位有重疊，橫線代表該批沒有執行。full 與 headless 合計 1,568 個具名結果。比對 [#375 的 1,545 項](../Files284/cases.tsv)和 [A 段的 1,508 項](../ABaseline/cases.tsv)，舊案例逐名同結果。[五份測資](../ABaseline/baseline.json)的 SHA-256 未變。一般批次增加交易 9 項。無畫面增加相同 9 項和既有 InterruptedMaterialTests 5 項。

- base 在 `6ea99b6` 的乾淨副本執行上述 Release 的篩選條件，改用 Debug，90/90。pre 在初版用同一條件重跑，90/90。old9 為舊產品程式加上九案。focus1 是開發中的 Debug 專項 99/99，release 是最後候選的 Release 專項 99/99。另在合併點的 AIROOMFiles 複本加入本批 FileTests.swift，單跑 `FileTests/testInvalidSchemeTakesPrecedenceOverInvalidFileName`，scheme-old 1/1。
- leaf2 和 leaf-release 為獨立檔案套件，crypto 為獨立加密套件 3/3。Debug 和 Release 的外部 SwiftPM 客戶端均能引用 Core 的選檔及雜湊介面、Apple 儲存服務，129 鍵雙語和不同連結方式均通過。
- 最初在 Windows 編譯發現 GENERIC_READ 和 GENERIC_WRITE 的 Swift 整數型別不同，改為各自轉為 DWORD 後組合。WinSDK 的 wchar_t 警告與 [#375 的最小範例](../Files284/README.md)相同，未關閉警告。
- 初次 Windows、Linux 的無效路徑測試失敗。單獨執行 Swift 觀察到將 NUL 放在路徑元件尾端，Foundation 可能先將它去除，操作收到的是合法 URL。改直接組出含 `%00` 的 URL，先檢查編碼再呼叫。三台均拒絕該路徑，字面 `%00` 的檔案保留原位元組。
- 自審時發現共用路徑檢查若逐一處理，遇到來源檔名和目的網址同時無效時，錯誤優先順序會改變。保留原版先拒絕非檔案網址的規則，另加上述 scheme-old 對照及 R20。調整後重新執行三平台候選驗證。兩次 Mac 全量、無畫面、Release 專項的同名案例結果皆一致。

## 反向驗證

Mac 的隔離副本先跑以下兩批，分別為 17、31 項。每次只做 [reverse.tsv](reverse.tsv) 一列的替換，確認記錄中的指定案例失敗才計入。表中的反斜線 n 代表換行，首個錯誤摘要已移除個人路徑與隨機識別碼。

```sh
swift test -j 5 --package-path Packages/AIROOMFiles
swift test -j 5 --filter 'MaterialTransactionTests|FilePublicationTests|InterruptedMaterialTests|ProtectedWriteTests|StorageBoundaryTests'
```

- R01–R07、R20 在第一行加上 `--filter 類名/方法名`。測目錄權限、禁止覆寫、連結、檔案身分、錯誤傳遞及檔名驗證。
- R08–R19 將第二行的 filter 改為各列案例，故意改壞鎖、安裝、回執、提交點、身分檢查、回復及重試規則。
- R21 執行 `bash Scripts/test-material.sh`。拿掉 flock，兩個寫入程序重疊，程序檢查實際回傳非零。這個變異在 Mac 執行，未刻意改壞 Windows 系統呼叫。

每一列都立即還原來源。21/21 均命中預期失敗。最後完整重跑兩批，48/48 與起始結果一致。重播 9/9 及跨程序鎖通過，重跑前後 427 份原始檔雜湊均吻合。

## OBS 本機錄影

比照 [Mac 實測步驟](../CLIEvents214/README.md)，在核對雜湊的隔離副本加入本機 LiveOBSRecordingCheck，以暫存資料、測試金鑰、合成 CLI 回覆 Cold Start QA277 和一次性連線，由候選的 WorkbenchModel 操作 OBS 33.0.3。正式安裝版留在原處。

初版直接開啟 OBS 執行檔時 Metal 初始化失敗，未錄影。介面無回應，核對 PID、父程序、輸出和監聽狀態後，正常終止仍無回應，才強制結束該測試程序。透過 macOS 啟動並選正常模式後實錄 5.205 秒。未更改圖形設定，第一次啟動失敗的根因未確認。

最後候選用正常方式啟動，錄影啟停各一次，無推流，背景與字幕出現。工位和直播同時活動時連續中止兩次，各取消一次。OBS 關閉，原設定檔及場景集合還原，正式加密主檔雜湊未變。以下命令確認 5.250 秒、1920 × 1080、H.264／AAC，全片解碼成功。錄影僅留本機，SHA-256 為 `bb7eb884a33e59f5c410ef3183e60f0774df769c30adb66096e56ab1ff3c184a`。

```sh
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv
ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -
```

## 結構、限制與交接

- SRP 與 DIP。原本 MaterialTransaction 同時決定提交點、呼叫 POSIX 和操作檔案。現在由 [TransactionFiles](../../../macos/Packages/AIROOMFiles/Sources/AIROOMFiles/TransactionFiles.swift)處理平台操作，[MaterialTransaction](../../../macos/Sources/AIROOMCore/MaterialTransaction.swift)保留交易與清理規則。保留可注入的移除連結和清理失敗路徑。取捨是 Core 使用獨立套件提供的具體型別，未再包一層只有單一實作的通用檔案協定。
- Mac、Linux 保留目錄 flock 及不跟隨最後一層連結的 lstat。Windows 以檔案控制代碼查詢磁碟和檔案編號，拒絕將重解析點當成一般檔案。Windows 的私有目錄繼承儲存根目錄 ACL。使用固定的 `.airoom-material.lock` 及 LockFileEx，釋放時保留鎖檔，避免新進程序與舊等候者鎖住不同檔案。此檔不符合交易目錄的 `.material-` 前綴。
- 對照合併點及 A 段 `06b37de`。I4–I6 的存檔及還原守門、I18 專案刪除、I19 附件提交順序不變。I14 預算檢查通過。狀態檔與 airoom-material-v1 的欄位和編碼不變，回復只處理身分符合的連結。其餘不變量以差異和既有測試核對，完整複驗留 #308。
- 預設 17 項跳過維持原狀。12 項外部 CLI、模型、發行與指揮室整合、1 項雙 VTS、4 項真實 ZCode 帳號。未做登入鑰匙圈、公開直播、外接磁碟、網路檔案系統、不同 Windows ACL 組合或實際斷電測試。程序鎖驗證涵蓋遵守同一鎖的寫入者，未驗任意外部程序在檢查後同時異動檔案。
- #284 留待工作目錄與副本、垃圾桶、專案刪除及復原回執。#371 另追蹤。#286 仍需解開非 Mac 平台的完整 Core 依賴。沒有更換 Windows .NET 核心或 Mac 正式安裝版。
