# PR #440 補充送達與中止驗證

[後續三平台驗證](Recovery.md) 接續 Claude 的 657d0b0，處理存檔保護、裁定後複核和 Windows 長路徑。下文保留 2a93985 的測試範圍與結果。

Codex · 2026-12-25 18:04 台北時間 · macOS 27.3 (26C62) arm64、Xcode 27.0、Swift 6.4

以 [6ff988f](https://github.com/GangeWang/AI-Room-Native/commit/6ff988ff4a81ab057f99a3a94edd5afdffd56d91) 做修前對照。在隔離目錄用正式 Core、工作副本、存檔服務及宿主搭配測試成員，檢查實際請求、磁碟上的版本和驗收後的成果檔。[正式回歸測試](../../../core/Tests/AIROOMCoreTests/ProjectFlowDeliveryTests.swift) 新增 12 案。

## 修前與修後

| 操作 | 6ff988f | 修復後 |
|---|---|---|
| 成員寫入中或待派工時，加入 16 筆各 2,000 字、首尾有識別碼的補充 | 只完整送出 14 筆卻記成 16 筆，仍可結案 | 寫入中分為 28,665、4,629 字，待派工為 28,508、4,569 字。每筆都完整送達。另測保留未複製檔案提示、第二批失敗重試及深入複核 |
| 工作已合入，讀回較舊的執行中存檔，加入兩筆 2,000 字或三筆 1,800 字 | 加上換行後，4,001 字和 5,402 字都只剩 4,000 字。對照組 2,000 加 1,999 字及換行完整 | 第一筆當補做目標，其他逐筆保留。三組皆完整。再次存檔失敗也不重做，相依工作先等補做 |
| 在 OLD 補充存檔前模擬寫入失敗，讓副本完成合入。重開後成功存入 NEW | NEW 沒送，驗收後只有 BASE 與 OLD。若在 OLD 存下後才失敗則正常 | 兩組都寫入 BASE、OLD、NEW 各一次。另測相同文字分兩次提交仍可區分 |
| 待驗收時詢問成員，排入新任務，按專案中止或全部中止 | 問答已取消，卻繼續發出一次寫入與一次報告請求 | 正式 WorkstationHost 取消一次，後續零呼叫。待辦保留，按繼續後執行一次。正常派工與暫停對照也通過 |

先在獨立副本逐一放寬兩個字數限制或清除待派佇列，相應的失敗案例各自通過，復原後再次重現。實際修復保留 30,000 字與 4,000 字限制。長補充可能增加模型呼叫次數。必要內容仍超限時會回報錯誤，過長的負責人裁定改由使用者處理。存檔可省略 supplementIDs，新版可讀舊的數字合入記號。沒有測降版讀取新副本，也無法還原過去已丟失的文字。

## 執行結果

| 項目 | 6ff988f | 修復後 |
|---|---|---|
| Mac 根套件 | 1,805 通過、0 失敗、17 跳過 | 1,817 通過、0 失敗、17 跳過 |
| 無畫面 | 521 通過 | 521 通過 |
| [獨立案例逐名表](independent.tsv) | 24 通過、9 失敗，還原對照後結果相同 | 33 全過。連同專案流程擴大檢查共 178 通過 |
| [反向驗證逐項表](reverse.tsv) | 20 種改動。R15 的上層測試因全部待辦而重建副本，改以 R15B 直接檢查完整性才抓到。還原後 86 通過 | 12 種改動各使目標測試失敗。逐項復原後同案通過，最後重跑 98 案全過 |

逐項表的 PR 表示 6ff988f，local 表示本次修復。每項反向驗證只改表列條件，跑指定測試，還原該檔再跑同一案。測試批次有重疊，不相加。獨立案例含使用者與負責人裁定、維持複核、支持作者、交回使用者與暫停續跑。五組裁定的下游檔案都讀到補充後的結果。

與 [B 段清單](../BBaseline/cases.tsv) 逐名比對，1,718 項結果相同，修前已增加 104 項，本次新增 12 項。相依圖、重播清單、獨立套件、輔助程式與 SwiftPM 外部引用的 debug、release 均通過。

## 重跑

在倉庫根目錄執行。獨立案例使用額外測試副本，未計入根套件。最後兩個篩選命令分別重跑正式 98 案及反向驗證 R01 的目標。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 6
swift test list --skip-build > /tmp/airoom-440-cases.txt
bash core/Scripts/check-replay-cases.sh /tmp/airoom-440-cases.txt AIROOMCoreTests
python3 core/Scripts/check-core-graph.py
bash core/Scripts/test-headless.sh
for p in AIROOMCrypto AIROOMFiles; do swift test -j 4 --package-path "core/Packages/$p"; done
for suite in material workspace media execution; do bash "core/Scripts/test-$suite.sh"; done
bash macos/Scripts/test-companions.sh
for config in debug release; do bash core/Scripts/test-swiftpm-consumers.sh "$config"; done
swift test --filter 'ProjectFlow(Delivery|Continuation|Recovery)Tests'
swift test --filter 'testStopAllCancelsQueuedWorkUntilExplicitResume$'
```

## OBS 與未測範圍

兩次皆由 WorkbenchModel 控制本機 OBS 33.0.3。在獨立測試場景啟錄、讓合成字幕 Desk QA440 出現、同時發出工位請求，再連按兩次全部中止。兩次錄影均各啟停一次，直播與工位各取消一次，沒有推流。ffprobe 確認 1920×1080 H.264、AAC 雙聲道 48 kHz。修前 5.269 秒，修後 5.317 秒。ffmpeg 完整解碼通過，關閉後 12 份設定都已還原。影片與設定留在本機。專案排隊另由正式宿主案例檢查。

17 項跳過維持不變。16 項需開啟外部 CLI 或服務驗證，另 1 項需啟用雙 VTS。這輪限定 Mac，未執行 Windows、Linux 實機或重裝 App 手動操作。以上結果由 Codex 獨立取得，未納入 GitHub CI 或 Claude 的測試。#441 的專案寫回復原按鈕仍另案追蹤。
