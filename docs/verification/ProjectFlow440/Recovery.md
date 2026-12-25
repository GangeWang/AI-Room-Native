# PR #440 專案復原、裁定與 Windows 寫回

Codex · 2026-12-25 台北時間 · 以 [657d0b0](https://github.com/GangeWang/AI-Room-Native/commit/657d0b0691d0909e060914622c259bcc4b95839c) 為修前對照。這份記錄涵蓋本機和遠端實機，不含 Claude 的複審或 GitHub Actions。

## 行為與界線

1. **存檔保護**。兩個專案中只損壞第一個的一個欄位。舊版會將整份專案清單當成空白，新增第三個後只剩第三個。這在 PR 基準 `297dacd` 已能重現。現在 `reviewer` 或 `error` 格式錯誤時只略過該欄，保留兩個專案和補充。若 `lead`、`roomID`、`plan` 無法解碼，將錯誤交回宿主，停止寫入並保留原檔。舊 JSON 遷移和受保護存檔都測過。缺省及 null 仍可讀。此保護不會還原早已被覆寫的資料。
2. **裁定後的深入複核**。成員退回 30 條各約 1,000 或 1,200 字的意見，全數裁定支持作者。修前首次複核及重開後三次重試都因超過 30,000 字失敗，後續呼叫為零。現在只縮短請求副本裡的已裁定意見，保留完整存檔和使用者補充。兩案與短意見、少量意見、維持複核的對照均進入驗收。正式案例另加 1,900 字的使用者要求，逐條比對 30 條裁定原文、送出內容和回覆格式。
3. **Windows 路徑**。原本檔案能寫進任務副本，合入時同層暫存檔名一旦達到 260 個 UTF-16 單位就遇到 Win32 error 3。現在 Win32 實際呼叫會轉換完整的磁碟機和 UNC 長路徑，檔案開啟、建立、移動及失敗清理採用相同表示。保留目錄控制代碼、重解析點檢查、衝突檢查和原子移動。沒有改全機設定或縮短既有 600 檔案測試。參考 [Microsoft 的路徑長度與命名規則](https://learn.microsoft.com/en-us/windows/win32/fileio/maximum-file-path-limitation)。

存檔格式及公開介面均維持原狀。責任分別放在既有解碼器、`FlowPromptBatch` 和 AIROOMFiles 的 Win32 邊界。Core 沒有新增 UI 相依，WorkbenchModel 未改動。既有 #441 的使用者專案寫回復原入口另行追蹤。

## 正式全量

| 環境 | 通過 | 失敗 | 跳過 |
|---|---:|---:|---:|
| macOS 27.3 (26C62) arm64、Swift 6.4、Xcode 27.0 | 1,826 | 0 | 17 |
| Mac 無畫面 | 542 | 0 | 0 |
| Nyarch Linux x86_64、Swift 6.4.3 | 1,299 | 0 | 9 |
| Windows NTFS x86_64、Swift 6.4.3、Git 2.55.0.windows.3 | 1,137 | 76 | 80 |

對照 [657d0b0 的逐案變化](since-657d0b0.tsv)，各組新增六個 [專案保護測試](../../../core/Tests/AIROOMCoreTests/ProjectFlowProtectionTests.swift)，舊案只改變 Windows 的 600 檔案案例，從失敗轉為通過。B 段跨平台基線的 1,722 個名稱與結果完全相同。Windows 的 76 項失敗為 #386 的 67 項、#387 的 1 項、#388 的 6 項、#389 的 2 項。105 筆診斷與 #431 依案例、檔名、行號、類別及次數比對一致。Windows 專案流程另跑 150 過、0 敗、4 跳過，Linux 154 過，Mac 全量中的同組 154 過。

跳過數無增加。Mac 未啟用 16 項外部服務及 1 項雙 VTS，Linux 有 9 項外部服務未開。Windows 有 67 項測試固定找 /usr/bin/git，另有 9 項外部服務、2 項目錄權限、1 項建立連結、1 項大小寫差異。各批結果有重疊，不相加。Windows 測試為共用 Swift Core，未測 .NET 介面。

## 實際錄影

Mac 由 WorkbenchModel 控制已安裝的 OBS 33.0.3。在獨立場景驗證本機錄影、合成字幕 Desk QA440、工位同時工作與兩次全部中止。工位和直播各取消一次，錄影只啟停一次。ffprobe 確認 H.264 1920×1080、AAC 48 kHz 雙聲道、5.269 秒。ffmpeg 完整解碼通過，關閉後核對 12 份設定均還原。影片和設定留在本機。沒有對外推流、使用真實模型帳戶或重裝 App。專案測試採正式宿主和腳本化成員，未用鍵盤滑鼠做介面驗收。

## 反向驗證與重跑

[24 項逐案結果](safety-reverse.tsv) 包含撤掉的條件、失敗的測試與斷言、還原後通過數。Mac 另取副本，逐一改動 20 項，指定測試逐項失敗，還原同一檔案再跑逐項成功。最後重跑 107 案全過。Windows 在另一份 AIROOMFiles 副本分別撤掉長路徑轉換、移動時的轉換、衝突後清理和名稱驗證。前兩種重現 Win32 error 3，第三種留下暫存檔，第四種接受不合法的名稱。每次還原後核對檔案雜湊，兩個目標案例都通過。

在乾淨的倉庫根目錄執行。Mac 用前半段及 Mac 專屬腳本。Linux、Windows 用前半段並另跑 Release，Windows 設定 AIROOM_TEST_FILESYSTEM 為 NTFS 並指定 AIROOM_TEST_GIT。根套件以外的分組及反向測試有重複覆蓋，不能與全量相加。

```sh
swift test -j 6
swift test list --skip-build
swift test --skip-build --filter ProjectFlow
swift test -j 6 --package-path core/Packages/AIROOMCrypto
swift test -j 6 --package-path core/Packages/AIROOMFiles
swift build -j 6 -c release --target AIROOMCore

# Mac 與 Linux
python3 core/Scripts/check-core-graph.py
for s in material workspace media execution; do bash "core/Scripts/test-$s.sh"; done
swift test list --skip-build > cases.txt
bash core/Scripts/check-replay-cases.sh cases.txt AIROOMCoreTests

# Mac
bash core/Scripts/test-headless.sh
bash macos/Scripts/test-companions.sh
for c in debug release; do bash core/Scripts/test-swiftpm-consumers.sh "$c"; done
swift test --filter 'ProjectFlow(Delivery|Recovery|Continuation|Protection)Tests'

# 在隔離副本按逐案表暫時撤掉一道保護，執行指定測試，還原再執行
swift test -j 5 --filter 'testHostCannotSaveNewWorkOverUnreadableProjects$'
swift test -j 4 --package-path core/Packages/AIROOMFiles --filter WorkspacePathLengthTests
```

## 補測的預期差異

原獨立測試在 Mac 有 52 案通過、3 案失敗。三案要求損壞的 lead、roomID、plan 仍能直接開啟。若單純把這些欄位丟掉再存檔，可能失去方案或成員關聯。正式測試改為要求解碼回報失敗、不能寫入新專案、舊檔逐位元相同，並保留完整檔可正常編輯的對照。這三案的原始結果保留在[獨立清單](safety-probes.tsv)。其餘 52 案仍須通過。

短路徑只能作為對照。Windows 的目的檔案路徑長度 259、260、270、301 個 UTF-16 單位，對應的同層暫存檔長度 298、299、309、340，實際建立、讀取、更新、衝突保護和刪除全部成功。UNC 路徑只驗證字串轉換，未掛載網路分享。沒有修改 Windows 登錄或應用程式資訊清單。

修復後以保護原檔為要求，Mac 獨立補測 55 案全過，Windows、Linux 各 22 案全過。每台各涵蓋 36 組存檔輸入，6 組結構錯誤須拒絕讀取並保留原檔，另外 30 組需保留兩個專案且再次存檔成功。各台皆實際驗證完整存檔可新增第三個專案，損壞的方案與房間 ID 則擋下新增。兩台遠端的 427 份共用檔案清單與本機雜湊一致。兩台 Release、獨立套件和 Mac 外部 SwiftPM 客戶端均通過。
