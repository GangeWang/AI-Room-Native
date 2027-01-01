# Mac 超限檔案清單（#530）

［作者驗證 Codex 2026-12-31 17:25 +08:00］我用 macOS 27.3 arm64、Xcode 的 Apple Swift 6.4 在 Debug 以 AppKit 量測和操作模擬專案。修前取自 [1f530630](https://github.com/GangeWang/AI-Room-Native/commit/1f530630e9391f1bf531a9cd1dafcc2d4b40ea24)。為了單獨量 Mac 的改動，修後在這份暫存副本只放入這次的清單、原生測試、更新的視窗重播與下列兩個額外測試。這份結果和跨平台全量分開統計。

| 選項列數 | 修前，毫秒 | 修後，毫秒 |
|---:|---:|---:|
| 500 | 1,468 | 162 |
| 1,000 | 4,901 | 66 |
| 1,500 | 未測 | 78 |
| 2,100 | 31,594 | 103 |
| 3,000 | 未測 | 131 |
| 4,000 | 未測 | 163 |

使用相同 [TableProbe](TableProbe.swift) 的內容，建好輸入字串後計時，涵蓋視窗初始化、`NSAlert.layout()` 和內容區 `layoutSubtreeIfNeeded()`。不含檔案掃描、實際顯示或使用者操作。每次啟動照列數由小到大各量一次，500 列包含第一次建立 AppKit 視窗的成本。尚未取平均。修前只量三個數量，2,100 列已超過 30 秒。這是 Mac 主機的實測紀錄，沒有把毫秒值當成 CI 驗收條件。

## 互動與錯誤

- 保留原本「明確選取才能縮減」的測試，再新增三個正式測試。驗 4,000 列時可見的列才建立控制項，首尾勾選會保留原列號，長路徑可橫向捲動。2,100 列時列表取得焦點才回應 ⌘A，可選連續 1,000 列、全選和取消全部。備份路徑是可選取的唯讀文字，焦點停在該區時不會全選檔案。未讀寫剪貼簿。歸屬確認只回整批保留或退回。
- 原生重播在 AppKit 顯示三個對話框，驗中英文的取消、保留，捲到第 42 列再另存縮減。另用 [TableInteractionProbe](TableInteractionProbe.swift) 顯示 4,000 列，以 `hitTest` 核對目標再 `performClick`。勾首兩列、取消第一列、全選和清空，依序得到第 1 列、第 1 與 2 列、第 2 列、4,000 列、0 列。已核對顯示的第一列始終在開頭。
- 初版測到焦點移入高達 96,000 點的文件時 AppKit 自動捲到中間，起始列變成第 1,996 列。直接將焦點切到表格也會讓滑鼠下方的控制項被重用。修正後開窗時不將整張表格設成初始焦點，從按鈕移入表格的當下不讓 AppKit 自動置中。之後按鍵、捲動和勾選仍可用。M08 刻意移除焦點保護時，前兩次點擊實際回傳的零起算列號為 `[0, 182]`，還原後如預期為 `[0, 1]`。誤選位置會隨捲動動畫時間改變。
- 一度嘗試合成滑鼠按下與放開事件，測試程序沒有前景焦點，控制項沒有收到預期操作。因此這裡的互動證據限 AppKit 實際視窗和命中控制項的動作，沒有驗證實體滑鼠或鍵盤。鍵盤測試使用視窗內的 `NSEvent`。沒有存取正式專案或帳號。

## 重跑

在 Mac 的獨立原始碼副本從倉庫根目錄執行。將這個資料夾中的兩份 Swift 測試程式及同一個 PR 的 `docs/verification/ProjectLimitRecovery/RoundConfirmationReplay.swift` 複製到該副本的 `macos/Tests/AIROOMNativeTests/`。不要直接在正式檢出位置操作。測試需可使用 AppKit 視窗的本機工作階段。

```sh
swift test -j 4 --disable-automatic-resolution --filter TableProbe
swift test -j 4 --disable-automatic-resolution --filter 'RoundLimitConfirmationTests|RoundConfirmationReplay|TableInteractionProbe'
```

舊版另用 1f530630 的乾淨副本，只放入 `TableProbe.swift`，將 `RoundLimitConfirmation(panel, language: .english)` 改成該版的 `RoundLimitConfirmation(panel)`。我用下列指令重跑修前量測。

```sh
AIROOM_ROWS=500,1000,2100 swift test -j 4 --disable-automatic-resolution --filter TableProbe
```

[逐項反向](reverse.tsv)每列只在隔離副本的 `macos/Sources/AIROOMNative/RoundLimitConfirmation.swift` 替換一次 `original` 為 `replacement`，用 `swift test -j 4 --disable-automatic-resolution --filter '類別/方法'` 單獨重編重跑 `method` 欄的目標。核對是指定案例的斷言失敗後，還原原始碼、核對 SHA-256、重編重跑同一項。九項都各自失敗，逐項還原後通過。最後再跑四個正式測試和兩個視窗重播，全數通過。詳見[量測與執行紀錄](checks.tsv)。
