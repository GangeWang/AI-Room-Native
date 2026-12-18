# B2 · #284 規劃 13 第一批

Codex 於 2026-12-18 在 macOS 27.3（26C62）arm64、Xcode 27.0（27A266a）、Swift 6.4，從 #369 合併點 `165a2b7` 的獨立工作樹驗證。0.6.0，候選 `git rev-parse HEAD:macos` 為 `c506e57c792122d9e9e1130f936aba4262ec1694`。未換版、未讀取或建立登入鑰匙圈項目。

[逐名清單](cases.tsv) · [反向驗證](reverse.tsv) · [跨版本測試原始碼](PortableBridgeCheck.swift) · [Linux 實測](linux.txt) · [外部呼叫端接法](../../../macos/README.md#程式結構)

## 分工與風險

- 將 Keychain 金鑰、裝置加解密、密碼匯出所需的隨機值與加解密移入 [AIROOMAppleStorage](../../../macos/Sources/AIROOMAppleStorage)。依賴從 Mac 模組指向 Core。兩個命令列工具仍只選 Core，Debug 以 `nm` 查兩個執行檔，均無 AIROOMAppleStorage 符號。
- SRP、DIP 與介面分離。沿用 StateProtector，另將密碼匯出需要的三項操作交給 PortableExportCryptography。兩者的金鑰來源與生命週期不同，宿主可只提供裝置保護。Core 決定 AIROOM1、AIROOMX1、版本與迭代上限、明文舊檔遷移、備份與還原順序。測試替身只存在測試目標。原版中未提供保護服務時的非 Mac 明文寫入分支已移除，缺少裝置保護服務會在建立目錄前報錯。缺少匯出服務會在遷移或開檔前報錯。
- 相容性代價。原有 Mac 預設建構式及靜態匯出入口由新模組提供。外部呼叫端須加入並匯入 AIROOMAppleStorage。Core 的獨立入口須明確指定兩項服務，停用匯出時傳入 `exportCrypto: nil`。裝置金鑰取用失敗時沿用既有錯誤處理。缺少服務的訊息改為跨平台說明。
- 比對 `165a2b7`，服務名、帳號、鑰匙圈讀取、新建及競爭後重讀、AES 封裝和解封的主體一致。匯出新增鹽長檢查，從產生隨機位元組到衍生密鑰和加解密的主體在扣除方法修飾詞改動後相同。
- 從 `06b37de` 累積差異含 #369。對照 I1–I21、候選 I22–I24，重點是存檔失敗保護、確認還原、備份順序和刪除回執。未改狀態儲存許可、使用者確認、復原順序、執行器事件或資料格式。WorkbenchModel 只增加匯入，架構預算通過。基線五份測資雜湊一致。
- 本批保留既有 SHA256Hashing、ZCode 的 CryptoKit 使用及檔案平台操作。#284 後續先處理共用雜湊、ZCode 離線加解密邊界，再做規劃 14 的檔案授權、工作副本、原子寫入、檔案身分與垃圾桶。尚未達到 #284 全部結案條件。

## 本機重跑

以下在候選的 macos 目錄執行。表內各批有重疊。[cases.tsv](cases.tsv) 的 `-` 代表該批未包含此測試。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
focus='AppleStorageTests|PortableExportTests|StorageBoundaryTests|ProtectedWriteTests|SavedStateCompatibilityTests|BackupPreviewTests|InterruptedMaterialTests|AttachmentImporterTests|testManualWritesWaitForLoadThenWorkInSavedMode|testEncryptedStoreAndLegacyMigrationWithoutDroppingData'
swift test --filter "$focus"
swift test -c release -j 5 --filter "$focus"
swift test
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

| 批次 | 結果 |
|---|---|
| full | 1,300 項，1,283 通過、17 跳過、0 失敗。比 #369 新增 10 項 |
| headless | 獨立套件未包含 Apple 儲存模組，238/238。比 #369 新增 7 項 |
| focus2、release | Debug、Release 各 59/59，名稱相同 |
| SwiftPM | 兩種組態分別驗外部 Mac 預設與自訂建構式、裝置鎖定、空資料匯出與開啟、兩種呈現端的 129 鍵雙語比對 |
| old | `165a2b7` 另加跨版本工具，23/23 |
| reverse/start、reverse/restored、reverse/rechecked | 隔離副本改錯前、還原 R01–R14 後、還原 R15 後均為 21/21 |
| obs/launch1 | 同源副本控制真實 OBS 1/1 |

以測試全名和結果核對 [#369](../CLIEvents214/cases.tsv) 原有 1,521 項與 [A 段](../ABaseline/cases.tsv) 原有 1,508 項，均無遺漏或退步。初次測試備份清單時，macOS 對同一目錄回傳 /var 及 /private/var 兩種 URL，導致一項測試失敗。改為解析符號連結後比較完整路徑，保留檔案位元組與備份筆數檢查，修後結果如上。

## 輸入、預期與實際

- [StorageBoundaryTests](../../../macos/Tests/AIROOMCoreTests/StorageBoundaryTests.swift) 在 Mac 和無畫面兩端分別驗無保護服務、遷移失敗、金鑰鎖定、沒有匯出服務、15 位元組鹽值、版本 2、迭代次數 65,538 的大端序、誤置於受保護檔案的明文。錯誤時保留來源及既有目的檔。金鑰失效時主檔、舊附件及原備份逐位元組不變。
- [AppleStorageTests](../../../macos/Tests/AIROOMCoreTests/AppleStorageTests.swift) 用臨時 AES 金鑰代替鑰匙圈取值。以原先的 AIROOM1 與 AES.GCM.combined 格式產生資料，新版讀取並另存，再用原格式直接解密核對。錯誤密碼及改動末位元組時主檔與匯出檔不變、無新增備份。保持相同密碼、鹽值和迭代數，僅更換驗證檔頭也被拒絕。
- 用 [PortableBridgeCheck.swift](PortableBridgeCheck.swift) 在新舊兩個獨立副本交互讀寫。各自加入 Tests/AIROOMCoreTests，從兩份 macos 目錄依序執行下列命令，三次共用同一新建空目錄 D。舊版自讀、新讀舊、舊讀新都通過。用不同 Unicode 正規化形式的密碼讀回，核對版本、時間、合成稱呼及附件四個位元組，錯誤密碼必須失敗。兩份隨機密文不要求相同。

```sh
D="$(mktemp -d)"
# 舊版
BRIDGE_DIR="$D" WRITE_FILE=original.export READ_FILE=original.export swift test --filter 'PortableBridgeCheck|PortableExportTests|ProtectedWriteTests|SavedStateCompatibilityTests'
# 候選版
BRIDGE_DIR="$D" WRITE_FILE=candidate.export READ_FILE=original.export swift test -j 5 --filter PortableBridgeCheck
# 回到舊版
BRIDGE_DIR="$D" WRITE_FILE='' READ_FILE=candidate.export swift test --skip-build --filter PortableBridgeCheck
```

## 反向驗證

獨立副本逐一核對 413 個檔案。按 [reverse.tsv](reverse.tsv) 在 macos/Sources 下每次只做一列的字串替換，只改指定次數，執行 `swift test -j 5 --filter '該列的類名/方法名'`，逐次核對目標 XCTest 確實失敗並還原。R06 只換第一處，R11 要同時移除兩端的檔頭驗證，才能排除兩端犯同一錯誤而往返仍成功的情況。R03 在準備舊備份時已經被擋下，另做 R15 只在金鑰失效時回退明文，確認測試同時抓到沒有拋錯與原檔遭覆蓋。

15/15 都出現預期失敗。R14 與 R15 結束並還原後，各執行一次下列命令，21/21 通過，413 個檔案再次比對一致。

```sh
swift test -j 5 --filter 'AppleStorageTests|StorageBoundaryTests|PortableExportTests|testEncryptedStoreAndLegacyMigrationWithoutDroppingData'
```

## OBS、Linux 與未驗範圍

- 比照 [OBS 驗收](../CLIEvents214/README.md)，同源隔離副本加上本機 LiveOBSRecordingCheck，既有正式版保持開啟。使用暫存存檔、測試金鑰替身、QA 設定檔與場景集合，先查無既有輸出，再由 WorkbenchModel 控制 OBS 33.0.3 錄影。替身回覆 Cold Start QA277，背景與字幕均出現。工位與直播同時工作時連按兩次全部中止，各取消一次。啟停各一次、沒有推流，原設定檔與場景集合還原，正式加密主檔 SHA-256 不變。
- `ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json recording.mkv` 得 5.250 秒、1920 × 1080、H.264／AAC。`ffmpeg -v error -xerror -nostdin -i recording.mkv -map 0 -f null -` 完整解碼成功。影片 SHA-256 為 `0db4c797db8f3985941fb475d41a519f90788cd09b0a3dc19f09e5d5efac042c`，僅留本機。
- Linux x86_64、Swift 6.4.3。將合併版與候選的 Package.swift、Core、Presentation、共用測試和測資分別放入乾淨暫存目錄。按 [Linux 工作流程](../../../.github/workflows/core-linux.yml) 核對套件目標及共用測試匯入，兩版都通過。實跑 `swift build --target AIROOMCore -j 4` 兩版都失敗，對照[四個既有阻擋](linux.txt)相同。未在 Linux 跑完整測試。暫存目錄已移除。
- 17 項預設跳過與上輪相同。12 項外部 CLI、模型目錄、發行與指揮室整合，1 項雙 VTS，4 項 ZCode 真實帳號。此次未另外啟動這些服務，未測 Windows、公開直播及真人鑰匙圈授權對話框。沒有把 CI、他人審查或先前實測算入本輪。
