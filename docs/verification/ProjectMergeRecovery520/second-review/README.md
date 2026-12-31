# #526 初審後的修正與驗證

［作者驗證 Codex 2026-12-31 10:53 +08:00］對照 [初審版本 9a9e3ad4](https://github.com/GangeWang/AI-Room-Native/commit/9a9e3ad4b7cd06ccdd6691c3b3072e7a2b37cbd9) 與[本輪修正 730490a3](https://github.com/GangeWang/AI-Room-Native/commit/730490a30f1849229fa2f09550e722da1df796f2)。[Claude 初審](https://github.com/GangeWang/AI-Room-Native/pull/526#issuecomment-8241394665)提出的兩個問題與三項測試缺口都屬於 #520。[前次驗證](../README.md)保留作為歷史記錄。

## 修正範圍

| 條件 | 原先結果 | 本輪實測 |
|---|---|---|
| A 退回後，B 完成同一路徑的不同內容 | 再次繼續會卡在衝突，補充送達 0 次 | 保留 B 的內容，A 收到一次縮減要求，從原任務副本修改，最後成功驗收 |
| B 新增相同內容、刪除同一檔案 | B 仍顯示完成，但下次繼續時 B 的成果被 A 的舊紀錄退掉 | B 的新增、刪除均保留，包含 A 尚未實際寫入就中斷的情況 |
| 其他任務讓本輪空出容量 | 即使沒有新要求，也可能將等待縮減的舊內容重新合入 | 等待中的 A 不會再次合入或派工 |
| 0.7.1 續做中再次中斷 | 第二份寫回紀錄取代第一次的證據 | 核對目的地，合併兩份紀錄。相同路徑的前後來源必須逐位元組相同，重播可重複進行。目的地錯誤、互相矛盾、單份重複或已退回又出現新寫回，均停止並保留兩份 |
| 原檔較長、退回後本輪超限 | 原有保護缺少專門測試 | 10 位元組上限，既有 9 位元組，將 1 位元組改回 2 位元組。兩次都攔下，保留標記 |
| 已保存繼續決定，但儲存復原進度失敗 | 原測試只核對狀態和派工 | 現在也要求回報 storageUnavailable，確認標記仍在、零派工、從最後成功的存檔重試只送一次 |
| 新增檔案的紀錄卻列出非空舊來源 | 原測試只比對實際存在的舊來源 | 拒絕退回，檔案與原紀錄保持不變 |

[正式測試](../../../../core/Tests/AIROOMCoreTests/ProjectMergeLimitTests.swift)共 31 項。Mac 在初審程式加上第一組測試時，29 項中有 10 項失敗，包含舊的「標記原封不動」期望改為驗證已失效。修正後同組和相關流程 86 項通過，再加兩項測試保護比對期間紀錄被換掉、另一份寫回不得啟用已退回的標記。[個別結果](focused.tsv)中 absent 表示該輪未選入。

## 設計和自審

- 使用原本的私有中斷紀錄。正常的合入遇到零筆改動會直接記收據，0.7.1 和本版都不會為它寫交易紀錄。因此目的地相同且 edits 為空可代表「已退回、等待新要求」。舊的空物件仍不能授權退回任何檔案。
- 先核對所有路徑及目前內容，再檢查紀錄版本、退回該次寫入，並在同一目錄把新紀錄寫完再原子替換。即使第一次寫入尚未發生，仍須消除舊的退回權限。任何一步失敗均停止本次復原。再次讀到已退回的標記時，先攔住舊合入，再略過舊任務的逐檔比對。保留本輪的容量與完整性檢查。
- 雙紀錄先發布合併結果，再核對第二份版本並清掉已合併的寫回紀錄。中途停止時可辨認重複資料。修改來源從本機副本推導，不能用紀錄內的任意字串找檔案。既有補充收據及確認存檔後才能移除標記的順序保留。
- SOLID 自審涵蓋任務狀態、寫回、回復與存檔順序。排程仍由 FlowMergeRecovery 負責，協調器確認存檔，InterruptedTaskMerge 核對與更新紀錄，WorkspaceStaging 提供副本和容量檢查。沒有新增公開 API、使用者存檔欄位、UI 相依或套件。WorkspaceStaging 790 行，ProjectFlow 794 行，測試檔 820 行。Mac 與 Linux 編譯對照初審版無新增警告。
- 整輪已完成合入且超限、沒有待續紀錄的舊版副本，另列 [#527](https://github.com/GangeWang/AI-Room-Native/issues/527)。排在 #520 後的第 2 批後續（2B），另送 PR。

## 全量結果

| 實機 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Apple Swift 6.4 | 2,498 | 17 | 0 |
| Linux x86_64，Swift 6.4.3 | 1,941 | 9 | 0 |
| Windows 11 x64 NTFS，Swift 6.4.4，.NET 10.0.405 | 3,109 | 9 | 0 |
| 合計 | 7,548 | 35 | 0 |

[分套件](suites.tsv) · [類別](classes.tsv) · [39 次新增正式測試](added.tsv) · [既有 7,544 筆名稱與結果比對](compared.tsv) · [跳過原因和來源](skips.tsv) · [輸入雜湊](inputs.tsv) · [各階段記錄](checks.tsv)。每平台新增 13 項。全量只計入各平台主套件、Files、Crypto 及 Windows 的 Client、checker 與離線舊 Core。其他重播和反向測試不重複加總。

- Mac 23 個階段，包含原生 App 的 Release 建置、SwiftPM 內外部引用和架構限制。另核對 764 項無畫面驗證及 27 項工作區驗證。
- Linux 18 個階段，另驗 ELF 載入、相依、761 項無畫面驗證和 27 項工作區驗證。
- Windows 以同一組 4 個實體核心跑所有工作，拓撲為邏輯處理器 0–7，親和性遮罩 255。父程序限制後用 Job Object 讓所有子程序繼承，各工具平行度上限 4。抽查 [3,628 筆子程序](affinity.tsv)，包含啟動失敗的紀錄。短程序可能在取樣前結束。SwiftPM 依清單分 [14 組](windows-groups.tsv)，檢查各組無交集且聯集等於完整清單。另驗 Release、[封裝與解壓](package.json)、授權清單及[四組搬遷](migration.json)。只在隔離位置建置，沒有發布。

## 另外重播

1. [0.7.1 的 18 組實測](legacy.tsv)在 Mac 進行。取 macos-v0.7.1 的 6a5ad472，只在隔離版交易迴圈插入指定位置的程序退出點。由[舊版寫入端](Legacy526Producer.swift)建立真實副本、計畫與紀錄，前一任務 2 MiB，A 另加 255 MiB 並新增、修改、刪除小檔。第一輪在寫入 0 至 4 筆後中斷。雙中斷先寫 1 筆就退出，舊版續做時再寫 0 至 3 筆退出。每種各試立即補充，以及先空按兩次再補充。[本輪讀取端](Legacy526Reader.swift)確認補充只送一次、先前成果保留、驗收前原專案不變、驗收後新增修改刪除正確。從頭重跑隨附腳本也通過。最初產生器核對路徑時曾把 macOS 的兩種暫存路徑拼法判成不同，修正測試端後從頭產生。
2. [三平台交錯測試](overlap.tsv)每台有 256 組。用[同一份測試](Overlap526Check.swift)遍歷 4 筆效果已套用的 16 個子集合，交叉 B 的不重疊、相同、不同、騰出容量四種情境，空按 1 或 3 次，以及保留或丟失復原進度兩種狀態。逐次核對 B、本輪、原任務、原資料夾、最後驗收。丟失進度在此模擬未提交的記憶體狀態，正式協調器另有實際拒絕存檔測試。
3. [AppKit 測試視窗](appkit.txt)在 Mac 以程式操作正式 ProjectRoomView 的輸入框和按鈕。連按兩次繼續、點名並補充、再繼續，只送出一次。[三平台 Host 與八種部分寫入](host-and-journal.tsv)另驗 HostSession 的送出及續做，並從正式交易取得紀錄重播新增、修改、刪除已套用的組合。
4. [OBS 33.0.3 實錄](obsSignal526-measurement.json)由 AI Room 啟停。H.264 1920 × 1080、AAC 48 kHz 雙聲道，5.184 秒、310 幀，整段解碼，997.06 Hz 合成音、字幕、全部中止、測試來源移除都通過。沒有推流。[12 份設定](obsSignal526-restoration.txt)關閉後與事前雜湊一致。影片只在 Mac 本機保留。

## 反向驗證

[逐項變更、測試、預期原因、實際失敗與還原](review-reverse.tsv)涵蓋 R01 至 R38。三平台各 38 項，總計 114 次指定斷言抓到錯誤。[前後對照](reverse-controls.tsv)及[Windows 兩種執行方式](windows-confirmation.tsv)可核對輸出雜湊。

- R01–R21 重驗原本的派工、收據、暫停、存檔守門、比對、退回與裁定。R22–R25 分別拿掉退回後停用、零寫入時停用、等待時略過舊內容比對、等待中禁止重新合入的保護。B 的成果消失、補充未送達或舊合入提早發生，對應測試失敗。
- R26–R31 破壞聯集、兩端來源比對、不得復活退回紀錄與退回前的版本檢查。R32–R34 逐一移除退回後總量檢查、存檔失敗提示及新增檔的空來源檢查。R35–R38 允許第二份中重複路徑、漏清第二份、只留第二份、直接串接重複項目。各次均以單一指定測試失敗為判定條件。
- Mac 和 Linux 在獨立副本每次只代換一段，重新編譯執行該項，立即還原來源、重編同一項，再核對整套 21 項對照測試與來源雜湊。Windows 在獨立副本編入 38 個有條件的變更，先關閉所有條件跑對照，再每個新程序只啟用一個。還原全部原始檔後重新編譯，21 項全過。這些變更只存在測試副本。
- Windows 第一輪 R07 在 SwiftPM 讀取 swift-asn1 清單時，編譯程序五分鐘以上無輸出且沒有子程序。我核對程序來源後停止這個編譯子程序，當次 R07 跑了 0 項，沒有列為抓到錯誤。其餘 37 項均觸發斷言。第一次、第二次直接呼叫執行檔時缺少 DLL，也沒有列入。將原機 XCTest 和 Testing 6.4.4 的 bin64 目錄都加到測試子程序的 PATH 後，同一個執行檔依次通過 38 組正常、反向配對。另透過 SwiftPM 單獨重跑 R07，確實由「派工前仍留中斷標記」的斷言抓到，還原再跑通過。只計一次，沒有修改機器的 PATH 或套件版本。

## 重跑方式

在獨立的乾淨副本執行。Mac 與 Linux 的主套件分別使用 6、5 個平行工作。Windows 先核對實體拓撲，使用同組四核及 Job Object 限制所有程序，設定 Swift -j 4、.NET -maxcpucount:4、DOTNET_PROCESSOR_COUNT=4。關閉 MSBuild 節點與編譯伺服器重用。Windows 照[離線驗證步驟](../../CoreDraftRecovery/README.md#重跑方式)執行，根套件依 windows-groups.tsv 的 TEMP 卷及選取規則重跑。

```sh
swift test list
swift test --skip-build
swift test --package-path core/Packages/AIROOMFiles
swift test --package-path core/Packages/AIROOMCrypto
swift test --skip-build --filter ProjectMergeLimitTests
bash core/Scripts/test-workspace.sh
bash core/Scripts/test-material.sh
bash core/Scripts/test-execution.sh
bash core/Scripts/test-media.sh
swift build -c release --target AIROOMCore
```

Mac 另跑下列步驟。重播腳本須能讀取本機 macos-v0.7.1 標籤，會用暫存目錄分別建置舊版產生器及目前工作樹中受版控的檔案，並在完成後清理自己的暫存副本。

```sh
bash core/Scripts/test-headless.sh
bash macos/Scripts/test-companions.sh
bash core/Scripts/test-swiftpm-consumers.sh
bash core/Scripts/test-swiftpm-consumers.sh release
swift build -c release --product AIROOMNative
python3 docs/verification/ProjectMergeRecovery520/second-review/replay_071.py
```

- 額外重播只在暫存副本中進行。依[上一輪重跑步驟](../README.md#重跑方式)加入 ProjectResumeWindowCheck、ProjectResumeHostCheck、ProjectJournalCheck。將本目錄 Overlap526Check.swift 放入 core/Tests/AIROOMCoreTests，執行 `swift test --filter Overlap526Check`，預期有 16 行 GRID526，各含 16 組。Linux 另跑[獨立無畫面驗證](../../CoreProjects474/linux-headless.sh)。
- 反向重跑使用 review-reverse.tsv 內的相對檔名、原片段、代換和指定測試。將欄位內轉義的換行及定位字元還原，確認原片段只出現一次。Mac、Linux 用 `swift test --filter 'ProjectMergeLimitTests/指定方法名'`。Windows 的測試副本設定 AIROOM_B2_CHECK 為對應的 R 編號，其他情況移除此變數。原始、修改、還原應分別是通過、指定斷言失敗、通過。
- OBS 使用[同一份錄影測試](../../CoreDraftRecovery/mac/LiveOBSRecordingCheck.swift)。在沒有進行中的錄影、推流或其他程序使用輸入來源時，備份設定，使用隔離測試場景、一次性本機連線與 997 Hz 合成音，透過 AI Room 開錄及全部中止。確認錄影已停、未推流、清掉測試音源。完整解碼檔案並比對設定雜湊。

## 邊界

所有數據來自 Codex 本輪實測，Claude 的初審數字及 GitHub CI 另計。沒有用正式專案、外部模型、雙 VTS、真人鍵鼠或 Windows 前景視窗。35 項既有跳過和上次一致。舊 .NET 離線測試另排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests、RoundtableLiveTests 三類外部服務測試。舊版相容性試驗是測試程序定點退出，沒有模擬整機斷電。沒有修改 #527 的行為。
