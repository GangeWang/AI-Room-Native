# Core 第一批驗證紀錄

> 三審後的本機備份、無附件匯入及撤回中斷驗證見[第四輪驗收](review4/README.md)。

> 二審後的唯讀檔案、搬遷與重匯驗證見[第三輪驗收](review3/README.md)。

> 初審後的修正和實測見[第二輪驗收](review2/README.md)。傳給 Codex 的 PDF 頁面已改用一般路徑，下方為首版紀錄。

［驗證 Codex 2026-12-29 20:33 +08:00］
本輪程式與測試為 `6f37fad5`，起點為 #504 合併後的 `2ab1f898`。四張單的驗收在同一張 PR 進行。#501 的兩端確認流程仍有效。本次未代替 Windows 換核端確認第 10–13 項或第 14 項的 Windows 專屬入口。

## 實際驗證

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Swift 6.4 | 2,339 | 17 | 0 |
| Linux 7.3.9 x86_64，Swift 6.4.3 | 1,788 | 9 | 0 |
| Windows 11 x64 26300，Swift 6.4.4，.NET 10.0.405 | 2,944 | 9 | 0 |
| 合計 | 7,071 | 35 | 0 |

本輪最終全量共 7,106 筆，與上一份 #504 執行表比對，跳過清單相同。

- [各平台與套件](suites.tsv)、[逐筆結果](cases.tsv)、[與上一份 #504 驗收表不同的案例](added.tsv)、[跳過原因](skips.tsv)。兩次驗收之間的 main 還整合了 #505、#507，差額不能全算成本 PR 新增測試。使用 SwiftPM 發現的完整名稱比對案例開頭和結果，Windows 另核對倉庫的判定程式。重跑、聚焦和反向不重複加總。
- [程式與測試檔案指紋](inputs.tsv)、[各檢查結果](checkpoints.tsv)、[Windows 四核心限制](affinity.tsv)。Windows 一律共用邏輯 CPU 0–7，對應實體核心 0–3。啟動前檢查硬體配對，設 Windows Job 親和性遮罩 255，限制 SwiftPM 和 MSBuild 平行度為 4，抽查子程序，移除測試程序的備份和還原特權。共 15 批 Windows Job，實際抽查 8,310 筆子程序，均為 255。包括前期探針、失敗重試與反向測試。
- 合成附件與測試身分均在隔離資料夾。Mac 和 Windows 的密碼匯出使用平台實作，Linux 採既有測試替身。舊 Windows .NET 另外排除 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests` 三類連線測試，未列入離線分母。
- 容量限額和來源檔案類型照舊。這輪未呼叫付費模型，沒有發出公開直播，沒有真人點選 WinUI、實際開啟 Claude 或 Codex 桌面 App、建立網路分享、拔除實體磁碟或測試 ReFS。

## 按單號重跑

### #501 第 7、9 項　檔案收取、材料、送出、匯出與匯入

1. Windows 11 NTFS 用 UTF-16 計算一般絕對路徑，延伸前綴另計。先用 328 單位的合成文字檔查證。普通拼法可讀內容，讀不到屬性的檔案大小。延伸拼法能讀到 5 位元組，但用 Foundation 的 URL 目錄列舉仍傳回空陣列。檔案 I/O 在 AIROOMFiles 轉換路徑，目錄改用既有的 TransactionFiles 逐筆列舉。
2. `WindowsHostPathTests` 依次傳入 259、260、300 的一般路徑及 picker 的延伸拼法，逐筆送 `desk.attach`、`attachment.read`、`desk.submit`。以中文文字檔、PNG 和 PDF 對照讀回的 Base64、替身收到的原文和兩個二進位檔。等待單次回覆和明文清理。沒有透過選檔器操作。
3. `WindowsAttachmentPathTests` 測工位、圓桌、頭像、文字型成員拒收非文字、圖片參考和 PDF。用 263 單位的資料根存入三份附件與狀態，關閉重開後匯出，再讀回並匯入獨立新資料根。逐筆比對 UUID、內容與筆數。用 260、300 的來源和暫存根將兩頁 PDF 經 WindowsPDFRenderer 轉成兩張 JPEG，讀取交付路徑並確認暫存清除。
4. 以隔離目錄拒絕列舉，確認舊匯出檔逐位元組不變。損毀或遺失的文字、缺少存檔服務、第二個二進位附件不存在、重複圖片、無效或重複 UUID、匯入與既有 ID 衝突、重複匯入相同內容、重新導向的目錄、最後一次狀態發佈失敗，都有獨立案例。預期保留原始存檔和既有檔案，失敗不得留下本次安裝的新附件。

### #501 第 8 項　備份

- `WindowsBackupPathTests` 讓最終備份名達 259、260、300 單位，另測備份資料夾本身也超過 260。查證重新載入清單、預覽、第一次還原前的保險備份、還原回原內容、刪除及保留其他備份。
- 建立拒讀來源、無法辨識的目錄、損毀備份、私有資料夾轉向和拒絕列舉的隔離案例。來源或備份不可用時不得覆寫，讀取權限恢復後可重試。第一輪合成測試拒絕讀取屬性但仍能取得中繼資料，該測試的 5 個斷言失敗。後來改成先確認內容讀取確實失敗，另用無法解析的來源驗證中繼資料讀取錯誤。
- `WindowsBackupReadTests` 由 Host 驗證普通及 picker 長路徑預覽、短裝置名稱防護、預覽後再核對、清單讀取失敗與重新整理。WinUI 額外顯示無法讀取的原因，和沒有任何備份的情況分開。

### #501 第 14 項　共用程序邊界

- `WindowsExecutablePathTests` 複製系統 tar.exe 到隔離位置並命名為 dsh.exe，測試 259、260、300 單位的明確指定、PATH、版本、實際啟動和鄰近程式尋找。分開改變工作目錄和 TEMP，保留 258 可啟動、259 起明確拒絕的工作目錄規則。測試替身不代表官方 DeepSeek 安裝提供原生入口。沒有放行 .cmd。
- `WindowsImageTests` 測寬字元、截斷、讀取錯誤、長度上限及裝置名稱。另以真實 Windows Host 驗證啟動。將同一份測試用 Debug airoom-host.exe 複製到不同的中文子目錄。完整名稱按 UTF-8 分別為 126、259、260、261、262、263、264、270、283、300 位元組。每輪用新的短資料目錄及獨立使用者環境啟動，讀取 hello、送出協定 1 的 start 和 quit。10 組均回應且正常結束。[執行檔指紋與每組結果](host.json)

上述 Host 路徑按 UTF-8 位元組計算，與 NTFS 的 UTF-16 路徑邊界分兩種測試。並未把整份發行 ZIP 解壓啟動測試列為本次成果。
- 本批不處理各廠商自動安裝目錄掃描、VTS 專屬定位、WinUI 的選檔器截字或 Explorer。這些入口和使用者指定執行檔、PATH、共用程序啟動各自驗收。

### #508　桌面連結

Mac、Linux 和 Windows 以真實資料夾呼叫 Claude 和 Codex 的連結產生函式。另在 Mac 用實際程式輸出交給 Node.js v26.15.1 的 `new URL(link).searchParams`。對照 `a+b`、`a b`、`c++`、`a%2Bb`、含百分號、井字號、引號、分號、中文、表情及含 `&path=` 等 10 種名稱。兩個入口各 10 項都準確讀回所選目錄且只有一個欄位。[解碼結果](desktop-urls.json)

### #509、#511 與 #504 四審指定案例

- #509 以當下實際的保留檔路徑計算至 259、260、261、262 單位。先讀回 ACL 確認變更成功，才驗證原件身分、下載資料流、復原日誌和拒絕自動還原。產品的權限判斷不變。
- #511 使用暫時 DOS 磁碟代號指向隔離資料夾，驗證根目錄 Git 倉庫建工作樹、提交、交付、回收和還原。先驗代號未使用，清理只移除精確相符的映射。另驗普通工作目錄、junction 和 Volume GUID。
- #504 把掛載資料根內的 `desk/copies` 改成指向另一個隔離資料夾的 junction。讀取私有目錄及寫入收據都必須拒絕，外部檔案維持原樣。

## 指令與邊界

下列指令由專案根目錄執行。使用隔離資料目錄，關閉真實模型與 VTS。Swift 先在根目錄和各子套件建置。Windows 先核對 CPU 拓撲並固定整個 Job 的 CPU 限制再執行，單獨指定建置平行度不會限制測試子程序。

```sh
swift test list
swift test --skip-build
swift test --package-path core/Packages/AIROOMFiles
swift test --package-path core/Packages/AIROOMCrypto
python3 core/Scripts/check-core-graph.py
bash core/Scripts/test-workspace.sh
bash core/Scripts/test-material.sh
bash core/Scripts/test-execution.sh
bash core/Scripts/test-media.sh
swift build -c release --target AIROOMCore

# macOS
bash core/Scripts/test-headless.sh
bash macos/Scripts/test-companions.sh
bash core/Scripts/test-swiftpm-consumers.sh
bash core/Scripts/test-swiftpm-consumers.sh release
swift build -c release --product AIROOMNative
```

Linux 無畫面重播保留既有案例和依賴檢查，用 ELF 的 `file` 與 `readelf -d` 核對動態依賴。macOS 腳本結尾的 Apple 測試包檢查只適用 Mac。執行系統原生程序時使用各自平台的 Swift 工具鏈。

```powershell
swift build --build-tests -j 4
swift test --skip-build -j 4 --filter "WindowsHostPathTests|WindowsAttachmentPathTests|AttachmentDeliveryPathTests|DesktopHandoffPathTests"
swift test --skip-build -j 4 --filter "WindowsBackupPathTests|WindowsBackupReadTests|BackupPreviewTests|WindowsImageTests|WindowsExecutablePathTests"
swift test --skip-build -j 4 --filter "WindowsDownloadUndoTests/testChangingAccessOnRetainedPathOf|testAccessChangedAfterMovingStillRetainsTheOriginal|testDriveRootRepositoryClonesCommitsDeliversAndRestoresBothDirectories|WindowsRecycleVolumeTests"
python -B -X utf8 -m unittest discover -s windows/Scripts -p test_checker.py -v
dotnet build windows/AIROOMDesktop/AIROOMDesktop.csproj -c Release -p:Platform=x64 -maxcpucount:4
dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj -maxcpucount:4
dotnet test windows/AIROOMCore.Tests/AIROOMCore.Tests.csproj -maxcpucount:4 --filter "FullyQualifiedName!~ZCodeAppServerLiveTests&FullyQualifiedName!~ProjectFlowLiveTests&FullyQualifiedName!~RoundtableLiveTests"
```

Windows 另依 `windows/Scripts/test_windows.py` 跑全量，指定 PR 基底、短建置路徑和獨立日誌位置。為了控制命令列長度，將根套件測試按照 `swift test list` 的完整名稱分組。WindowsFileTreeTests 在測試資料磁碟執行，跨卷案例在另個磁碟的 TEMP 執行，其他組控制篩選展開後的命令列長度。逐組保留原本的檢查邏輯，確認聯集等同發現清單且沒有重複。

[Windows 聚焦與開關紀錄](windows-boundaries.tsv)。先跑 59 項，1 項備份前置條件不成立，修正後的 70、74、77 項各次聚焦測試通過。長路徑開關在 Windows 上會影響其他新程序，測試前等待獨占空檔。每次分開以新程序跑關閉和開啟兩組，還原後再由另一個程序讀回。不變更 Git 全域設定，不重開機。

補上圖片和 PDF 路徑、重複圖片及匯入保護前，兩種設定各有 50 項通過。完整送審版在關閉、開啟時各有 53 項通過，兩次結束後獨立回讀登錄值均為原來的 0。

## 反向驗證

三個平台分別核對 8、9、39 組，共 56 次變異。同一處在不同平台的結果各計一次。這些次數未加進全量。Mac 由同批的獨立子代理執行，我另核對來源和結果。Windows 與 Linux 使用各自的隔離副本。

- [Mac 8 組](mac-reverse/README.md)與[逐項雜湊](mac-reverse/reverse.tsv)。逐處直接改原碼、重編、只執行指定案例，逐次復原並重測。原版與最後復原的整組各 9 項通過。第一次套件描述檔未能在受限環境編譯，沒有計為命中。
- [Windows 39 組與 Linux 9 組](review-reverse.tsv) 包含原碼、替換片段、預計失敗點、實際錯誤類別和日誌雜湊。Windows 共用 31 個指定案例，Linux 共用 8 個。先確認原版通過，再於隔離副本編譯受測變異的條件分支。全關時仍須通過。逐次只啟用一個分支，要求正好觸發該案例失敗。全部復原並比對來源後，重新建置並執行完整指定組。測試開關只存在驗證副本。
- 可在獨立副本按表中 file、original 及 mutation 重跑單組。將反斜線 n 解作換行、反斜線 t 解作定位字元時，注意保留 Swift 原碼中的字串跳脫。執行 `swift test -j 4 --filter '測試類別/測試方法$'`，確認改動前通過、改動後只有指定案例失敗、復原後通過。Windows 路徑退回舊拼法時使用 LongPathsEnabled=0。未執行到案例、編譯失敗或跳過均不算命中。

## OBS 實機錄影

在 Mac 使用隔離的 AI Room 測試開啟與停止 OBS 33.0.3 本機錄影，驗字幕、停止和工作取消。H.264 1920 × 1080、AAC 48 kHz 雙聲道，5.269 秒。完整解碼 315 幀，其中 309 幀亮度高於門檻。輸入 997 Hz，量到 996.97 Hz。12 份設定還原後雜湊全數相符。[錄影量測](obsSignalB1-measurement.json)

## 設計複查

檔案模組處理路徑拼法和目錄檔案操作，程序模組負責映像定位與程序啟動。Core 沿用既有的材料交易處理匯入，將最後的存檔發布當成提交點。附件儲存庫負責檢查附件目錄和相同 ID 的內容，工位與茶歇室走同一套暫存準備和清除流程。Host 保留預覽身分、錯誤和重新整理狀態。WinUI 只決定如何呈現。未新增 UI 相依到 Core。

簽核只涵蓋上述作者驗證。GitHub CI 和審查者的結果另計。
