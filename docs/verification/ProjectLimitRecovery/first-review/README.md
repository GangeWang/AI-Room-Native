# #530 初審修正與驗收

［作者驗證 Codex 2026-12-31 18:25 +08:00］從[初審版本 1f530630](https://github.com/GangeWang/AI-Room-Native/commit/1f530630e9391f1bf531a9cd1dafcc2d4b40ea24)到[程式 1561a4dc](https://github.com/GangeWang/AI-Room-Native/commit/1561a4dccd1b099968e969f3d9a852e0f9ec6dd1)。依 [Claude 的初審](https://github.com/GangeWang/AI-Room-Native/pull/530#issuecomment-8249082176)重現，另用合成資料、模擬成員和實際檔案系統驗證。下列數字都是這次 Codex 作者測試，包含獨立測試副本上的檢查。Claude 的試作、之前的 CI 與上一輪結果未加進本次通過數。

## 修正結果

| 情況 | 初審版 | 修正版 |
|---|---|---|
| 保留後成員再刪除、還原、放回或重改 | [舊檔控制組](kept-edits-071.tsv)正確，但刪除、還原、放回後本輪與原專案仍是舊結果。重改一次停在執行中 | 真正 0.7.1 產生的 [5 個案例](kept-edits-071.md)全過。每個案例只派工一次，原專案在驗收前不動，驗收後逐檔核對 |
| 前一任務 100 MiB，成員兩份各 100 MiB，先前只合入第一份 | 保留後要求刪第一份，合入仍然報超限 | [三平台實測](capacity.tsv)一次進入驗收，兩張收據各為 0 與 1。第一份只留在備份，另外兩份和原檔內容正確。[重跑說明](ProjectCapacityReplay.md) |
| Mac 超限清單 | 單次建立與排版 2,100 列耗時 31.594 秒 | 相同方法量到 0.103 秒，4,000 列為 0.163 秒。可選連續列、全選、全部取消和捲到最後一列。[量測與互動紀錄](table/README.md) |
| 中斷後有空白收據、只有左大括號、或換行接 0 | 三種都停在 `invalidPhase` | 讀得到但無法解析的內容回到原本的副本比對。有有效收據仍優先採用，檔案實際讀取錯誤照樣停止。驗至原專案並核對沒有重新派工 |

[前版失敗的 8 項正式測試](red.tsv)含保留後 5 項與壞收據 3 項。保留後不動的對照組原本就通過。[上一輪 22 組舊檔重播](legacy.tsv)也重新執行，包括在另存中、等候選擇、退回途中及已確認待續做等四個時點結束測試程序，核對備份並重開。[實際上限](boundary.tsv)另驗 2,001 個檔案和 268,435,457 位元組，分別移出一項後回到剛好等於上限。

## 保留後為何更新任務起點

過去只在合入時過濾重複寫入。如果成員把檔案改回最早版本，差異清單根本不含這個檔案，仍會寫下完成收據。現在先存妥進度，再以當前受信任的副本盤點、比對使用者確認的各檔版本。在清除中斷紀錄前，只校正已確認的任務起點。若使用者隨後縮減，成員副本仍等於已確認內容才一起校正。其他尚未合入的提案保留。這一步不寫入本輪或原專案，不沿著紀錄內的舊路徑開檔。

- 對齊時，先檢查兩個副本預計的檔數和容量，先執行縮小的項目。操作使用獨立快照，避免讓剛被改寫的檔案和自己比對。遇到其他版本、寫回或中斷紀錄被換掉就停下。已驗更新起點後及更新工作副本後兩個中斷點，重開後只完成仍缺少的步驟。這兩個測試用同步拋錯模擬停止。
- 對齊完成後，A 不再改而 B 有改動時，保留 B 的版本。A、B 都有改動時仍要報衝突，即使 B 還原了原版也一樣。兩個舊測試改名以符合新語意。`testKeptPathsDoNotAuthorizeReplacingLaterSiblingEdits` 對應 `testKeptPathsLeaveLaterSiblingEditsAlone`，`testKeptEditRevertedToOriginalBySiblingStillConflicts` 對應 `testKeptEditRevertedToOriginalBySiblingRemainsOriginal`。另測雙方都改，以及兩者剛好改成相同內容。
- Windows 私有副本核對原始下載標記和屬性。新增檔保留 `Zone.Identifier`、`PINNED`、`NOT_CONTENT_INDEXED`，移出已縮減檔案前比對獨立快照。同名檔版本的標記或屬性有差異時擋下，避免把仍帶舊資料流的內容認成新版本。原有硬連結及自訂權限限制保留。

### 自審追加的容量問題

第一版修正把已保留的新增檔納入起點，可能讓任務基準超限。例如兩份任務原本都有 y、z。B 先刪 y、加 b。A 加 a、刪 z，寫入 a 就中斷。使用者保留 a 並移出 b，整輪只有 a、z，任務的比較基準卻還有 y、z，再加 a 就超過示例上限 2。[第一版兩個失敗](fitting-red.tsv)分別驗檔案數與總容量。

只有調整起點後預計超過上限時，才將另一個任務已刪除或縮小、而本任務從未動過的檔案同步到起點與工作副本。先核對檔案版本，兩邊容量都要合規，先記錄決定再動副本。未合入的刪除 z 仍會保留，新草稿不會被移除。[正式 2,000 檔案例](sibling-capacity-071.md)以 1,998 個共用檔加上 y、z，由 0.7.1 真的寫到 2,001 檔並中斷，驗收後逐一核對 1,999 檔、保留的 b 備份與派工次數。這次採用合成資料。

## 七項保護

[反向逐項紀錄](review-reverse.tsv)列出位置、實際代換、期望失敗、斷言或拋錯、回復結果與來源及日誌 SHA-256。以下為每平台都實際驗過的代表案例。

| 保護 | 反向編號 | 會抓到的異常 |
|---|---|---|
| 續做前先檢查本輪大小 | R35 | 繞過對話框直接續做時，在超限狀態仍先派工一次 |
| 備份後重查 | R36 | 未勾選檔案在備份後換成相同長度的內容，仍沿用舊確認 |
| 結案前再比中斷紀錄 | R37、R33、R34 | 等待期間或校正後紀錄換版、出現新寫回，仍可結案或移除紀錄 |
| 有未完成的寫回就停下 | R38、R39 | 本輪或同一專案的其他輪次正在寫回，仍可以縮減 |
| 已在執行時拒絕操作 | R40 | 專案或房間工作中仍開放確認 |
| Host 核對題號 | R41、R42 | 過期的回答或取消動到較新的問題 |
| 撰寫報告階段同樣處理 | R43 | 本輪進入檢查時遺漏縮減 |

R44–R46 另驗壞收據回退、非一般檔案的讀取錯誤與縮減決策。R01–R24 重驗初審時的合入、備份、確認及搬移。R25–R34 對應這次任務起點與副本校正。R47–R49 核對其他任務已讓出的空間、中斷重開和新草稿保護。

## 實機全量

| 平台 | 通過 | 既有跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Apple Swift 6.4 | 2,577 | 17 | 0 |
| Nyarch Linux x86_64，Swift 6.4.3 | 2,016 | 9 | 0 |
| Windows 11 x64 NTFS，Swift 6.4.4、.NET 10.0.405 | 3,190 | 9 | 0 |
| 合計 | **7,783** | **35** | **0** |

- [分套件](suites.tsv) · [測試類別](classes.tsv) · [新增測試](added.tsv) · [逐項跳過原因](skips.tsv) · [變更檔雜湊](inputs.tsv) · [各階段](checks.tsv)。與初審 7,722 筆逐項比對，兩個改名案例依上方列出的語意對應，沒有新增跳過。新增 96 筆。無畫面、重播、額外容量及反向測試不重複計入。
- Mac 23 個階段含 Debug 和 Release 套件消費端、架構檢查、原生 App Release、無畫面 838 項。Linux 18 個階段含獨立 Core、依賴圖、ELF、Release、無畫面 835 項。Windows Swift 主套件分 [15 組](windows-groups.tsv)，另測新版用戶端、舊版 .NET 離線測試、Release、[封裝 611 個檔案](package.json)、授權檔案與[四組搬遷](migration.json)。三平台共用的輸入逐檔核對過。兩次全量啟動之間找到雙任務容量問題，先前版本結果不列入最終數字。
- Windows 兩份隔離副本可同時進行，限定在同一組核心，副本驗證另將 Swift 平行度設為 2。Windows 主機先查實體與邏輯核心拓撲。父程序和每棵工作程序樹都用同一組 4 個實體核心，Job Object 的遮罩為 255，這台主機的配對是 0/1、2/3、4/5、6/7。編譯和測試工具平行度上限 4。[子程序取樣](affinity.tsv)共 3,103 筆均符合，短程序可能在取樣前已結束。取樣清單亦含測試程式先前選錯執行檔的嘗試，沒有把那些嘗試列為通過。初審 Release 量測及其預編譯另計，詳見[量測方式](ProjectRecoveryTiming.md)。
- [Mac 中英文確認視窗與專案室](appkit.txt)實際操作確認、取消、勾選第 42 項與續做，補充只派工一次。另用真實視窗做命中檢查與按鈕動作，⌘A 使用合成按鍵。沒有真人鍵鼠操作。
- [OBS Studio 33.1.0 實錄](obsSignalVerified-measurement.json)由 AI Room 連線、錄影、驗字幕、全部中止並移除校正音。H.264 1920 × 1080，5.205 秒，解碼 311 幀，AAC 雙聲道 48 kHz，合成音 997.06 Hz。未推流。[12 份設定](obsSignalVerified-restoration.txt)與啟動前逐一比對一致。影片只留本機。

## 重跑與限制

從倉庫根目錄在獨立資料目錄依[前版的三平台命令](../README.md#重跑方式)執行，另跑下列測試。Windows 要先核對本機核心配對，將整個程序樹固定到同一組至多四個實體核心才啟動，並限制工具平行度，勿只設定 `-j 4`。

```sh
swift test -j 4 --filter 'ProjectLimitRecoveryTests|ProjectLimitGuardTests|ProjectLimitPromptTests|ProjectMergeLimitTests|ProjectModifiedRoundTests'
swift test -j 4 --filter 'RoundLimitConfirmationTests'
python3 -B docs/verification/ProjectLimitRecovery/replay_2b.py
python3 -B docs/verification/ProjectLimitRecovery/first-review/kept_edits_071.py
```

- 原生視窗與兩支 0.7.1 重播腳本在 Mac 執行。送審前腳本讀本地變更用 `--worktree`。[100 MiB 測試](ProjectCapacityReplay.swift)在私有副本放入 `core/Tests/AIROOMCoreTests`，再跑 `swift test -j 4 --filter ProjectCapacityReplay`。
- Windows 反向的第一次嘗試誤把兩個 Host 題號案例交給 Core，實際執行 0 項，驗證程序判為失敗。第二次測試腳本的輸出路徑變數與結果表同名，個別反向尚未開始就中止，已將兩者分開。最終依方法選用 Host 或 Core 測試執行檔，重新執行整批，原始與還原對照均核對每項實際執行的方法和結果。
- 共用反向每平台 49 項，共 147 項。Mac 與 Linux 在獨立副本逐項代換，重編、跑指定單案、還原後再編譯重跑。Windows 將條件編入私有測試版，以 `AIROOM_B2_CHECK` 每次只開一項，比對同一執行檔的停用與啟用紀錄，最後還原來源、重編並重跑所有目標方法。重現時在對應檔中唯一匹配 `original`，將欄內跳脫的換行和定位字元轉回，換成 `mutation`，用 `swift test --filter '類別/方法'` 執行，核對的是測試本身失敗。清除條件並恢復原始檔。[還原對照](reverse-controls.tsv) · [Windows 逐項證據](windows-confirmation.tsv)。
- 另外 13 項專用反向連同共用程式共 160 項，均由預期方法抓到並還原。包含 [9 項 Mac 介面反向](table/reverse.tsv)、[3 項 Windows 進度反向](windows-progress-reverse.tsv)及 [1 項 NTFS 反向](ntfs-reverse.tsv)。NTFS 在獨立副本將保存替換檔標記改為關閉，重編後執行 `swift test --filter WindowsDownloadUndoTests/testKeptTaskRebasesDownloadedAdditionAndOnlyRemovesTheReducedDraft`，再還原重跑。Windows 每次代換一處後跑 `dotnet test windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj -maxcpucount:4 --filter "FullyQualifiedName~RoundLimitTests"`，確認指定測試失敗並還原重跑。
- Windows 190 MiB 及 3,000 檔耗時採初審版本的 Release [實測](ProjectRecoveryTiming.md)。最慢確認動作為 5.442 秒，因此在標題下增加目前專案的進度文字。驗證了狀態、切換專案、失敗復原及重入保護，也完成桌面版編譯，未實際點擊 Windows 前景視窗。沒有使用真實模型、雙 VTS、正式資料、拔電或跨兩台實體電腦搬移。舊 .NET 的三類外部服務測試仍依離線規範排除，與 35 項 Swift 跳過分開。

## 其他初審意見與自審

- 舊版完整識別碼搬移後能核對原路徑尾段。Windows 新式短目錄 `flows/<8 碼>/t/<8 碼>` 無法證明完整識別碼，搬移後不靠短名稱自動退回。有爭議的超限中斷仍先備份再詢問。
- 真正的第三種內容衝突仍安全停下，見 [#531](https://github.com/GangeWang/AI-Room-Native/issues/531)。刪除專案後 `round-recovery` 備份保留及提示見 [#532](https://github.com/GangeWang/AI-Room-Native/issues/532)。兩張單排在第 2C 批，這次不關閉。
- 責任分工。Core 在重新派工前建立正確起點，移除正常合入、中斷重播和預檢三處各自過濾寫入的需求。檔案存取沿用既有快照服務，校正時可要求保留完整替換檔資料。Mac 表格處理選取及重用，Windows 用戶端只呈現進度。未新增公開套件依賴、改變公開存檔格式或放寬上限。
