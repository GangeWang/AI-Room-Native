# #520　舊版專案在合入中斷後繼續

［作者驗證 Codex 2026-12-31 02:00 +08:00］對照 [d7598daa](https://github.com/GangeWang/AI-Room-Native/commit/d7598daaa05c09138312b434460c6de0ad77fc14) 及 [修正版 9aad29c5](https://github.com/GangeWang/AI-Room-Native/commit/9aad29c5f65eb45f0ce57a57e47b00822c8d12f5)。本輪只處理 [#520](https://github.com/GangeWang/AI-Room-Native/issues/520)。[原始審查](https://github.com/GangeWang/AI-Room-Native/pull/519#discussion_r5096050014)與 [Claude 在 #519 的獨立對照](https://github.com/GangeWang/AI-Room-Native/pull/519#issuecomment-8216880084)是問題來源，以下是 Codex 重跑的結果。

## 影響與決策

舊版合入留下中斷紀錄。開啟後先重試合入，若加上前一項成果超過上限，程式在派工前就離開。再補充縮減要求也沒機會交給成員。

- 續做先處理已合入的收據，包含補充形成的後續任務。遇到中斷且合計超限時，保留原任務副本和已送達的補充進度。既有容量、數量和一般寫回限制均不變。
- 若已部分合入，只能對私有回合操作。先核對目前的內容，再逐一比對紀錄中的目的地、相對路徑與修改前後的來源。程式只用本機兩份副本取得檔案，不從紀錄提供的路徑開檔。若有衝突、紀錄不足或重複路徑，保留資料及紀錄供確認。舊版空標記在無檔案需退回時仍能續做。
- 沒有新要求時停在可修正的失敗狀態，保留中斷標記，避免再次按「繼續」花掉一次模型請求。爭議仍須裁定，其他任務恢復也不能讓已失敗的任務自行執行。
- 有待送要求才從原副本繼續。存檔確認後再核對中斷紀錄的檔案身分與內容，沒有新的寫回才移除並派工。存檔失敗先暫停，重讀上次成功保存的進度可再試。

## 直接重現

在 `d7598daa` 的隔離副本，只換上本輪 `ProjectMergeLimitTests.swift` 中從檔案開頭到 `testUnwindingAnOversizedTaskOnlyRestoresMatchingJournaledPaths` 之前的內容，補上類別結尾。這段不依賴新 API。執行 `swift test -j 5 --disable-automatic-resolution --filter ProjectMergeLimitTests`。Mac 14 項中原有 10 項通過，新增的四個使用流程均失敗。分檔後的同一批 14 項全過。[逐案對照與指定測試](focused.tsv)

| 正式測試的輸入 | 通過條件與觀察 |
|---|---|
| 已合入檔和待合入檔各 128 MiB，還有原本的小檔案 | 個別符合上限，合計超過 256 MiB。第一次已有縮減要求時，直接在原副本修正。確認訊息在一次寫入請求中只出現一次，縮小後進入驗收。前一份 128 MiB 成果仍在，原專案未改 |
| 尚無新指示，連續兩次繼續，含部分寫入與尚未寫入兩種狀態 | 兩次均暫停、零派工、保留任務檔和已處理的補充位置。之後補充再繼續，收到一次 |
| 「繼續」決定存檔成功，下一次復原進度存檔被拒絕 | 沒有提早派工。中斷標記和任務檔都留下。把最後成功的存檔做 JSON 往返再重試，成功進入驗收 |
| 部分合入含新增、修改或刪除 | 需要退回的路徑須全部通過核對。錯誤目的地、未記錄路徑、前後來源不符、重複路徑、外部修改及未結束的寫回都會拒絕。重做已退回的步驟不改結果 |
| 計畫儲存期間出現新寫回，或中斷紀錄被替換 | 不清掉新紀錄。舊版只記補充數量時，相同文字的新要求仍算新的一次。未裁定的爭議不進入派工 |

每平台增加 8 項正式測試，無畫面重播也逐名核對。另在獨立測試副本跑以下案例，不重複納入全量。

1. [Mac AppKit 測試](ProjectResumeWindowCheck.swift)使用測試視窗與正式 ProjectRoomView。從「繼續」按兩次，確認沒有成員呼叫。於會議室輸入框點名 Codex，選「補充到他目前的任務」，送出後再按「繼續」。測試成員只收到一次新要求。讀回加密測試存檔確認已進入驗收，前一項成果與原始檔仍在。[操作順序](appkit.txt)
2. [HostSession 測試](ProjectResumeHostCheck.swift)在三台機器透過專案頁的 `projects.send`、`projects.resume` 呼叫，以測試客戶端及模擬成員記錄真正的工作目錄、寫入次數與存檔。各平台均三次繼續、一次補充、一次成員修改、一份負責人報告。
3. [寫回紀錄重播](ProjectJournalCheck.swift)從正式 `WorkspaceDirectory.transact` 取得紀錄，在暫存資料夾建立新增、修改、刪除已生效或未生效的八種組合。每組都核對任務副本、既有成果、使用者原檔及中斷紀錄。這是合成磁碟狀態，沒有強制終止使用者的程式。[三平台逐組結果](host-and-journal.tsv)
4. [OBS Studio 33.0.3 本機錄影](obsSignalMerge-measurement.json)由 AI Room 啟動與停止，驗字幕、全部中止及音源清除。H.264 1920 × 1080，AAC 48 kHz，5.250 秒、313 幀，997 Hz 合成音實測 997.06 Hz。未推流，退出後[12 份設定雜湊均復原](obsSignalMerge-restoration.txt)。

## 最終全量

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS | 2,485 | 17 | 0 |
| Linux | 1,928 | 9 | 0 |
| Windows | 3,096 | 9 | 0 |
| 合計 | **7,509** | **35** | **0** |

[分套件](suites.tsv) · [逐類別計數](classes.tsv) · [24 筆新增案例](added.tsv) · [7,520 筆既有結果對照](compared.tsv) · [跳過原因與位置](skips.tsv) · [額外階段和日誌雜湊](checks.tsv) · [變更檔案雜湊](inputs.tsv)

- macOS 27.3 arm64，Apple Swift 6.4。23 個階段，包含 Release、原生 App、SwiftPM 使用及架構檢查。獨立工作區 27 項、無畫面 751 項全過。Mac 編譯警告與基準相比沒有新增。
- Linux x86_64，Swift 6.4.3。18 個階段，另檢查相依及 ELF 載入。獨立工作區 27 項、無畫面 748 項全過。
- Windows 11 x64 NTFS，Swift 6.4.4、.NET 10.0.405。[根套件 14 組](windows-groups.tsv)共 2,544 項，逐名核對無重複或遺漏。兩個測試目錄共用 4 個實體核心，依當台 SMT 配對使用邏輯處理器 0 至 7，遮罩 255。以工作物件約束子程序並限制工具平行度為 4，[子程序核對 3,107 筆](affinity.tsv)。另驗 Release x64、[解壓與授權 611 檔](package.json)、[四組遷移](migration.json)。沒有發布。
- 以同一份待提交內容建立三份 Mac 快照，各 2,304 份輸入。Linux 比對 672 份，Windows 用隔離的 `fb6e65e7` 工作副本套入 88 份變更內容並比對，前後均核對實際原始碼。正式提交排除文件的識別碼為 `58a06ccfae091f55dc1ee54a3b8dc41a10a53536`。

## 反向驗證

[63 次刻意修改與對應失敗](review-reverse.tsv)包含原始片段、實際替換內容、案例、預期原因、觀察、還原及日誌雜湊。[各平台還原後的對照組](reverse-controls.tsv)各 8 項。R01–R08 涵蓋超限分流、補充進度、保留副本及存檔順序。R09–R15 核對紀錄歸屬、衝突及退回。R16–R18 核對新的寫回、版本與目的地停寫。R19–R21 保留裁定、失敗狀態與舊式收據的補充進度。

在可捨棄副本讀取表格，將 `original` 唯一片段替換為 `mutation`，展開 `\n` 及 `\t`。只跑 `swift test --filter '類別/方法$'`。指定測試必須真的執行並因斷言失敗，編譯錯誤不列入成功驗證。Mac 和 Linux 每次還原後重跑該項。Windows 在隔離副本一次編入條件分支，先不設開關驗 8 項，再用 `AIROOM_B2_CHECK` 一次只開一個編號。清除開關、恢復來源並重新編譯後，再驗全部 8 項。三平台都核對還原雜湊。

## 重跑方式

1. 從倉庫根目錄執行下列指令。Mac 的平行度用 6，Linux 用 5。Windows 先依當台拓撲綁定整個工作到同一組至多四個實體核心，再依[跨平台重跑步驟](../CoreDraftRecovery/README.md#重跑方式)執行 Windows 離線檢查、分組與額外套件。

```sh
swift test list
swift test --skip-build
swift test --package-path core/Packages/AIROOMFiles
swift test --package-path core/Packages/AIROOMCrypto
swift test --skip-build --filter 'ProjectMergeLimitTests|ProjectFlowDeliveryTests|ProjectFlowRecoveryTests|ProjectFlowContinuationTests|ProjectFlowProtectionTests|ArchitectureBudgetTests'
bash core/Scripts/test-workspace.sh
swift build -c release --target AIROOMCore
```

2. Mac 另跑 `bash core/Scripts/test-headless.sh`、`bash macos/Scripts/test-companions.sh`、`bash core/Scripts/test-swiftpm-consumers.sh` 及其 `release` 參數、`swift build -c release --product AIROOMNative`。Linux 依[ELF 驗證腳本](../CoreProjects474/linux-headless.sh)保留相同無畫面測試與斷言，改驗 ELF 載入。
3. 額外程式只放在測試副本。將本目錄的 `ProjectResumeWindowCheck.swift` 放入 `macos/Tests/AIROOMNativeTests`，`ProjectResumeHostCheck.swift` 放入 `cli/Tests/AIROOMHostTests`，`ProjectJournalCheck.swift` 放入 `core/Tests/AIROOMCoreTests`。各以 `swift test --filter 類別名稱` 執行。OBS 沿用[同一個錄影測試](../CoreDraftRecovery/mac/LiveOBSRecordingCheck.swift)和獨立 QA 場景。

## 自審與限制

- 初期[對照紀錄](initial-checks.tsv)使用既有原型補丁作為起點，僅在合併後的版本重測才計入本輪。初稿將 App 產生的路徑與列舉結果逐字比對，Mac 的 `/var` 和 `/private/var` 使三個案例失敗。改為只比較由本輪目錄或實際列舉得到的兩個拼法。來源指向別處仍拒絕。
- 第一次全量發現獨立工作區在 Mac、Linux 都缺少 `InterruptedTaskMerge`。已拆成獨立來源並加入該套件，沒有把專案排程帶入檔案層。Windows 舊版全量在途中停止派工，Linux 舊版反向在核對已恢復的來源後停止。這些結果均不當成通過。AppKit 額外測試的輔助函式一度缺主執行緒標註，修正後才執行。最終分檔版重新跑三平台全量、反向、Mac 視窗與 OBS。
- 專案進度由 `FlowMergeRecovery` 還原，存檔交給協調器。檔案比對與退回使用既有工作區操作，`InterruptedTaskMerge` 只保留待清除的紀錄身分。未新增公開介面、存檔欄位、UI 相依或 WorkbenchModel 成員。檔案行數符合上限。
- 本輪使用隔離測試資料和模擬成員，未連真實模型、VTS 或外部更新查詢服務，未用真人鍵鼠或 Windows 前景視窗。Windows 舊版 .NET 排除 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests` 三類外部服務，另列於 35 項 Swift 跳過之外。GitHub CI 與獨立審查分開計算。
