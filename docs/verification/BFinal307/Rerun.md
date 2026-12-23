# 重跑步驟

正式補測的版本為 [138ed49](https://github.com/GangeWang/AI-Room-Native/commit/138ed49b30226a8d131d8f17d5174d3396514578)。請另看 [六項與十組反向重跑方式](Codex.md#如何重跑)。實機使用下列簽章版 1080。

給獨立複驗用。做法沿用 [#307 的重跑方式](../MacAcceptance307/Rerun.md)，這裡只列這次的版本、順序和差異。不要沿用我產生的存檔、密碼或錄影。

## 準備

1. 取得 [e84350c](https://github.com/GangeWang/AI-Room-Native/commit/e84350ceff257a93d7d61411d5d7c2b27b356dc9) 的完整歷史，確認 `git rev-list --count HEAD` 是 1080。比對 `git diff 5218624 e84350c -- macos/Sources macos/Packages` 沒有輸出，確認產品和 #426 相同。
2. 在 `macos` 執行 `Scripts/package-app.sh`，核對版本、提交、簽章和三個 arm64 執行檔。
3. 記下目前安裝版的檔案摘要、日常主檔的 SHA-256 和輸入法，再執行 `Scripts/install-app.sh`。舊版會移到垃圾桶。
4. 用 [BuildSyntheticInputsTests](../MacAcceptance307/fixtures/BuildSyntheticInputsTests.swift) 分別建立 `qa-recovery`、`qa-models`、`qa-live`。#372 另建兩份 `qa-recovery`。
5. 只把 `CFFIXED_USER_HOME` 指向隔離家目錄。跑真實執行器時用乾淨的環境變數啟動 App，避免繼承其他程式的登入設定。

## 完整測試

- **Mac**：`swift test`、`Scripts/test-headless.sh`、六個獨立套件，以及 Debug 和 Release 的外部用戶端編譯。
- **Linux**：照 `.github/workflows/core-linux.yml` 的 12 個步驟。
- **Windows**：在 `macos` 執行 `swift test`。預期有 75 個既有失敗。

和 [cases.tsv](cases.tsv) 比對完整的類別、測試名稱和結果。只比總數會漏掉一增一減。

## #307

照 [README 的七個步驟](README.md#307-還原與結束)操作。每一步都核對主檔的大小和雜湊，不能只看畫面。

- 主檔的不可讀內容是 `SYNTHETIC-UNREADABLE-279`，沒有換行，共 24 位元組。原主檔先另存。
- 注音測試前記下輸入法，結束後切回。
- 執行器先跑 [Acceptance307ExecutorTests](../MacAcceptance307/fixtures/Acceptance307ExecutorTests.swift)，再從工位送出 `qa-models` 預填的草稿。先用 `claude auth status` 確認已登入。
- `qa-live` 範本預設關閉語音。這次建立存檔時改成 `speechEnabled = true`，才能確認錄影有聲音。
- 錄影用 [InstalledRecording236](../MacAcceptance307/fixtures/InstalledRecording236.swift)。啟動前備份 OBS 設定，結束後先留一份改變後的檔案，再逐欄比對和還原。

## #308

1. 照 [invariants.tsv](invariants.tsv) 逐案核對。`-` 表示該平台沒有這個案例。
2. 照 [reverse.tsv](reverse.tsv) 在隔離副本逐一改壞，每次還原後重跑同一組測試。
3. 在只在記憶體和可以存檔兩種狀態，逐頁比對 [buttons.tsv](buttons.tsv)。「開始直播」要先填主題，否則兩種狀態都會停用。

建議另外挑自己的案例和改壞位置，不要只重跑這份清單。

## #372

1. 下載 macos-v0.6.0 的安裝檔，核對 SHA-256 和簽章團隊。直接從解開的位置執行，不用安裝。
2. 用 937 開啟新的 `qa-recovery`，加入附件、送出一則訊息、留下草稿，結束。
3. 用 1080 開啟同一個家目錄。核對內容、附件密文、有沒有授權視窗，再修改、結束、重開。
4. 匯出到隔離家目錄，用 `PortableExportCodec.open` 和 `AppleExportCryptography` 核對附件位元組。
5. 在第二份 `qa-recovery` 先試錯誤密碼，再用正確密碼匯入。核對匯入前的備份等於原主檔，重開後再讀一次。

## 還原

把原安裝版放回，逐檔比對摘要並驗證簽章。核對日常主檔的 SHA-256、輸入法、OBS 設定和連接埠。一次性密碼、錄影和原始畫面資料只留在本機。
