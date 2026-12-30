# #519 初審修正與複驗

［作者驗證 Codex 2026-12-30 18:32 +08:00］對照 [Claude 初審](https://github.com/GangeWang/AI-Room-Native/pull/519#issuecomment-8216880084)，由首版 `097f9695` 到 [f87b5c9a](https://github.com/GangeWang/AI-Room-Native/commit/f87b5c9a346dcacba2bd2f676f4308e790751090)。main 基準 `9dbe1a8c`，排除文件後的 CI 內容識別碼 `7bb11a0f27b891ea34fc07361dfd8d91756b68ba`。以下均為作者實測。[首輪驗收](../README.md)的數據分開保留。

## 本次變更與結果

| 項目 | 輸入及預期 | 實測 |
|---|---|---|
| P2　部分工作副本 | 待驗收時分別移除 baseline 或 work。讀回已存檔的報告，仍可駁回或安排工作 | 舊報告可以選重跑或沿用資料夾。已寫回且內容吻合時可駁回、加任務、繼續。三條路都只執行新增的工作 |
| P2　不可誤判的情形 | 空報告保留 preparing，應可駁回。另驗寫入紀錄、假冒資料夾的普通檔、完整副本及僅剩交易檔案 | 準備中可續做。其他情形拒絕不當取代，已存在的真實讀取錯誤不當成零變更。報告不能直接拿來寫回 |
| P3　清單讀取失敗 | 以 .env 令列舉失敗，拿掉阻擋檔後連續改動無關的畫面欄位十次 | 十次都沿用同一個失敗結果。手動重讀及驗收重新查檔。離頁、阻擋狀態、報告或語言變化會更新結果 |
| 測試缺口 1 | 取得確認所用的資料夾內容比對結果後，在同一個資料夾改一個位元組再複製 | 拒絕提交，清掉做了一半的副本，保留修改。重新比對後能通過 |
| 測試缺口 2 | 同一檔名 é.txt 分別用 NFC、NFD 表示。依檔案系統實際回傳的寫法選另一種拼法 | 精確檔名可讀。另一種拼法在原資料夾比對得到「缺檔」結果，在任務副本回報缺檔，沒有把兩者的內容混用 |

[9 個最初的失敗案例與另兩個回歸紀錄](regressions.tsv)逐項比對修正後的測試結果。Mac 首先在原送審程式加入測試，50 個案例有 9 個失敗。第一次修改後 53 個指定案例通過，但全量中的 `testProjectPanelReusesInspectionUntilRefreshReplacementOrFailedRecovery` 仍失敗。交易紀錄移除後只剩暫存檔，兩個目錄和準備標記都不在，第一版誤顯示空清單。我保留原本的視窗斷言，另用正式的 `testTransactionRemnantsAloneCannotStandInForAnEmptyReport` 證實同一問題。縮小可取代的條件後，含兩個反例的 [92 個指定測試](focus.tsv)通過，最終全量也重跑。完整移除整個副本與只留交易殘檔有不同的處理方式。

## 實際操作與負載

- **Mac 視窗及 Host**　[9 個額外測試](views.tsv)。用 NSWindow、實際 SwiftUI 驗收卡、編輯器及程式內的輔助使用按鈕動作。只有 work 或 baseline 時以有效意見按駁回，確認選項收到一次，注入取消回覆後保留輸入與原狀。只有 preparing 時驗空報告仍能編輯並保留過長的意見。另用共用 Host 的實際指令各跑兩種殘存副本，測重跑、加任務時沿用目前資料夾、繼續。Windows 另跑共用 Host 與桌面用戶端測試，沒有真人手動點 WinUI。
- **P3 實量**　在同一個 Mac Release 測試執行檔比較原版及本版的 ProjectAcceptance，其他元件相同。兩者各在負責讀取的入口加一個計數器。每個目錄 1,900 個檔案，每檔 100,000 個英文字母 A，合計 190 MB。另把空的 .env 放進 work。每隔 100 毫秒改一次 calls，共十次。觀察錯誤持續顯示及重掃次數。最後移除 .env 並關閉再進入，更新版確實重讀且顯示兩筆變更。
- **OBS**　用 OBS Studio 33.0.3 的專用場景和測試成員，AI Room 的 WorkbenchModel 啟動本機錄影。換場景、接收字幕、送入 997 Hz 合成測試音，執行全部中止，確認直播與工位工作取消、錄影停止。ffprobe 計幀、ffmpeg 解碼 H.264 1920×1080 及 AAC 雙聲道 48 kHz。[最終版 5.205 秒，311 幀，訊號 996.97 Hz](obsSignal519Final-measurement.json)。還原場景及設定檔，關閉測試啟動的 OBS，[12 份設定的雜湊全部吻合](obsSignal519Final-restoration.txt)。第一版曾另錄 5.250 秒、312 幀，未用來替代最終版。沒有推流或上傳影片。

| [Mac Release 對照](listing.tsv) | 第一次失敗 | 後續十次更新合計，含一秒等待 | 累計掃描 |
|---|---:|---:|---:|
| 原送審版 | 22.502 秒 | 207.780 秒 | 11 次 |
| 修正版 | 19.772 秒 | 1.047 秒 | 1 次 |

這是一輪特定內容的量測。兩版首次列舉都昂貴，取樣顯示大量純文字的內容檢查也在其中。主要改善是一般畫面事件不再重複掃描。不可用來推估其他檔案內容或 Windows 上的秒數。

## 最終版全量

| 實機 | 通過 | 跳過 | 失敗 | 新增 |
|---|---:|---:|---:|---:|
| macOS 27.3 arm64，Xcode 27.0，Swift 6.4 | 2,435 | 17 | 0 | 12 |
| Linux x86_64，Swift 6.4.3 | 1,879 | 9 | 0 | 12 |
| Windows 11 26300 x64，NTFS，Swift 6.4.4，.NET SDK 10.0.405 | 3,051 | 9 | 0 | 12 |
| **共計** | **7,365** | **35** | **0** | **36** |

- [本次 12 組統計與日誌雜湊](suites.tsv)。首版 [7,364 筆具名結果](../cases.tsv)用平台、套件、名稱和結果與這次新日誌逐一比對，原有項目皆保留，另有 [36 筆新增](added.tsv)。[各組前後比對](compared.tsv)依該組原有案例名稱排序、每行以「測試名稱、Tab、結果、LF」串成 UTF-8 並計算 SHA-256。[35 筆跳過](skips.tsv)逐名及範圍不變。
- [本批 57 份變更輸入](inputs.tsv)均核對雜湊，含這次改動的 4 份程式與 4 份測試。表中雜湊依實際取出的檔案計算。AIROOMClient.Tests.csproj 依 .gitattributes 使用 CRLF，與儲存庫內 LF 形式經 git cat-file --filters 轉換後一致。Mac 隔離副本 2,202 個輸入，Linux 668 份。Windows 測試目錄基底 `fb6e65e7` 至 main 只差 TODO，完整測試與反向驗證使用相同的修正版來源。#520 暫存試修已分離。三端皆跑根套件與 AIROOMFiles、AIROOMCrypto。
- [Mac 23 項與 Linux 18 項執行紀錄](checks.tsv)包括全量、依賴、重播、分層及 Release。額外無畫面測試為 Mac 712、Linux 709，Linux 另跑 29 個指定重播案例。Linux 最後的連結檢查照首輪使用 [ELF 驗證](../linux-headless.sh)，測試選擇與斷言維持。Mac 另執行架構預算、CI 重用規則、輔助程式和 SwiftPM 外部消費者 Debug、Release。
- [Windows 根套件 14 組](windows-groups.tsv)涵蓋 2,499 項，對照測試清單沒有遺漏或重複。另跑用戶端 180、測試檢查器 18、舊版 .NET 離線 302 項。額外建置 Release x64、隔離[封裝及授權](package.json)與[四個舊版資料遷移](migration.json)，核對 611 份解壓檔案。將測試用的 BoringSSL 來源換回舊修訂時，[只有改壞那次被拒絕，還原通過](notices.tsv)。沒有發版。
- [Windows 資源紀錄](affinity.tsv)涵蓋本機 9 項工作、2821 筆子程序觀測。先確認實體核心與 SMT 對應，四個核心共用邏輯處理器 0 至 7。工作及子程序受 Job Object 限制，觀測遮罩皆為 255，建置工具平行度設為 4。沒有調整機器的長路徑或其他全機設定。

## 反向驗證

[逐項變更、對應測試、失敗原因與還原證據](review-reverse.tsv) · [前後控制組](reverse-controls.tsv)。三平台各檢查 17 個條件，合計 51 次。每次要求指定測試實際失敗，編譯失敗或找不到測試都不計入。

| 範圍 | 刻意改壞的判斷 |
|---|---|
| R01–R07 | 不准取代半份副本、缺 work 就拒絕清單、拒絕空報告、錯用執行中的報告、放行未完成寫回、放行假目錄、放行完整副本 |
| R08、R09 | 拿掉複製後的內容比對、拿掉檔名 UTF-8 位元組比對 |
| R10–R14 | 只記住成功結果，關閉、報告改變、語言改變或進入阻擋狀態時仍使用舊資料 |
| R15、R16 | 手動重讀及批准時改用畫面上的快取 |
| R17 | 把沒有目錄也沒準備標記的殘存交易資料視為可重建的空回合 |

Mac 和 Linux 每次只替換一段，跑指定失敗案例後立即復原再執行。Windows 在獨立目錄先驗原版，再編譯有條件的變更。關閉所有條件時 12 個目標測試全過。用 `AIROOM_B2_CHECK` 每次只啟用單一編號，兩個共用同一行的條件保留各自開關。最後還原檔案、比對雜湊、重建並重跑 12 項。測試開關未進入提交的程式。

## 重新執行

全量依[首輪步驟](../README.md#重跑)。本次 Windows 指令的 `-Jobs`、`-j`、`-maxcpucount` 均限制為 4，使用相同的四核心集合。正式測試從乾淨根目錄執行。反向驗證用另一份拋棄式副本，按表格逐一替換，將指定測試名稱的類別與方法用斜線分隔。Windows 條件版編譯後可用 `swift test --skip-build -j 4 --filter`。

```bash
swift test -j 4 --disable-automatic-resolution \
  --filter 'ProjectModifiedRoundTests|ProjectMergeLimitTests|ProjectReportCompatibilityTests|ProjectAcceptanceTests|ProjectReopeningPromptTests|ProjectRoundRefreshTests|ProjectStoresTests|ArchitectureBudgetTests'
```

以下是 Mac 的額外驗收。需要 Python 3.9 以上及本機存在原送審提交。先執行[準備視窗案例](prepare-view-checks.py)，再以[同版比較腳本](prepare-listing.py)及[計數測試](ListingScanCheck.swift)驗 P3。測試目錄要在工作樹外，所有資料均為臨時建立。

```bash
set -eu
qa="$PWD/docs/verification/CoreProjects474/review"
lab=$(mktemp -d)
mkdir "$lab/windows" "$lab/listing"
git archive HEAD | tar -xf - -C "$lab/windows"
(
  cd "$lab/windows"
  selection=$(python3 "$qa/prepare-view-checks.py")
  swift test -j 4 --disable-automatic-resolution --filter "$selection"
)
python3 "$qa/prepare-listing.py" "$lab/listing"
(
  cd "$lab/listing"
  swift test -c release -j 4 --disable-automatic-resolution --filter ListingScanCheck
)
```

## 嘗試、限制與自審

- 第一版 Mac 全量發現交易殘檔問題後，停止舊 Windows 排程及舊 Linux 的反向腳本，兩者的未完成結果沒有計入。完整重跑用修正後的來源。舊 Linux 反向腳本離開時也通過該份輸入的還原檢查。
- 第一次額外視窗測試觸發真的確認框，已終止那個測試程序。其間共用 Host 測試沿用了「整個目錄消失」的斷言，與刻意保留半份副本的輸入不符。第二次改成驗證留存和缺失的兩側，Host 通過。但兩個 Mac 案例取消後還在等待長度錯誤。第三次以有效意見及注入的取消回覆檢查輸入保留、未派工，另用空報告測過長意見。這批 9 項與額外效能對照都不加進正式全量。
- SOLID 自審比對原先的重開、檔案比對、批准及錯誤呈現。Core 負責副本狀態、內容與儲存交易，Host 管理畫面快取，介面仍經既有動作取資料。相同判斷沿用於讀取和取代，無新公開介面、存檔欄位或 UI 相依。八個改動檔符合行數上限，`ProjectFlow.swift` 由 794 行降為 789 行。
- 未連線真實模型帳號、啟動雙 VTS、實查正式發版、使用真人專案或對外推流。舊 .NET 照首輪離線排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests、RoundtableLiveTests。GitHub CI 及 Claude 的驗收另計。[#520](https://github.com/GangeWang/AI-Room-Native/issues/520) 是已另開的舊版超限合入問題，未包含其修復。
