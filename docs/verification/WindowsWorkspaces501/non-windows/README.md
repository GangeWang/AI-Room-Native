# #501 非 Windows 路徑相容性反向驗證

Codex 於 2026-12-29 在 macOS 27.3 arm64（Apple Swift 6.4）與 Linux 7.3.9 x86_64（Swift 6.4.3）實測。基線為 `aada2df1b0355e95288705e4a9a1c29b1e0b255f`，受測內容是對齊該基線後的 #501 候選快照。每端各用獨立的暫存副本，SwiftPM 固定 `-j 3`。

每個平台先單跑倉庫既有的 CLI 案例。加入兩項隔離測試後先跑三項，再逐一套入五份補丁，每次確認只執行指定的一項、該項失敗且原因吻合。每組立即還原受測原始碼並重跑同一項，最後再跑三項。本頁只驗證路徑相容性，未使用真實模型帳號、真實使用者資料或 Windows。

| 平台 | 倉庫案例先跑 | 加入隔離測試 | 刻意改壞 | 每組還原後 | 全部還原後 |
|---|---|---|---|---|---|
| macOS | 1/1 通過 | 3/3 通過 | 5 組各 1 項按預期失敗 | 5 組各 1 項通過 | 3/3 通過 |
| Linux | 1/1 通過 | 3/3 通過 | 5 組各 1 項按預期失敗 | 5 組各 1 項通過 | 3/3 通過 |

[測試逐筆結果](unix-results.tsv) 共 34 次 XCTest 執行，含兩端最早各 1 項基準。24 次通過，10 次為故意改壞後的預期失敗，未跳過。重跑同一測試會有多列，共使用三個不同的測試方法。每列附原始日誌 SHA-256，同一指令的多個案例共用一份日誌。原始日誌含本機路徑，僅保存在驗證端。

## 五組操作與失敗原因

| 補丁 | 刻意改壞 | 兩端實際抓到的問題 |
|---|---|---|
| [U01](patches/U01.patch) | 一般唯讀副本前綴改為 `ar-` | `airoom-readonly-` 前綴斷言失敗 |
| [U02](patches/U02.patch) | DeepSeek 暫存前綴改為 `ad-` | 同成員與同資料夾算出的完整續談位置和原本的固定路徑不同 |
| [U03](patches/U03.patch) | 對非 Windows 唯讀準備流程誤套 258 碼元限制 | 兩段各 110 字元的目錄再加上 CLI 暫存名稱後被拒絕，拋出 Cocoa 514 |
| [U04](patches/U04.patch) | 非 Windows 工位完整 UUID 改成末 8 碼 | 重開時走到另一份工作副本，看到 `source`，原本未套用的 `old desk` 沒讀回來 |
| [U05](patches/U05.patch) | 專案的 `rounds` 和 `tasks` 改成 `r` 和 `t` | 重開時未沿用舊整合目錄，也找不到未完成的任務副本 |

U01–U03 使用倉庫的 `CLIExecutorRoutingTests.testNonWindowsCopiesKeepTheirPreviousNamesAndAcceptLongWorkingDirectories`。U04、U05 使用[追加的隔離測試](UnixLegacyWorkspace501Tests.swift.txt)，以完整 UUID 直接建立原有工作副本與基準。工位額外檢查撤銷後原本未套用的編輯仍在，專案檢查未完成的任務內容與差異。隔離測試未納入倉庫正式測試數。

[變體和檔案雜湊](unix-variants.tsv) 列出每個平台套用的補丁、測試、失敗原因、原始碼改前、改壞、還原和補丁 SHA-256。每次還原都比對原始位元組。兩端移除隔離案例後，各 1,935 個輸入檔與候選快照逐一一致。輸入清單 SHA-256 為 `097bed572c90a46148d8461d70287f15841fea829faf4c9d7d2ea2492a00dcbf`。建置產物不列入清單。

## 重跑方式

使用全新的候選快照副本，備妥 Package.resolved 指定的本機依賴。先將 `EVIDENCE` 指向本說明所在目錄的絕對路徑，再到隔離副本根目錄操作。先行基準為下方第一條測試命令。額外兩案只放進隔離副本。

```bash
export GIT_ALLOW_PROTOCOL=file
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test --disable-automatic-resolution -j 3 --filter 'testNonWindowsCopiesKeepTheirPreviousNamesAndAcceptLongWorkingDirectories$'
cp "$EVIDENCE/UnixLegacyWorkspace501Tests.swift.txt" core/Tests/AIROOMCoreTests/UnixLegacyWorkspace501Tests.swift
swift test --disable-automatic-resolution -j 3 --filter '(testNonWindowsCopiesKeepTheirPreviousNamesAndAcceptLongWorkingDirectories|testDeskReopensTheOriginalUUIDAndUndoRestoresThePreexistingEdit|testProjectReopensTheOriginalRoundAndTaskWithoutReplacingPendingWork)$'
```

每次只套用一份補丁。下例使用 U04，其他組的測試方法名稱見 TSV 的 `xctest` 欄。以最後一個句點之後的方法名稱加上結尾錨點篩選。變體必須命中指定名稱、只失敗該一項且結束值為 1，編譯失敗、零命中或跳過均不算數。還原後同一項須通過且結束值為 0。

```bash
git apply --check "$EVIDENCE/patches/U04.patch"
git apply "$EVIDENCE/patches/U04.patch"
swift test --disable-automatic-resolution -j 3 --filter 'testDeskReopensTheOriginalUUIDAndUndoRestoresThePreexistingEdit$'
git apply -R "$EVIDENCE/patches/U04.patch"
swift test --disable-automatic-resolution -j 3 --filter 'testDeskReopensTheOriginalUUIDAndUndoRestoresThePreexistingEdit$'
```

五份補丁各自完成後再跑一次三項合併篩選，並移除隔離測試、核對原始碼 SHA-256。實測使用腳本逐組替換單一命中片段並在每次結束時還原。附上的補丁等同當次改動。
