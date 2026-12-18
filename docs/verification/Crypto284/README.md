# B2 · #284 第二批　共用雜湊與離線解密

Codex 於 2026-12-18 從 #370 合併點 `dcd467f` 驗證，0.6.0 候選的 `git rev-parse HEAD:macos` 為 `217a9d4bd4206e62ca83f5c4334675cf9acb8dfb`。本頁只計入自己執行的項目，CI 和他人審查另計。

[逐名結果](cases.tsv) · [反向驗證](reverse.tsv) · [非 Apple 原生編譯結果](builds.txt) · [套件與外部引用](../../../macos/README.md#在-maclinux-與-windows-驗證共用加密運算)

## 三平台實測

| 主機 | 獨立 AIROOMCrypto | 整體 AIROOMCore |
|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0（27A266a），Swift 6.4 | 系統 CryptoKit，Debug 和 Release 各 3/3 | 全量 1,286 通過、17 跳過、0 失敗。無畫面 238/238 |
| Linux x86_64，Swift 6.4.3 | Swift Crypto 3.15.1，3/3，主套件單獨建置該目標成功 | 兩版均未編過。舊版缺 SHA256Hashing、ScopedFileAccess、SpeechPlaying 和 CoreGraphics。候選剩後三項 |
| Windows x86_64 MSVC，Swift 6.4.3 | Swift Crypto 3.15.1，3/3，主套件單獨建置該目標成功 | 兩版第一個模組錯誤皆為 AccountQuota.swift 第 2 行找不到 CoreFoundation。此處中斷，不能推論後續只剩這一個錯誤 |

三台均在原生工具鏈執行。Linux 與 Windows 直接用相同內容的 268 份檔案，含套件清單、AIROOMCrypto、Core、Presentation、共用測試與測資。兩端解析到 swift-asn1 1.8.1。Windows 在核對檔案時有一次 SSH 外層 PowerShell 提前展開參數，解壓前便停止，改由原生 PowerShell 執行並核對壓縮檔 SHA-256 後成功。兩平台都取得不含 Apple 儲存、PDF 和桌面 App 的目標圖，Linux 另以 swiftc 檢查共用測試匯入。Windows 沒有動到既有 .NET 應用程式或安裝額外系統工具。

從候選的 macos 目錄執行以下命令。舊版只跑第一及最後一行。Windows 實測平行度 6，Linux 用 4。每次以新的暫存目錄進行，核對 XCTest 的三個具名結果。Swift Testing 另外印出的「0 tests」是另一套測試框架的統計。

```sh
swift package describe --type json
swift test --package-path Packages/AIROOMCrypto -j 4
swift build --target AIROOMCrypto -j 4
swift build --target AIROOMCore -j 4
```

[三項共用案例](../../../macos/Packages/AIROOMCrypto/Tests/AIROOMCryptoTests/CryptoTests.swift)分別比較空資料與 abc 的已知摘要及兩個獨立串流、100 萬個 a 每次讀 4,097 位元組的分段與整份摘要，以及固定 AES-256-GCM 向量。最後一項確認正確輸入可解，改動密文、驗證標記、nonce 或金鑰任一項均被拒絕。全部使用公開測試形式的合成資料。Mac 與 Linux CI 增列套件測試，Linux 的獨立套件和目標建置必須成功，只有整體 Core 仍為 #286 診斷步驟。Windows 本輪為實機指令，沒有新增 Windows 雲端 runner。

## Mac 重跑

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
swift test -c release --package-path Packages/AIROOMCrypto
swift test -c release -j 5 --filter 'PlatformServicesTests|ZCodeTests|DeepSeekHarnessTests|OBSTests|ProjectStorageTests|PrivacyGuard|SecurityTests|ArchitectureBudgetTests|DeskRecovery'
```

- [逐名清單](cases.tsv) 的 final-full 為預設 1,303 項。對 [#370](../Storage284/cases.tsv) 預設 1,300 項與無畫面 238 項逐名比對，也對 [A 段](../ABaseline/cases.tsv) 1,508 項比對，皆同名同結果，五份測資雜湊一致。新增兩項 ZCode 離線測試及一項架構檢查。獨立套件 3 項另計。各批有重疊，`-` 表示該批未執行。
- release 合計 89 通過、4 項 ZCode 帳號跳過，包含獨立套件 3 項。外部 SwiftPM 客戶端在兩種組態下均能經 Core 引用雜湊協定與串流，得到 abc 的預期摘要，原有 Apple 儲存及 129 鍵雙語測試均通過。
- old 欄在 `dcd467f` 的副本只移入 [ZCodeTests.swift](../../../macos/Tests/AIROOMCoreTests/ZCodeTests.swift) 新增的兩個測試方法，保留該版本原有的測試資料產生器。重跑下列 24 項。原版與新版均拒絕格式錯誤、未知版本、使用者或測試目錄不符及變更過的密文，合成文字可正確還原。
- 首次全量後修正架構測試失敗時顯示的相對路徑，再重跑整個預設批次，兩次結果逐名一致。兩次間無產品程式異動。Release、外部引用與 OBS 針對相同產品程式，沒有為這行測試診斷文字再執行一次。

```sh
swift test -j 5 --filter 'PlatformServicesTests|OBSTests|ZCodeTests/test(InvalidV1|V1Authenticates|AnotherUsersKey|ANewerEncryption|OpensTheDesktop)'
```

## 反向驗證

在隔離副本先跑下列兩批共 34 項，按 [reverse.tsv](reverse.tsv) 每次僅替換一列的唯一原文（表中反斜線 n 代表換行）。用同列的類名和方法名作為 `--filter`，R01–R05 在獨立套件執行，其餘在 macos 執行。每次都確認目標 XCTest 失敗並立即還原。R03 首次腳本把換行寫成字面字串，未編過，不算命中。修正腳本後由第一組重跑，10/10 皆產生預期的測試失敗。還原後重新執行以下兩批，3/3 與 31/31，417 份檔案逐位元組核對相符。

```sh
swift test --package-path Packages/AIROOMCrypto
swift test -j 5 --filter 'ArchitectureBudgetTests|PlatformServicesTests|OBSTests|ZCodeTests/test(InvalidV1|V1Authenticates|AnotherUsersKey|ANewerEncryption|OpensTheDesktop)'
```

## OBS 與未驗範圍

OBS 33.0.3 第一次啟動在 Metal 初始化失敗，未開始錄影。確認沒有輸出後結束該次無回應的測試程序。第二次出現未正常結束提示，選正常模式後退出，第三次用全新一次性連線驗收成功。未更改圖形設定，沒有確認最初的失敗原因。

依 [#370 的 OBS 步驟](../Storage284/README.md)在獨立副本加入 LiveOBSRecordingCheck，由 WorkbenchModel 進行本機交握、切換 QA 場景及錄影。使用合成輸入 Cold Start QA277。背景和字幕均出現，工位與直播同時執行時連續中止兩次，各取消一次。錄影啟停各一次，無推流，原設定與場景還原，原安裝版維持開啟，主檔 SHA-256 不變。ffprobe 查得 5.250 秒、1920 × 1080、H.264／AAC，`ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -` 完整解碼通過。影片 SHA-256 為 `1e9b4e4b7168dad66a39ff5dd899bf2cd66ff37490d54020f72d06248a531946`，僅留本機。

沿用預設跳過的 12 項外部工具、模型、發行和指揮室整合、1 項雙 VTS、4 項 ZCode 真實帳號。沒有另外執行這些案例，ZCode 限離線。未替換正式版、未實際登入 ZCode、未做 Windows App 換核或 Linux／Windows 全量驗收。#371 與 #372 分開追蹤。

## 結構與不變量

- SRP 與 DIP。將雜湊服務及分離式 AES-GCM 開啟操作放入無 App、無 Core 依賴的獨立套件。Core 繼續判斷格式和平台可用性；產生 ZCode 合成資料的程式只存在測試目標。Mac 以外仍拒絕 ZCode 登入。Core 不再直接匯入 CryptoKit 或 Apple 儲存模組。
- 保留原 SHA256Hashing、SHA256Stream 及 ContentHash 的呼叫方式，前兩者透過型別別名提供。代價為新增本機套件及非 Mac 的 SwiftPM 相依。未驗證預先編譯二進位的 ABI 相容性，外部客戶端以原始碼重建。
- 從 `06b37de` 累積比對 #369、#370 與本批。I14 預算涵蓋新套件，I16 保持無法驗證就拒絕，I18 回執摘要仍經同一個 ContentHash 入口。沒有改動儲存或還原順序、續談重送、CLI 啟動、授權、取消、資料格式和 UI。其餘不變量以差異及既有回歸測試核對，最終完整驗收留 #308。
- #284 接下來處理規劃 14。#286 持續追蹤 Linux 與 Windows 原生建置。Windows 的 CommandWorktreeReader.swift 也匯入 CoreFoundation，這一處來自原始碼檢查，須保留原先區分 JSON 布林與數字的語意。
