# SwiftPM 外部引用與存檔文字相容性

Codex 於 2026-12-16 在 macOS 27.3（26C60）arm64、Xcode 27.0（27A266a）、Swift 6.4 實測。基底為 [6796b1b](https://github.com/GangeWang/AI-Room-Native/commit/6796b1b56357e5c11d69990780e7b14fbef52008)。分支只處理 #286 的 Mac 外部套件入口。這份紀錄不代表 Linux、Windows 或 B 段交付完成。

## 變更與使用方式

#351 後原有的 `LocalizedUI` 已移出 Core。外部程式需要能指定產品和匯入模組。現在 `AIROOMPresentation` 是可引用的 library product，依賴方向仍是呈現端指向 Core。舊程式若直接使用 `LocalizedUI`，需依 [README](../../../macos/README.md) 加入相依並匯入新模組。只有 `import AIROOMCore` 的程式無法直接取得 `LocalizedUI`。

Core 對外增加一個查詢 `InterfaceLanguage.archiveText(for:)`。八個既有用語仍由同一份列舉提供，列舉已改為模組內部。查不到時回傳 nil，讓呈現端自行保留原文。沒有改存檔格式、模型輸入或建立反向相依。這是對責任分工及介面大小的取捨，呼叫端不需依賴列舉的所有 case。沒有修改底層協定、替換實作或擴增 WorkbenchModel。

## 我的實測

在 `macos` 執行下列指令。核對名稱及結果見 [cases.tsv](cases.tsv)。各欄是不同執行批次，橫線代表該欄沒有這項。最佳化測試包含已在全量執行的案例。

```bash
swift build --build-tests -j 4
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 4 --filter 'CatalogCompatibilityTests|DeskReplayTests|ArchitectureBudgetTests|InterfaceLanguageTests|LoungeRoomEngineTests|DeskEngineTests|StreamOutputCompatibilityTests|RoundtableTests'
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

| 項目 | 預期與實際 |
|---|---|
| Mac 全量 | 1,231 項，1,214 通過，17 預設跳過，0 失敗。與原版逐名一致。 |
| 獨立 Core | 移除 App 和 Apple PDF 目標後 194/194 通過，包含 03 的固定重播。 |
| Release | Native 14、Core 52 共 66/66 通過。 |
| 外部程式 | 用實際的 SwiftPM 產品及把呈現原始碼放在另一套件的兩個路徑，各自核對[既有 129 鍵](../../../macos/Tests/Fixtures/interface-279.json)的中英文、8 個存檔鍵、未知文字與換行保留，再抽核階段、刪除標籤。Debug 和 Release 均通過。這是分開套件邊界的驗證，尚未發行獨立套件。 |
| 文件範例 | 另建兩個相鄰目錄，從 README 擷取兩段 Swift，執行 `swift run Consumer` 得到 Lounge、You。移除呈現產品並只印 `InterfaceLanguage.english.rawValue` 得到 en。 |
| OBS | 以分支同版程式碼和獨立的實機驗收入口，在 OBS 33.0.3 既有 QA 設定測試本機錄影。核對背景變化和字幕，呼叫兩次全部中止。工位和直播各取消一次，錄製啟停各一次，未推流。MKV 5.269 秒，H.264 1920×1080 與 AAC。ffmpeg 解碼至檔尾無錯，還原設定及場景集合，關閉測試行程。 |

OBS 重跑需先確認沒有既有工作，使用隔離場景、預先核對的錄影目錄及臨時密碼。流程沿用[實機驗收](../RoomAndLiveSessions.md)，將錄影檔交給 `ffprobe -v error -show_streams -show_format` 及 `ffmpeg -v error -xerror -i input.mkv -f null -`。這個測試入口只在隔離副本，沒有寫入 App。此輪分支錄影 SHA-256 為 `9780471722ae99d9f7d9571a05493243da3f7b2913fa57564d0069f3cf018eb5`。

## 反向與還原

每一列各在乾淨副本只變更指定部分，執行 `bash Scripts/test-swiftpm-consumers.sh`。每次復原檔案後先核對位元組，再重跑相同命令。

| 故意改動 | 實際失敗點 | 還原後 |
|---|---|---|
| 移除新 library product | SwiftPM 無法解析 AIROOMPresentation。原版 6796b1b 也有相同診斷。 | 129 鍵 × 2 語言，兩條路徑通過 |
| 讓 LocalizedUI 直接讀 ArchiveText | 外部 SeparatePresentation 無法取得 Core 模組內部的列舉 | 同上 |
| 將公開 extension 改為 package | 跨套件編譯時 archiveText 不可見 | 同上 |
| 將查詢結果固定取繁中 | Consumer 在英文比對執行中的存檔文字時觸發 Archive mismatch。這是刻意使驗證程式中止。 | 同上 |

另以同一工具鏈比對 `swift build --build-tests -c release -j 4`。原版乾淨副本和分支均出現 AIROOMCore 模組無法用於測試的診斷，追加 `-Xswiftc -enable-testing` 後均編過。上述 `swift test -c release` 命令不需另加此旗標。沒有更動產品的 Release 測試可見性。

## 分開判讀

這是本機實測。CI 新增了外部 Debug 消費端檢查，未取得這個分支的遠端 CI 或第二人覆驗。預設跳過為 ZCode 4、Antigravity 4、指揮官 2、指揮室整合 1、工作副本 2、模型目錄 2、線上版本查詢 1、雙 VTS 1。它們需要另開實機或帳號條件。原版另跑其中 13 項的紀錄只屬於原版。正式安裝與畫面操作亦在原版完成。本分支沒有重做那些外部服務測試，也沒有測公開直播、真實推送或 ZCode 實帳號。
