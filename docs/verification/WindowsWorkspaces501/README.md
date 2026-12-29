# Windows 工作副本與 AI Room 回收區驗證

最新一輪為 [三審修正 b38454ff](review3/README.md)，涵蓋來源失聯、目錄掛載磁碟、重複專案副本、DeepSeek 測試修正及三平台重跑。

[二審修正 55bc8708](review2/README.md)，含手動取回、目錄連結、DeepSeek 17 份殘留、400 筆提示、專案提示及收據保護。

本頁保留初審前 `6d8d2028` 的結果。初審後的 `aafb19f0` 修正、Windows 真機 DeepSeek、OBS 重錄及完整對照見[第一輪複驗](review1/README.md)。

Codex · 基準 [aada2df1](https://github.com/GangeWang/AI-Room-Native/commit/aada2df1b0355e95288705e4a9a1c29b1e0b255f) · [分工與驗收表](https://github.com/GangeWang/AI-Room-Native/issues/501) · 程式 [6d8d2028](https://github.com/GangeWang/AI-Room-Native/commit/6d8d202821058028b76c5106bcb75ec658517b0f) · #497、#500、#501 第 1–6 項

## 使用方式

- Windows 在設定的儲存空間頁面開啟 AI Room 回收區。只有 AI Room 自己的副本與工作紀錄可以移入。沒有異動的工位換資料夾仍走原有清理方式。
- 第一次在閒置時查看，程式會嘗試移入舊版留下且可核實的停用快照。遇到使用中或無法確認的資料時保留原位。先關閉占用程式，再選取保留項目重試。後續重新整理不會再自動搬動剛還原的快照。
- 清單顯示已知的邏輯大小。未知大小不算零。已知合計達 1 GiB 時提醒，僅在使用者明確確認清理後永久移除選取的回收件。沒有定時清除。
- 還原不覆蓋同名項目。工位需是原來的話題、成員和資料夾，一般工作快照須先放回相符副本。來源失聯或身分無法證實時保留回收件。刪除專案須先在回收區放回副本，再從中斷清單復原專案與房間。
- 指揮室的工作樹留在原磁碟的 `.airoom-wip/.recycle`，私有 Git 儲存區保留在資料磁碟。請保留原磁碟與工作區，外部磁碟斷線時項目可能無法列出。兩邊先核對再移動，第二步失敗時只對仍能確認身分的副本嘗試回復。
- Mac 路徑與垃圾桶行為免改。Linux 維持原行為，系統垃圾桶另見 #503。未觸及原 .NET 產品的檔案處理。第 7–9 項的附件、備份、暫存，以及 Windows 換核端第 10–14 項，均不在本批結案。第 14 項中共用程式搜尋與啟動的後續歸 Core，須與 Windows 端公開共用路徑轉換的變更配合。

## 路徑和一致性

- 根目錄含分隔符 42 UTF-16 單位時，預設 8 碼的工位 work 前綴 68、專案任務與整合前綴 73，原先各為 96、133。實際計算以當次路徑和過濾後的檔案清單為準。碰撞會延長短碼，完整 UUID 仍是話題與專案識別。
- 使用相對路徑 180 個 UTF-16 單位且含漢字和一個代理對的檔案。子程序在深層工作目錄實際讀取內容。另測新增檔、舊格式超過 300 的副本、大小寫異常目錄、短碼碰撞、重開後套用與撤銷、超出 3 單位及過濾的建置產物。
- 工作目錄和子檔分開驗。Windows 工作用目錄 258／259，Git 工作目錄 257 起延用既有保護。正式工位、舊整合、個人目錄、一般唯讀、Codex app-server 和 DeepSeek 各驗其真正啟動的路徑。可使用的舊 DeepSeek 續談保留原工作目錄。測試使用合成資料和替身 CLI，沒有向正式模型送出內容。
- #500 的兩種檔名順序、取消占用後重試、啟用與停用快照、跨卷雙端、過期按鈕、同名替換、刪除中斷與同 UUID 不同副本均有獨立案例。回收區取代了舊的二次永久丟棄。舊客戶端的確認不能直接刪除。

## 設計複核

路徑解析與短碼保留由 WorkspacePaths 處理，預算計算與目錄啟動限制分開。原生 HANDLE、身分及同磁碟操作留在 AIROOMFiles。共用 Core 負責決定可回收的種類、用途與恢復條件。Host 負責使用者狀態與一次性清單權限，WinUI 只送已顯示的選取識別。工位檔案層只接收一筆必要的話題資訊，無須引入完整對話。保留既有注入式回收服務供其他宿主使用。

## 重跑

1. 在專案根目錄檢查 `git diff --check`、`python3 core/Scripts/check-core-graph.py`。Mac 與 Linux 依次跑 `swift test list`、`swift test --skip-build`、`swift test --package-path core/Packages/AIROOMFiles`、`swift test --package-path core/Packages/AIROOMCrypto` 及 `bash core/Scripts/test-workspace.sh`。另跑重播、宿主、執行、素材、媒體及 Release。Mac 加跑 SwiftPM 消費端、配套程式及 AIROOMNative Release。Linux 的無畫面重播用 ELF 相依檢查取代腳本末段的 Mac 載入檢查。
2. Windows 在 NTFS 路徑、已準備相依快取的簽出上跑 `python -B -X utf8 windows/Scripts/test_windows.py --base aada2df1b0355e95288705e4a9a1c29b1e0b255f --scratch <獨立建置目錄> --logs <獨立記錄目錄> --offline`。實測以同一組 4 實體核心的 Job Object 固定父子程序，Swift 和 MSBuild 平行度 4。完整探索後分批跑同一份清單，檢查每項只出現一次。合成雲端資料夾組使用獨立 NTFS 磁碟暫存區，其他組用系統磁碟的隔離暫存區。另跑 WinUI x64 Release 及舊 .NET 版的離線相容性測試。
3. Windows 路徑開關只用隔離目錄及合成案例。每次在新程序啟動，完成後還原並由另一個程序核對原值。正式程式不調整系統登錄或全域 Git。
4. OBS 以獨立的畫面、合成測試音和本機錄影進行。透過 AI Room 啟動及停止錄影，讀取字幕、核對停止次數，用 ffprobe 檢查容器，ffmpeg 完整解碼。核對原本的場景、設定與每份設定檔雜湊。測試錄影不公開。


## 作者實測

受測來源以 [檔案清單](sources.tsv) 的 SHA-256 比對。Windows 另移除舊 DiscardReview.cs 與 DiscardReviewTests.cs。三平台的主套件都由完整探索清單比對，分批及額外重跑不重複加總。測試環境為 macOS 27.3 arm64、Apple Swift 6.4，Linux 7.3.9 x86_64、Swift 6.4.3，Windows 11 x64 26300、NTFS、Swift 6.4.4、Git 2.56.1、.NET SDK 10.0.405。

| 平台 | 主套件通過 | 子套件與其他獨立測試通過 | 跳過 | 失敗 |
|---|---:|---:|---:|---:|
| macOS | 2,279 | 46 | 17 | 0 |
| Linux | 1,728 | 46 | 9 | 0 |
| Windows | 2,277 | 534 | 9 | 0 |
| 共計 | 6,284 | 626 | 35 | 0 |

- [逐套件結果](suites.tsv)與[逐例紀錄](cases.tsv)合計 6,910 通過、35 跳過。Windows 的 534 含 Files 59、Crypto 4、WinUI 用戶端邏輯 151、驗證器 18 和舊 .NET 產品離線回歸 302。WinUI x64 Release 0 警告、0 錯誤。這些數字不含 WinUI 人工點選。
- [35 項未執行](skips.tsv) 包含 Antigravity 真實服務 12 項、其他真實模型和 CLI 15 項、ZCode 4 項、GitHub 即時版本查詢 3 項、雙 VTS 啟動 1 項。未開通正式服務、真實模型及 VTS 的 opt-in。舊版 .NET 線上三組沒有選入離線批次，未算作通過。沒有新增跳過。
- [舊永久丟棄及舊路徑測試的接替關係](replacements.tsv) 逐一核對新版行為。舊的二次永久丟棄需求已撤銷，改驗舊命令不能執行、回收保有資料和清理另行確認。既有使用者資料沒有當測資。
- [Mac 23 與 Linux 18 道檢查](unix-checks.tsv) 含兩端各 27 項獨立工作區測試、Mac 無畫面 676 項、Linux 無畫面 674 項。Linux 用 ELF 做執行檔相依檢查。這些重播有重複案例，未再加進 6,910。
- [OBS 實錄量測](obs.json) 以 33.0.3 在 Mac 由 AI Room 啟停本機錄影。最後一版 1920 × 1080、H.264 與 AAC 48 kHz 雙聲道、5.317 秒，316 幀完整解碼，309 幀亮度高於黑畫面門檻。校準訊號 996.97 Hz，字幕與全部中止檢查通過。無直播，結束時關閉測試啟動的 OBS 並逐一比對 12 份設定，全部符合事前雜湊。

## 開發中失敗與更正

- 舊測試只找 retained- 名稱，另有一案用新建副本測舊版的 300 以上路徑。改驗真實的新舊目錄，分開檢查新建前拒絕、原有長檔原位讀取、寫回與撤銷。Windows 的 Host 提示仍有舊系統名稱，改由型別對應的呈現器提供 Windows 文字，路徑原文不做替換。
- 隔離工作區首輪沒有帶 WorkspacePaths。加入後，後續的還原憑證曾讓檔案層依賴完整 Conversation。改成只傳必要的識別欄位，兩端獨立套件均重跑通過。整合 #502 時也保留備份清單的 reports 訂閱。
- Windows 的合成雲端目錄測試在 C 槽試跑遇 Win32 363。在原驗收配置的 E 槽 NTFS 上，檔案樹整組 7 項通過。只確認這兩次環境與結果的差異，未證實單一原因。首輪 Release 驗證腳本保留舊基準，執行前便停止。改為確認 #502 基準再執行成功。
- 短碼重複保留、大小寫異常目錄隱藏寫回日誌、舊 UUID 與新短碼還原互撞，以及同一話題切換資料夾後誤接舊副本，均已加專門案例。事前核對與搬移時再次核對使用相同身分，保持先保留資料再處理失敗的原則。

## 反向驗證方法

- [非 Windows 的 10 組](non-windows/README.md) 由隔離驗證子代理在相同快照執行，兩端各三組正式 CLI 案例、兩組額外工作區案例。附實際補丁、逐例結果及還原雜湊。
- [Windows 的逐項改動、測試、失敗原因與還原結果](windows-reverse.tsv) 使用另外的測試副本。單一替換的案例跑原版、改動版、還原版三次。批次驗證在獨立原始碼副本加入受測分支，先跑未改的基準及不開任何分支的對照。每次另起程序只打開一個錯誤分支，只執行指定測試。最後逐檔回復來源、核對雜湊、重新編譯，再跑全部指定項目。正式程式不含這些切換機制。
- 重跑時只在拋棄式副本把表中 source 的 before 換成 broken，反斜線 n 表示換行。Swift 使用 `swift test -j 4 --filter 測試方法名稱`，F500 三項加 `--package-path core/Packages/AIROOMFiles`。C# 使用 `dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj -maxcpucount:4 --filter FullyQualifiedName~類別.方法`。確認是指定案例失敗，然後復原原始檔並依相同條件重跑。
- CL11 初次改到舊 Host 替換表，Windows 現在的標籤未經該處，測試仍綠。補驗改動實際 DeskPresentation 中文回收目的地，指定斷言失敗。DC07 初次卡在 SwiftPM 的 manifest 編譯，核對後只結束該編譯器，未執行測試不算命中。單獨再跑確實抓到錯誤接受被替換的 baseline。兩案都重新以原始檔測過，通過。

## NTFS 長路徑開關

[兩組相同案例](long-path-flags.tsv) 在系統原值 0 下 80/80，暫時改為 1 再跑 80/80。只測獨立路徑和合成資料，沒有重開機。Windows 11、NTFS、Swift 6.4.4。以完整套件相同的 Debug 建置，在新程序跑下列篩選。未另計進全量。若需重現請在已授權的測試環境確認兩個開關狀態。

\`\`\`sh
swift test -j 4 --skip-build --filter 'WindowsCopyLengthTests|WindowsCLIDirectoryTests|WindowsWorkspacePathsTests|WindowsCommandRetirementTests|WindowsRetainedSnapshot|SettingsRecycleTests|WindowsProjectRecycleTests|WorkspaceRecycleBinTests|WindowsRecyclePageTests|testDiscardRecyclesLongCopy|testBusyFileWinsOverLongPath|testDiscardFindsSharing|testAnOccupiedInactiveSnapshot|testAnOccupiedSnapshotStillStops|testPathsLongerThan260CharactersWork|testLongWorkingDirectory|testShortJunctionCannotHide|testLongWorktreeRootReports'
\`\`\`

以下是 Windows 本機記錄。測試後在 finally 內立刻回復原值，另以獨立程序讀回 DWORD 0。未改全域 Git。

\`\`\`text
BEGIN flag=0 2026-12-29T13:59:58.8240762+08:00
END flag=0 2026-12-29T14:00:59.5143633+08:00
BEGIN flag=1 2026-12-29T14:01:15.5780734+08:00
END flag=1 2026-12-29T14:02:04.7686314+08:00
RESTORED flag=0 2026-12-29T14:02:04.7726565+08:00
independent-readback 0
SHA-256 88adc0dc11f81d1ffea04398c29a20b85c6851fbb877bcaaf8bfb038bffe0d53
\`\`\`

## 執行限制與證據

[Windows 執行器](cpu.tsv) 記錄最終全量、反向、開關和重測的父子程序親和性、抽樣數、結束碼與日誌雜湊。四實體核心、8 邏輯處理器使用相同遮罩 255，合計 15,056 次子程序觀測。表中先前試跑與反向故意失敗的結束碼一併保留。早期曾依當時的單日授權用全部核心試編並選跑 49 項，未當成四核心全量結果，也沒有列入該表。這次的正式測試均在四核限制下重做。

以測試工作檔內容計算 SHA-256。專案的 .csproj 依 .gitattributes 簽出 CRLF，Git 物件儲存 LF。兩份移除的舊檔為 windows/AIROOMDesktop/Controls/DiscardReview.cs 和 windows/AIROOMClient.Tests/DiscardReviewTests.cs。以測試過的 87 份程式與測試檔逐檔核對後提交程式。文件不參與執行。

以上是作者和驗證子代理的本機測試。GitHub CI、Claude 複審與 Windows 換核端在 #501 補充的第 9、10、13、14 項實測，均未計入本表。未實測外部帳號服務、正式直播、真人操作或 ReFS。

［驗證 Codex 2026-12-29 14:03 +08:00］
