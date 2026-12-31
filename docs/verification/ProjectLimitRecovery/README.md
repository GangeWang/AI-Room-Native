# 共用 Core 第 2B 批的復原驗收

**#530 初審後更新**　[修正後的用法及驗收](first-review/README.md)對應程式 [1561a4dc](https://github.com/GangeWang/AI-Room-Native/commit/1561a4dccd1b099968e969f3d9a852e0f9ec6dd1)。下文保留初次送審紀錄。

- 保留後續做時，已確認部分會納入任務的新比較基準。之後若刪除、還原、放回或再編輯，會按新差異處理。僅在調整後的基準無法容納時，才同步該任務未動過、但其他任務已經刪除或縮小的檔案。原以 `kept-changes.json` 在合入階段過濾重複寫入的做法已移除。
- Mac 清單支援多選和全選。Windows 在檢查、處理副本期間會顯示進度。Windows 新式短目錄（例如 `flows/<8 碼>/t/<8 碼>`）搬移後，短名稱不足以證明完整的專案和任務身分。若超限且部分寫入的歸屬不能核對，仍須先備份並詢問，不會僅憑短名自動退回。
- 收據能讀取但格式損壞時，會比對現有副本。若檔案無法安全讀取或另一個成員同時修改同一檔案，仍會停下。刪除專案後，`round-recovery` 的備份會繼續保留。

［作者驗證 Codex 2026-12-31 15:44 +08:00］基準 [289b95be](https://github.com/GangeWang/AI-Room-Native/commit/289b95bed3e9ec32235d9e1d71ef0b9aed1fba1f)，程式提交 [ce1a880e](https://github.com/GangeWang/AI-Room-Native/commit/ce1a880e7087db6c98eb1a979356663b84db6c25)。涵蓋 [#527](https://github.com/GangeWang/AI-Room-Native/issues/527) 和 [#529](https://github.com/GangeWang/AI-Room-Native/issues/529)。下表為我在實機上的結果。GitHub Actions 和 Claude 獨立審查另計。

## 在專案室操作

開啟舊版專案，按「繼續」。原專案要到驗收才會寫入。

| 目前的副本 | 處理方式 |
|---|---|
| 有合入收據，整輪超限 | 已完成的工作不重派。寫回紀錄即使仍在，也不授權退回。勾選可移出的新增檔或變大的檔案，按「另存並縮減」。新增檔移出本輪，變大的檔案回到本輪開始時的版本。 |
| 部分寫入，只有存放位置變了 | 完整核對專案、輪次、任務、相對路徑和當前內容。兩次中斷間搬移也能接續。只讀取受信任副本，舊紀錄的字串只供核對。 |
| 已寫入部分檔案，紀錄不完整或互相矛盾 | 先保存可復原的內容，再詢問「保留目前內容」或「退回列出的變更」。不確定就取消。保留仍超限時接續縮減，原任務仍等待補充。 |
| 目前檔案已被其他人改成第三種內容、無法安全讀取或備份失敗 | 停止並保留資料。處理真正的內容衝突或儲存問題後再繼續。 |

視窗顯示的 `round-recovery/<識別碼>` 目錄獨立於任務與輪次。`files.json` 記下每個相對路徑。`saved` 對應變更前保存的檔案，`replacement` 對應退回版本。沒有實體檔案的一側會省略。備份完成才有 `complete`。要取回內容時，先複製到別處比對。若複製中斷而缺少完成標記，保留現場並重開專案繼續。程式不會把索引內文當作任意寫入位置。

每次縮減只處理勾選的項目。已處理項目不因取消下一次詢問而復原，備份仍在。選擇保留的變更若在補充後與當時及本輪副本都一致，合入會略過這筆重複寫入。這份比對紀錄沒有覆寫權限。其他人後來改過的內容仍由原衝突檢查處理。

若先保留，再明確勾選移出某一檔案，這份決定也會保存在該任務的復原紀錄中。下一次合入或重播時，若成員只改了其他檔案，先前移出的舊內容不會被加回。若再次修改了這個檔案，新版本仍可正常合入。若改回原始版本的是另一位成員，缺少使用者的縮減紀錄就會報衝突。

## 全量結果

| 實機 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Apple Swift 6.4 | 2,544 | 17 | 0 |
| Linux x86_64，Swift 6.4.3 | 1,986 | 9 | 0 |
| Windows 11 x64 NTFS，Swift 6.4.4、.NET 10.0.405 | 3,157 | 9 | 0 |
| 合計 | **7,687** | **35** | **0** |

[變更檔案與雜湊](inputs.tsv) · [套件結果](suites.tsv) · [類別清單](classes.tsv) · [新增項目](added.tsv) · [既有案例比對](compared.tsv) · [跳過逐項原因](skips.tsv) · [階段與原始日誌摘要](checks.tsv)

- 以 #526 的同名測試為基準，逐項比對 7,632 筆結果。三平台各多 28 項 Core 測試和一項 Host 測試，Mac 多一項原生視窗測試，Windows 多兩項 .NET 用戶端測試。額外 90 筆全部通過，既有跳過沒有增加。重播、反向和重跑不重複列入總數。
- Mac 的 23 階段涵蓋原生 App Release、SwiftPM Debug 與 Release 消費端、架構預算和獨立無畫面 808 項。Linux 的 18 階段含獨立 Core、圖形相依、Release、無畫面 805 項與 ELF 檢查。比對 Mac 2,394 個輸入、Linux 678 份檔案和 Windows 隔離版 100 個差異檔，22 個變更輸入均在各自適用的平台一致。
- Windows 用短路徑的獨立 NTFS 測試目錄，以舊隔離 checkout 加上已逐檔核對的現行差異檔。主套件分 [15 組](windows-groups.tsv)，用測試清單核對聯集、重複、遺漏、跳過與每項結果。另驗桌面 Release x64、[封裝及 611 個解壓檔案](package.json)、授權資料與[四組搬遷](migration.json)。未安裝或發布。
- Windows 啟動前核對實體核與超執行緒配對。全部作業共用同組 4 個實體核心，這台機器對應 0/1、2/3、4/5、6/7，遮罩 255。父程序限制後，以 Job Object 限制整個子樹，工具平行度設為 4。[取樣紀錄](affinity.tsv)共 2,049 筆子程序，觀測到的遮罩全數符合。短程序可能在取樣前結束。

## 中斷與重開

[三平台正式上限](boundary.tsv)各驗 2,001 個檔案和 268,435,457 位元組。移出一個 1 位元組的新增檔後分別回到 2,000 個檔案、256 MiB。重查清單成功、備份逐位元組一致、原檔未動、合入收據仍在。另以低上限測變大的檔案恢復基準、多次縮減、無效索引、確認後資料變更、備份毀損及取消重開。

Mac [22 組重播與四次強制結束](legacy.tsv)使用 `macos-v0.7.1` 的真實合入流程，先產生舊專案，再由這版讀取。成員和專案內容是合成的。

| 情境 | 筆數 | 結果 |
|---|---:|---|
| 第 1 至 4 筆後中斷、改名搬移 | 4 | 全部補充一次就完成驗收 |
| 第一次寫一筆、第二次在剩餘 0 至 3 筆後中斷，分別於中間及之後搬移 | 8 | 全部接回。舊紀錄中 `/tmp`、`/var` 與 macOS 對應的私有路徑寫法均有檢查 |
| 0 位元組、截斷的 JSON、缺少必要欄位 | 3 | 已備份，明確退回後補充一次並完成 |
| 合入收據已寫入，寫回紀錄仍在或已清 | 2 | 縮減後完成驗收，兩組都沒有再派寫入工作 |
| 第一次另存檔案後、等待選擇、退回第一檔後、已確認尚未繼續 | 4 | 在指定位置結束測試程序。逐一核對磁碟狀態，還原測試插入點並重編後全部接回，仍可找到原始備份 |
| 四筆已寫入、未完成合入、紀錄截斷，選擇保留後再縮減 | 1 | 修正前同檔衝突造成補充重送，修正後只送一次，一次到達驗收 |

[Mac AppKit 操作](appkit.txt)顯示中英文對話框，取消、保留、捲動並選取第 42 項，再驗「繼續」兩次、輸入補充、送出及完成本輪。Host 驗證取消與過期或重複回答，Windows 另驗導覽離開、錯誤索引與保留後銜接縮減。Windows 額度卡的「接著做」也改用相同的確認流程，這個入口已查程式接線並建置，未實際點擊。

[OBS Studio 33.1.0 實錄](obsSignalVerified-measurement.json)由 AI Room 啟停，5.250 秒，H.264 1920 × 1080、314 幀，AAC 雙聲道 48 kHz。合成音 996.97 Hz，畫面及聲音完整解碼。字幕、全部中止及移除測試音源通過，未推流。[12 份設定還原](obsSignalVerified-restoration.txt)。[五次錄影清單](recordings.tsv)最後一行為送審版本。影片只放在本機。第四次錄影通過後，測試副本缺少關閉 OBS 的腳本，設定已獨立核對復原。重試時遇到上次未正常結束的提示，該次沒有錄影。確認測試程序均已結束後，另存兩個屬於測試的空白執行標記，再以第五次實錄確認完整流程與乾淨關閉。

## 初次失敗與反向驗證

- [初次失敗清單](red.tsv)先在基準套入搬移測試，5 項中 2 項失敗。只驗合成路徑曾漏掉 macOS 雙重拼法，實際 0.7.1 連續中斷發現後補正式案例。保留後再縮減的額外實測亦抓到重送，修正前新增的回歸測試 24 項中 1 項報衝突。再將 28 項套到只處理保留的前版，3 個測試失敗，包含正常合入與重播會重新加入已移出的檔案，以及另一位成員還原的內容被覆蓋。修正後 28 項全數通過。
- 初次 24 個反向改動漏抓 R12、R18、R22。後續把敏感檔放在下一層，保證先超限再遇到讀取問題。另將錯誤操作配上有效列號，並分別改動保存檔和替換檔。補強後各案都由目標斷言抓到。再加 R25–R27 保護保留後的補充流程。R28–R31 分別移除縮減紀錄、放行其他成員還原的版本、略過真正新提案，以及在中斷重播繞過縮減決定。
- [反向逐項紀錄](review-reverse.tsv)列出檔案、原片段、刻意改動、失敗原因、測試名稱、第一個失敗位置及還原結果。每平台 31 項，共 93 項均由指定測試失敗，回復後通過。[正常與還原對照](reverse-controls.tsv)。
- Mac 與 Linux 分別在獨立副本逐項代換、重編、執行指定單案、核對結束碼與斷言，再還原原檔重編重測。Windows 在隔離副本編入條件，先以原版與未開條件的版本測試，每次只開一項，使用相同測試執行檔核對停用及啟用的單案，再還原全部來源重編。[Windows 逐項對照](windows-confirmation.tsv)記錄執行檔和日誌雜湊。

## 重跑方式

從倉庫根目錄、獨立測試資料和可寫的暫存區執行。關掉外部 CLI、真實 VTS 選項。Mac 本次使用 `-j 6`，Linux 使用 `-j 5`。Windows 先核對處理器拓撲，再限制整個程序樹，包括 SwiftPM 和 .NET 啟動的子程序。單設 `-j 4` 並不能限制所有工具。

### Swift 主套件與驗收

```sh
swift test list
swift test --skip-build
swift test --skip-build --filter 'ProjectLimitRecoveryTests|ProjectLimitPromptTests|ProjectMergeLimitTests'
swift test --package-path core/Packages/AIROOMFiles
swift test --package-path core/Packages/AIROOMCrypto
swift package show-dependencies --format json
python3 core/Scripts/check-core-graph.py
bash core/Scripts/test-workspace.sh
bash core/Scripts/test-material.sh
bash core/Scripts/test-execution.sh
bash core/Scripts/test-media.sh
swift build -c release --target AIROOMCore
```

Linux 另驗測試匯入模組、獨立 Core 建置和 ELF 連結。無畫面套件沿用[原有 Linux 驗證方式](../CoreProjects474/linux-headless.sh)，以 ELF 動態連結檢查取代腳本最後的 macOS XCTest 載入檢查。

### Mac

```sh
swift test --skip-build --filter 'ArchitectureBudgetTests|RoundLimitConfirmationTests'
bash .github/scripts/test-tested.sh
bash core/Scripts/test-headless.sh
bash macos/Scripts/test-companions.sh
bash core/Scripts/test-swiftpm-consumers.sh
bash core/Scripts/test-swiftpm-consumers.sh release
swift build -c release --product AIROOMNative
python3 -B docs/verification/ProjectLimitRecovery/replay_2b.py
```

- [重播程式](replay_2b.py)需要本地保有 `macos-v0.7.1` 標籤、Python 3 和 SwiftPM。預設以目前 HEAD 作為讀取版本。我在提交前實際用 `--worktree` 讀取工作樹。它在兩份新建的暫存目錄編譯，沿用 [0.7.1 產生器](../ProjectMergeRecovery520/second-review/Legacy526Producer.swift)，加入收據發布後的中斷點，再由 [Crash2B](Crash2B.swift) 於指定時機中斷當前版本。移除中斷點並重新編譯後，以 [Legacy2BReader](Legacy2BReader.swift) 與 [Kept2B](Kept2B.swift) 完成 21 加 1 組驗收。
- 在隔離副本把 [AppKit 重播](RoundConfirmationReplay.swift)和[專案室補充測試](../ProjectMergeRecovery520/ProjectResumeWindowCheck.swift) 放進 `macos/Tests/AIROOMNativeTests`，執行 `swift test --filter 'RoundConfirmationReplay|ProjectResumeWindowCheck'`。確認取消不移動檔案、保留後可以縮減，長清單能將最後一列捲到可見區。還原副本後再核對來源。
- [OBS 測試程式](../CoreDraftRecovery/mac/LiveOBSRecordingCheck.swift)使用獨立測試場景，開始前確認 OBS 已關閉、沒有錄影或推流，備份設定。啟用本機一次性的 WebSocket 密碼，以測試參數指定合成音、錄影目錄與輸出位置。透過 AI Room 連線、切換測試場景、錄影與全部中止，再以 ffprobe 和 ffmpeg 驗證音軌、幀數及解碼。首次還原先因新版 OBS 自動更新版本紀錄而停止，確認只有本次 33.0.3 到 33.1.0 的版本欄位和已知視窗、測試場景變動，才依備份還原。未變更使用者安裝的 OBS 版本。

### Windows

- 這次 Windows 測試機是 4 個實體核心、8 個邏輯處理器的限定範圍。預先核對各核心配對，設 `DOTNET_PROCESSOR_COUNT=4`、Swift `-j 4`、.NET `-maxcpucount:4`，停用 MSBuild 節點及共用編譯器重用。使用原倉庫 [Windows 測試程式](../../../windows/Scripts/test_windows.py) 的離線路徑，在 [檢查程式](../../../windows/Scripts/check_windows_tests.py) 核對前按 windows-groups.tsv 內的篩選式分批。檔案樹組使用與暫存工作樹同磁碟的短 TEMP，其他組使用另一個磁碟的獨立 TEMP。避免把這台機器的遮罩數值直接搬到其他主機。
- 另跑 `python -m unittest discover -s windows/Scripts -p test_checker.py -v`、`dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj`、`dotnet build windows/AIROOMDesktop/AIROOMDesktop.csproj -c Release -p:Platform=x64` 和舊 .NET 核心的離線驗證。封裝使用 `New-DesktopPackage.ps1`，解壓後經 `Test-DesktopPackage.ps1` 及 `Test-DesktopMigration.ps1` 核對。實際命令和離線來源設定可參考[前一批流程](../CoreDraftRecovery/README.md#重跑方式)。

### 額外案例及反向

- 三個平台各在獨立副本把 [Boundary2B](Boundary2B.swift) 放到 `core/Tests/AIROOMCoreTests`，執行 `swift test --filter Boundary2B`。這些測試建立 2,001 個小檔與一份 256 MiB 的檔案，不使用正式工作區。
- 依 review-reverse.tsv 的列逐案操作，先在副本找到唯一匹配的原片段，解開欄位中的換行與定位字元，代換為指定改動，再用 `swift test --filter '類別/方法'` 跑目標案例。確認執行到斷言並失敗。Mac、Linux 個別還原再測。Windows 同一份條件版的編號由環境變數 `AIROOM_B2_CHECK` 逐筆啟用，例如 `R25`，不設定為正常對照，當輪全部結束後還原來源並重編。不要將條件測試版當成正式版發行。

## 自審與範圍

- 單一職責。`InterruptedTaskMerge` 負責中斷紀錄與退回授權，`KeptTaskChanges` 只判斷已確認版本能否省掉重複寫入。`ProjectLimitRecovery` 做判斷和重新核對，`RoundFileArchive` 做另存、檔名對照及完整性檢查。Host 保管一次性識別碼，文字集中在 AIROOMWording，兩端視窗只送操作和列號。
- 依賴方向及相容性。沿用現有工作區及檔案服務，不在 Core 引入 UI 套件。新的跨模組入口限 package。未修改公開存檔結構、套件鎖定或工作副本上限。`kept-changes.json` 隨私有任務目錄清理，`round-recovery` 備份另行保留，會占用磁碟空間。
- 這次用真實作業系統、合成專案、模擬成員及 AppKit 自動控制。搬移用改名與重新開啟，未搬到第二台 Mac 或實際切斷電源。沒有真人鍵鼠、Windows 前景視窗點選、真實模型帳號、雙 VTS、對外直播、安裝發行版或變更正式資料。Windows 舊版 .NET 套件的 ZCodeAppServerLiveTests、ProjectFlowLiveTests、RoundtableLiveTests 三類外部服務另行排除。這和 Swift 既有 35 項跳過分開計。
