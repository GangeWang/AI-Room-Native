# PR #504 首審修正後的 DeepSeek 最終回歸驗證

Codex 於 2026-12-29 分別在 Mac 和 Linux 使用同一份候選快照，對缺檔、續談與並行工作做五組反向驗證。每組都確認只跑到指定的一個測試、該測試按預期失敗，還原後同一測試通過。兩端均使用倉庫正式測試，不需要額外的 Swift 測試檔。

| 系統 | Swift | 三組測試基準 | 變異前 | 故意改壞 | 逐組還原 | 最後重測 |
|---|---|---|---|---|---|---|
| macOS 27.3 arm64 | Apple Swift 6.4 | 24/24 | 3/3 | 5 組各有 1 個預期失敗 | 5 組各通過 1 項 | 3/3 |
| Linux 7.3.9 x86_64 | Swift 6.4.3 | 24/24 | 3/3 | 5 組各有 1 個預期失敗 | 5 組各通過 1 項 | 3/3 |

[逐項測試紀錄](unix-results.tsv) 含兩端共 80 次執行，70 次通過，10 次為變異造成的預期失敗，0 跳過。這裡將同一名稱的重跑分列，單一平台的基準是 24 項。每列保留完整測試名稱、預期、實際結果、退出碼及原始日誌 SHA-256。同一個指令的多項結果會共用日誌雜湊。原始日誌含測試機本機位置，留在驗證端。

## 變異與失敗原因

| 補丁 | 故意改壞 | 指定測試抓到的錯誤 |
|---|---|---|
| [DU01](patches/DU01.patch) | 建立工作副本時略過相對路徑長 180 的檔案 | 真正啟動的 Python 替身從工作副本讀取時收到 FileNotFoundError，進程退出碼 1 |
| [DU02](patches/DU02.patch) | 把 dsh 續談旗標改成無效的 `--old-session-id` | 替身回報未收到續談 ID，與預期的合成 ID 不符 |
| [DU03](patches/DU03.patch) | 舊會話拒絕續談時，改成只重送本輪短句 | 預期「完整前情」，實際收到「只有新的一句」 |
| [DU04](patches/DU04.patch) | 把非 Windows 的 DeepSeek 固定工作副本前綴改短 | 會話原先綁定的完整工作目錄名稱改變 |
| [DU05](patches/DU05.patch) | 工作結束時不釋放正在使用的固定目錄 | 並行請求結束後，第三次呼叫仍進入臨時副本，未回到第一次的固定位置 |

[每個變體的測試、失敗片段與 SHA-256](unix-variants.tsv) 列出補丁、原始檔、變體與還原雜湊。五份補丁另在隔離目錄逐一套用、反套，對照測試時的變體與還原雜湊逐位元組相符。

- DU01、DU02、DU04 透過正式 `runDetailed` 啟動本機 Python 替身。檔案相對路徑由 60 個英文字母、1 個分隔符、115 個英文字母及 `.txt` 組成。首輪與重新建構執行器後的續談都要讀到合成內容 `fresh`，且工作目錄相同。
- DU03 透過正式 `runDetailed` 啟動本機 shell 替身。替身先回報原會話記在另一個資料夾，再回傳實際重送的提示。
- DU05 使用真實工作副本與程序內的合成串流，讓第一個請求暫停，第二個請求同時進來，釋放第一個請求後再跑第三個。

以上驗的是 Mac 和 Linux 的既有行為。沒有呼叫真實模型、使用登入資料或對正式專案寫入。Windows 的暫存提示槽、占用處理和實機模型另驗。

## 輸入核對

基線為 `aada2df1b0355e95288705e4a9a1c29b1e0b255f`，受測內容含 PR #504 首審修正、待驗收專案與備援目錄的後續調整。兩端均已核對完整輸入清單及 95 檔異動清單，並確認舊的 `WindowsDiscardReview.swift` 已移除。每組僅更動單一 Swift 檔，測完立即還原，最終再次核對 1,960 份輸入，所有位元組均與測前相同。

| 清單 | SHA-256 |
|---|---|
| 1,960 份輸入 | `b303c60e6e3ccbd6ee6de36d2e7b88479fbd8d0b4f873b9e7e300972d6a00ef5` |
| 95 個變更檔 | `e359f8f078a3c6ca89e824656bf7364af999cc31bfef58193f9af45a239075f2` |

## 重新驗證

使用獨立副本與 Package.resolved 指定的本機相依套件，在副本根目錄執行。將 `EVIDENCE` 設成此說明檔所在目錄的絕對路徑。

```bash
export GIT_ALLOW_PROTOCOL=file
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test --disable-automatic-resolution -j 3 --filter 'DeepSeekCopyTests|CLIExecutorRoutingTests|DeepSeekHarnessTests'
swift test --disable-automatic-resolution -j 3 --filter '(testFirstTurnAndResumeRead180UnitsAtTheSameLegacyAddress|testASessionFromAnotherFolderRestartsWithTheFullPrompt|testBusyDeepSeekCopyFallsBackThenReusesTheOriginalLease)$'
```

每次只套一份補丁。下例使用 DU03。其他組的篩選名稱見變體表的 `xctest` 欄，取最後一個句點之後的方法名稱加上 `$`。刻意改壞的那次測試預期退出碼 1，應繼續反套。檢查必須命中一項、測試名稱與失敗原因都吻合，編譯失敗、跳過或零項均不計入。

```bash
git apply --check "$EVIDENCE/patches/DU03.patch"
git apply "$EVIDENCE/patches/DU03.patch"
swift test --disable-automatic-resolution -j 3 --filter 'testASessionFromAnotherFolderRestartsWithTheFullPrompt$'
git apply -R "$EVIDENCE/patches/DU03.patch"
swift test --disable-automatic-resolution -j 3 --filter 'testASessionFromAnotherFolderRestartsWithTheFullPrompt$'
```

五組各自還原後，再跑上面三項合併篩選，核對原始碼 SHA-256。
