# #526 二審後的續做修正

［作者驗證 Codex 2026-12-31 12:22 +08:00］從 [18a88efd](https://github.com/GangeWang/AI-Room-Native/commit/18a88efdf26522cf761b6eef54f4dd9231909bdf) 修至 [c219f5ad](https://github.com/GangeWang/AI-Room-Native/commit/c219f5ade95d1c3e5a13fb276b95967244c29a8c)。[Claude 二審](https://github.com/GangeWang/AI-Room-Native/pull/526#issuecomment-8243037082)確認先前的兩項修正及三個缺口，另外指出一般續做會被過嚴的紀錄核對擋住。這份報告只計 Codex 本輪實測。GitHub CI 與 Claude 的驗證另計。

## 續做與退回

一般續做沿用可信的任務基準、任務工作檔和本輪副本。目的地已搬移、空檔或解碼失敗，不能單憑該紀錄退回任何檔案。檔案本身無法安全讀取、目前檔案有衝突、容量超限，仍須依既有規則停止或重做。

| 驗證情境 | 本輪結果 |
|---|---|
| 非超限專案改名或移動，或第二次中斷前搬移 | 依目前的副本完成合入。重查收據不會再派工或動到舊位置 |
| 零位元組或只寫了半份 JSON | 目前內容一致可往前完成。遇到其他人的新內容不能覆寫，需退回但無法核對時保留資料 |
| 讀取位置實際是目錄 | 明確拒絕並保留原狀。只有成功取得一般檔案後才會進行解碼 |
| 兩份紀錄目的地不同或同一路徑來源不一致 | 保留第一份，第二份在同一個任務目錄另存 unmerged.json。已有保留檔才另用 UUID。多次提交失敗仍找得到各次原件，最終成功後由正常流程清理任務副本 |
| 超限、沒有實際寫入可退 | 容許轉成等待補充，不需編造退回授權。搬移過的空 edits 仍然表示已退回，沒有新要求不重新合入 |
| 超限、必須實際退回 | 先分類所有路徑。兩份證據不相容、異地來源、未記錄路徑、前後來源不符、現在的內容衝突，均不得誤退。雙紀錄不相容時不得只取第一份自行授權 |
| Windows 帶 Zone.Identifier 的新增檔 | 在 NTFS 實際寫入資料流。擷取兩次正式交易各自建立的 downloads 來源，藉由測試回呼中止，再按當次路徑重建凍結檔和紀錄。驗證兩個路徑確實不同、本輪合入與驗收後的原檔都保留相同位元組的下載標記 |

[正式跨平台測試](../../../../core/Tests/AIROOMCoreTests/ProjectMergeLimitTests.swift)從 31 項增加至 47 項，另有 [Windows 實際資料流測試](../../../../core/Tests/AIROOMCoreTests/WindowsDownloadUndoTests.swift)。先在二審版執行原有 Mac 31 項，全部通過。只換入第一組新測試後，Mac 38 項有 7 項失敗，Windows 選測 38 項有 8 項失敗，含 NTFS 案例。[原版失敗逐項](red.tsv)及[Mac 修正後對照](focused.tsv)列出各方法。相容的雙紀錄仍須先合併再移除第二份，重複合入不會累加相同項目。

## 五項保護與額外核對

測試在明確的步驟換入位元組相同但檔案身分不同的紀錄，或在發布前拋出寫入錯誤。每次都核對留下的紀錄、目錄項目及下一次正常重試。另在發布通過驗證、清除第二份前再核對一次第一份，避免這段空檔被換檔。

| 反向編號 | 刻意拿掉的保護 | 對應測試應抓到的錯誤 |
|---|---|---|
| R39 | 合併後、寫入前核對第二份 | 用已過期的第二份內容發布聯集 |
| R40 | 暫存檔寫妥後核對第一份 | 替換掉剛被其他程序換入的第一份 |
| R41 | 發布後核對檔案版本 | 只憑相同內容接受另一個檔案，清掉第二份 |
| R42 | 清除前核對第二份 | 刪掉在發布後才換入的第二份 |
| R43 | 發布失敗時清理本次暫存檔 | 原目錄多一個殘留檔 |
| R44 | 清除第二份前再次核對已發布的第一份 | 第一份已被換掉仍清除第二份 |

[反向紀錄](review-reverse.tsv)逐列保留程式檔、原片段、刻意改動、指定測試、失敗原因、斷言位置和還原結果。R01–R38 重驗先前的授權、任務狀態、合併和存檔順序。R45–R53 檢查零位元組、截斷、搬移、等待標記、保留衝突紀錄及沒有實際寫入時的續做。R54 在 Windows 獨立驗證兩個下載快照路徑不同的情況。

- macOS 和 Linux 各 53 項。在單獨副本只換入一個改動，重編並執行指定測試，要求由該測試失敗。逐次還原來源及雜湊，重編並執行同一項，結尾再跑整組。Linux 分兩個隔離目錄處理 R01–R27、R28–R53。
- Windows 54 項。先用 SwiftPM 跑 36 個原始對照方法，在獨立副本加入條件改動，所有條件關閉時重編並再跑對照。逐一用同一份測試執行檔、不同子程序執行關閉及只開一個條件的配對。最後還原所有來源，重編並重跑 36 項。只有測試程序使用現有的 Swift 6.4.4 XCTest 和 Testing 路徑，系統 PATH 保持原狀。[配對雜湊](windows-confirmation.tsv)與[還原對照](reverse-controls.tsv)供核對。
- 三平台合計 160 次。每次均先通過，再由指定測試失敗，還原後通過。沒有把編譯失敗、找不到測試或多跑其他測試視為命中。

## 相容性與實機重播

1. Mac 用 [0.7.1 寫入端](../second-review/Legacy526Producer.swift)在指定位置直接結束測試程序。舊的超限組共 18 個案例，包含單次與連續兩次中斷、立即補充與先空按兩次，驗收完畢且補充只送一次。
2. 新增[一般續做讀取端](Moved526Reader.swift)及[可重跑的新舊對照](replay_moved.py)。前一項 2 MiB，這一項 1 MiB，另有新增、修改和刪除小檔。單次中斷在寫入 0 到 4 筆後搬移，雙中斷在第一次寫 1 筆後、第二次再寫 0 到 3 筆，中間或最後搬移。另有零位元組和截斷兩種情況。先用二審版讀取，再把保留樣本放回相同路徑由修正版讀取。[同批對照](same-input.tsv)顯示舊版 15 組都停在執行中，新版 15 組均完成驗收且沒有派工，驗收前原資料夾不變。[33 組驗收清單](legacy.tsv)。
3. [三平台交錯](overlap.tsv)各 256 組，涵蓋同一路徑的不同內容、相同新增及刪除、不重疊、容量釋出，搭配 16 種已寫入組合、空按 1 或 3 次和是否失去進度存檔。另跑 [Host 與交易紀錄](host-and-journal.tsv)，每台都從正式交易取得紀錄並重播 8 種部分寫入情境。
4. Mac 用 [AppKit 測試視窗](appkit.txt)操作正式專案頁，空按兩次繼續、用輸入框點名、選補充、送出、繼續。只有一次成員寫入，原專案在驗收前不變。
5. [OBS Studio 33.0.3 實機錄影](obsSignalRetry-measurement.json)由 AI Room 啟停，5.205 秒、311 幀，H.264 1920 × 1080、AAC 雙聲道 48 kHz，完整解碼及 997.06 Hz 測試音通過。確認字幕、全部中止、移除音源與未推流，[12 份原設定雜湊一致](obsSignalRetry-restoration.txt)。影片只保留在本機。

## 全量驗證

| 平台 | 通過 | 跳過 | 最後失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Apple Swift 6.4 | 2,514 | 17 | 0 |
| Linux x86_64，Swift 6.4.3，主套件採完整重跑 | 1,957 | 9 | 0 |
| Windows 11 x64 NTFS，Swift 6.4.4、.NET 10.0.405 | 3,126 | 9 | 0 |
| 合計 | 7,597 | 35 | 0 |

[套件清單](suites.tsv) · [各類別](classes.tsv) · [新增測試](added.tsv) · [原 7,583 筆比對](compared.tsv) · [跳過原因](skips.tsv) · [輸入版本](inputs.tsv) · [階段輸出雜湊](checks.tsv)。與 18a88efd 相比，三台各加 16 項，Windows 多 1 項，總計多 49 筆。最後結果沒有新增跳過、遺漏或失敗。額外重播、診斷、反向和相同案例重跑分開計。

- Mac 跑 23 個階段，含原生 App Release、架構和 SwiftPM 內外部使用。獨立無畫面 780 項、工作區 27 項通過。兩個版本的 Mac 和 Linux 測試建置警告集合相比無新增。
- Linux 跑 18 個階段，含 Release、相依及 ELF、無畫面 777 項、工作區 27 項。首輪主套件有一項失敗，完整重跑後通過，見下段。
- Windows 主套件按[選擇條件與暫存磁碟](windows-groups.tsv)分 15 組。逐組比對名稱、聯集和實際執行結果。另驗 .NET、Release x64、[封裝及解壓](package.json)、授權資料與[四組搬遷](migration.json)。所有編譯和測試的父程序先限制在同一組 4 實體核，子程序由 Job Object 限制，實體配對 0/1、2/3、4/5、6/7，遮罩 255，另限制工具平行度。共取樣 [2,618 筆子程序](affinity.tsv)，所有觀測值皆符合。短程序可能在取樣前結束。

### Linux 首輪失敗與後續 #528

首輪主套件 1,907 項通過、9 項跳過、1 項失敗。模擬 VTS 的 testSkipsInstancesAlreadyRunning 在 0.001 秒拋出 portNeverOpened(8002)。同一份執行檔重新執行全部 1,917 項，1,908 項通過、9 項跳過。前後結果只有這一項不同。保留首輪與重跑的檔案雜湊，不把選測當全量。

- 比對二審版和本輪的 VTubeStudioLauncher.swift 及 NativeVTSTests.swift，兩份檔案內容均未變動。兩份測試副本位於同一台 Linux 主機，交替順序重跑。[原有環境](vts-comparison.tsv)與[子程序限制單核](vts-onecpu.tsv)每種環境各版本單跑 100 次、整組 20 次，480 次選測全部通過。
- [控制實驗](VTSClockCheck.swift)沿用產品啟動器，模擬 8001 已開啟，8002 待回報。只以 yield 模擬等待，未額外延遲時 10 次都通過。把替身回報延後 50 毫秒，10 次都在 257 至 606 微秒跑完 120 次等待並逾時。獨立診斷程式補上非同步工作的取消處理，依相同輸入用 -warnings-as-errors 重編。第二輪即時回報 10 次全過，延遲 50 毫秒的 10 次在 503 至 1,764 微秒內逾時。[計時明細](vts-clock.tsv)只能證實這種測試時序可能造成失敗。首輪當下的順序與原因仍待定位，另列 [#528](https://github.com/GangeWang/AI-Room-Native/issues/528)，本 PR 保留原測試和產品時限，未連真實 VTS。
- [#527](https://github.com/GangeWang/AI-Room-Native/issues/527) 排在第 2B 批。已完成合入且超限的舊資料，含「已寫入收據但尚未清掉寫回紀錄」，由該單驗收。本次維持既有限制。另一個既有邊界是部分寫入、已超限，後來才搬移，無法證明退回來源時仍保留副本並停止。

## 重跑方式

先使用獨立副本與合成資料，關閉真實服務選項。Mac 與 Linux 主套件分別使用 6、5 個平行工作。Windows 先查核 CPU 拓撲，整個程序樹共用同組四核，Swift 使用 -j 4，.NET 使用 -maxcpucount:4 和 DOTNET_PROCESSOR_COUNT=4，停用節點與共用編譯服務重用。離線步驟與[既有程序](../../CoreDraftRecovery/README.md#重跑方式)相同。

```sh
swift test list
swift test --skip-build
swift test --package-path core/Packages/AIROOMFiles
swift test --package-path core/Packages/AIROOMCrypto
swift test --skip-build --filter 'ProjectMergeLimitTests|WindowsDownloadUndoTests/testInterruptedMarkedAddition'
bash core/Scripts/test-workspace.sh
bash core/Scripts/test-material.sh
bash core/Scripts/test-execution.sh
bash core/Scripts/test-media.sh
swift build -c release --target AIROOMCore
```

Mac 另跑下列程序。重播需要本地有 macos-v0.7.1 和 18a88efd，Python 3.10 以上。對照預期是舊版驗收失敗 15 組，新版 15 組完成。腳本僅對暫存副本插入中斷點，使用目前工作樹受版控的檔案作為讀取端。

```sh
bash core/Scripts/test-headless.sh
bash macos/Scripts/test-companions.sh
bash core/Scripts/test-swiftpm-consumers.sh
bash core/Scripts/test-swiftpm-consumers.sh release
swift build -c release --product AIROOMNative
python3 docs/verification/ProjectMergeRecovery520/second-review/replay_071.py
python3 -B docs/verification/ProjectMergeRecovery520/third-review/replay_moved.py --compare
```

- [AppKit、Host、交易及交錯重播](../second-review/README.md#重跑方式)沿用二審版隨附的獨立測試。Linux 另跑[無畫面及 ELF 檢查](../../CoreProjects474/linux-headless.sh)。在 Linux 暫存副本以 `swiftc -j 2 -parse-as-library core/Sources/AIROOMCore/VTubeStudioLauncher.swift docs/verification/ProjectMergeRecovery520/third-review/VTSClockCheck.swift -o sample` 編譯控制實驗，再執行 `./sample`。
- 重跑反向時按 review-reverse.tsv 指定的檔案逐一代換原片段，轉回欄位中的換行與定位字元，先確認唯一匹配。用 `swift test --filter '測試類別/方法'` 跑對應單案，確認是指定斷言失敗，復原來源後重編重跑。Windows 將條件編入測試副本，透過環境變數 AIROOM_B2_CHECK 逐項指定 R 編號，正常對照時移除此變數。
- [OBS 檢查](../../CoreDraftRecovery/mac/LiveOBSRecordingCheck.swift)使用獨立測試場景、本機一次性連線和 997 Hz 合成音。啟動前核對沒有既有錄影、推流或輸入來源占用，備份設定。透過 AI Room 開始錄影、全部中止，核對影片解碼、字幕、音源移除、沒有推流及設定還原。

## 自審與未測範圍

- 產品異動集中在 InterruptedTaskMerge，199 行。紀錄保留、發布與檔案版本核對在這一層，副本比對、容量、寫回和派工仍由原本各自的型別處理。新增的步驟觀察回呼為模組內部，預設無動作。沒有新增公開 API、UI 依賴、使用者存檔欄位或修改安全限制。保留的額外紀錄限於私有任務副本，直到任務清理為止。
- 這輪用實機配合測試成員和合成資料。沒有實際跨兩台 Mac 搬機或整機斷電，沒有真人鍵鼠、Windows 前景視窗、正式專案、外部模型、真實雙 VTS 或對外直播。舊版 .NET 離線套件另排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests、RoundtableLiveTests 三類外部服務測試。
