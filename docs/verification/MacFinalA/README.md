# A 段候選驗收 · macOS 907

Codex 在 2026-12-16 以合入 [#355](https://github.com/GangeWang/AI-Room-Native/pull/355) 的 [main c02fd33](https://github.com/GangeWang/AI-Room-Native/commit/c02fd334a3d95e64f84e9c8fc8772920bfecc701) 重新建置、安裝並實測。**發現 [#356](https://github.com/GangeWang/AI-Room-Native/issues/356) 工位選字時序差異，#236 與 #279 規劃 12 保留。** 這裡先固定候選版供二審比對，沒有建立 Git 標籤或開始 B 段。

[選字時序與複驗步驟](IME.md) · [14 筆對照](ime-timing.tsv) · [實機操作](UI.md) · [重跑步驟](RERUN.md) · [候選指紋](candidate.json) · [逐案結果](cases.tsv) · [跳過與補測](skips.tsv) · [16 筆重播](checkpoints.tsv) · [狀態不變量](invariants.tsv) · [反向驗證](mutations.tsv)

## 版本與證據

| 項目 | 實測 |
|---|---|
| 主機 | macOS 27.3（26C60）arm64，Xcode 27.0（27A266a），Swift 6.4，OBS 33.0.3 |
| 安裝版 | 0.5.1（907），`/Applications/AI Room Native.app`。舊版 902 由安裝腳本移至垃圾桶備援。 |
| 來源 | `macos` 樹 `1e102a9023d10d84ed6519e08e66317e7a97fa75`，和 #355 三審的版本完全相同。隔離副本核對 400 個追蹤檔案才加測試入口。 |
| 成品 | App、airoom-body、airoom-command 都是 arm64。41 個檔案在安裝後和驗收後均與打包輸出逐檔相同。受限沙盒驗簽曾報 `CSSMERR_TP_NOT_TRUSTED`，在主機執行相同的嚴格驗簽通過。本機驗簽不涵蓋發行公證。 |
| 資料隔離 | 每次只啟動一個正式版行程，指定獨立 QA 主目錄。測試前後核對使用者原加密主檔 SHA-256 相同。未將主檔、個人目錄、登入資訊、服務原始日誌、螢幕截圖或影片放入公開倉庫。 |

## 本機結果

| 批次 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| Mac 原套件 | 1,229 | 17 | 0 |
| 獨立無畫面 | 231 | 0 | 0 |
| Debug 重點 | 481 | 0 | 0 |
| Release 重點 | 481 | 0 | 0 |
| AppKit 編輯器另行重跑 | 60 | 0 | 0 |
| 額外整合，含兩項 OBS | 22 | 0 | 0 |

Mac 原套件共 1,246 項，含 Native 323 項和 Core 923 項。重點與編輯器皆為既有案例重跑。22 項額外整合中，13 項是原本預設跳過後另開條件執行，另外 9 項為補充案例。剩餘 4 項為 ZCode 實帳號，依目前方案限制不啟用。離線案例照跑。兩種 SwiftPM 外部引用組態都通過產品及獨立呈現端的 129 鍵、兩種語言檢查，README 範例路徑也通過。

[案例表](cases.tsv)每列一個具名 XCTest，共 1,486 列。`full` 和 `headless` 是預設套件，`target`、`release` 是重點重跑，其他欄為額外執行。「-」表示不在該批次。逐名、逐結果對照 be706a6 的 770 項、860 的 1,304 項、896 的 1,425 項都保留。比對 [#355 上版清單](../ReviewAndRig/cases.tsv)的 1,477 筆預設結果，0 差異。實機觀察和測試次數分開計算。

## #279、#235、#237 覆核

1. **兩個宿主**各自讀同一份 [03 凍結測資](../../../macos/Tests/Fixtures/desk-replay.json)，分別核對接受或拒絕、事件、呼叫次數、工作狀態、草稿及落盤結果。16 筆都符合預期。第五筆反向驗證兩端都有攔下。無畫面套件移除 App 和 Apple PDF 目標，以 `otool -L` 核對測試程式沒有直接連結 SwiftUI、AppKit、Combine 或 PDFKit。
2. **結構與 SOLID**相對 be706a6，全倉庫共 370 個路徑有差異。本次盤點其中 [macOS 目錄的 246 個路徑](paths.tsv)，重新比對依賴、狀態寫入與架構預算，特別檢查 #355 的 12 個來源檔所涉流程。Core 148 個 Swift 檔未匯入呈現端或 UI 框架，Presentation 僅匯入 Core。複核辨識、是否續審、診斷顯示分開處理。VTS 傳遞類型與原始參數，組字留在呈現端。未新增 WorkbenchModel 職責。這次是對既有累積審查的差異覆核，沒有將 246 個路徑全數重做逐行人工審查。
3. **不變量**以候選版根目錄 [invariants.md](https://github.com/GangeWang/AI-Room-Native/blob/c02fd334a3d95e64f84e9c8fc8772920bfecc701/invariants.md) 的 I1–I21 為準。沿用[條件與預期](../MacA279/invariants.md)，將代表案例映射到這次的 [45 筆結果](invariants.tsv)，包含另列的 I22–I24 候選。重新檢查 `storageAvailable`、`memoryOnly` 的旗標寫入仍在 Core 的 ArchiveState、LaunchSequence、BackupCenter。有效與損壞檔、取消、確認與重開另有安裝版證據。
4. **邊界**未新增跨平台結論。#286 的 Linux、Windows 交付另計，Apple 平台依賴仍未全部拆除。#340 的指定初始化風險、#347 其餘翻譯都未在此改動。#355 的 VTS 錯誤顯示由替身驗證，本次雙 VTS 只驗啟動及連線埠。

## 二審與後續

Claude 已[核對舊版的選字時序](https://github.com/GangeWang/AI-Room-Native/pull/357#issuecomment-7773159526)，並在[三審](https://github.com/GangeWang/AI-Room-Native/pull/357#issuecomment-7776401448)確認補件通過。這份報告保留 907 的 [UI 紀錄](UI.md) 與[重跑方法](RERUN.md)。後續產品行為和重測另見 [#356 驗證](../Composition356/README.md)。

[本次 main 的 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49800847888/job/153432305331) 成功。[Linux Core](https://github.com/GangeWang/AI-Room-Native/actions/runs/49800847762/job/153432305432) 的套件檢查成功，允許失敗的編譯步驟仍以 1 結束，日誌列出 SHA256Hashing、ScopedFileAccess、SpeechPlaying、CoreGraphics。
