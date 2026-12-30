# PR #513 二審後的修正與驗證

［驗證 Codex 2026-12-30 11:40 +08:00］

程式及測試版本 `be64d89c`，對照 [Claude 二審](https://github.com/GangeWang/AI-Room-Native/pull/513#issuecomment-8190917813) 的 `2f70a701`。本輪修正唯讀附件及搬遷中斷復原，另補舊密文的保留位置。#501 仍需共用 Core 和 Windows 換核端各自確認。

## 驗收結果

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Swift 6.4 | 2,373 | 17 | 0 |
| Nyarch Linux 7.3.9 x86_64，Swift 6.4.3 | 1,821 | 9 | 0 |
| Windows 11 26300 x64 NTFS，Swift 6.4.4，.NET 10.0.405 | 2,985 | 9 | 0 |
| 合計 | 7,179 | 35 | 0 |

[逐案結果](cases.tsv) · [各套件與日誌指紋](suites.tsv) · [新增案例](added.tsv) · [跳過的原因、位置](skips.tsv) · [送審輸入](inputs.tsv) · [建置及檢查](checkpoints.tsv)

上一版 7,169 筆均在，增加 45 筆，35 筆跳過的完整名稱相同。合計 7,179 通過。聚焦、反向、中斷實驗、OBS 及與 main 的交叉檢查不重複加總。舊版 .NET 限離線 302 項，另排除 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests` 三類連線測試，三類均不計入 35 筆跳過。

## Windows 指揮室測試重跑

表格採用第三次完整執行的主套件、兩個獨立套件、桌面用戶端及檢查工具。舊 .NET 離線測試獨立執行一次。三輪使用相同程式碼、相同順序和分組、相同平行度與等待設定，未調整例外清單。附[三輪每案耗時及結果](windows-repeat.tsv)、[每套件摘要](windows-checks.tsv)及[相同執行檔的三次單跑](windows-solo.tsv)。

首輪 Windows 主套件 2,441 項中 2,431 通過、9 跳過、1 失敗。其他套件和用戶端均通過。第 11 批（main09，共 216 項）在 `CommandRoomsPageTests.testStoppingADeliveryIsPossibleAndClosingItIsNot` 的第 493 行報 `never: push` 和 `CancellationError()`。整案 90.381 秒，其中 `CommandBench.wait` 設定 30 秒，條件是 `gate.isWaiting` 與 `review.isDelivering` 同時為真。現有紀錄無法判斷當時缺哪一個訊號。沒有對外推送 Git，目的地是隔離的本機 bare repo。

結束後以同一份執行檔依序單跑三次，10.212、6.327、10.208 秒均通過。完整第二輪同案 8.788 秒、第三輪 61.967 秒通過。Mac 0.908 秒、Linux 0.339 秒，Mac 另套上 main 的 Host 測試後 0.851 秒均通過。

第二輪 Windows 主套件另有 3 項在第 4 批（main02）失敗。三案都呼叫指揮室工具 `wait` 並設定 10 秒，未檢查回傳結果即讀取工作或核准狀態。該工具在工作未完成時可能回傳「還沒結束」。這是從原始碼看到的可能性，當次沒有記錄回傳文字。下表是完整案例時間，包含工作以外的準備和清理。

| CommandRoomEngineTests | 第一輪（秒） | 第二輪（秒） | 第三輪（秒） | 第二輪現象 |
|---|---:|---:|---:|---|
| `testADeletionWaitsForTheOwnerAndIsCommittedOnceApproved` | 通過 3.117 | 失敗 54.605 | 通過 3.956 | 沒有收到核准提示，未見待核准項目 |
| `testAMemberWithoutToolsGetsItsFilesClaimedAndCommittedForIt` | 通過 2.794 | 失敗 21.603 | 通過 3.681 | 仍為 running，尚無提交，檔案狀態與完成後的預期不同 |
| `testARejectedDeletionStaysUncommittedAndIsNotBlamedOnTheNextTask` | 通過 2.275 | 失敗 52.165 | 通過 2.372 | 讀不到待核准項目 |

第一輪後續建置和第二輪早期曾量到 Windows 整機負載 100%。這不代表已知失敗的根因。未修改任何指揮室測試或調整例外。另案追蹤 [#515](https://github.com/GangeWang/AI-Room-Native/issues/515)，不列為 GitHub Actions 逾時。

選用相同建置位置，在 Windows 已限四核的程序執行下列指令。附 [main02](main02-filter.txt) 和 [main09](main09-filter.txt) 的原始篩選條件。

```powershell
swift test --skip-build -j 4 --filter 'CommandRoomsPageTests/testStoppingADeliveryIsPossibleAndClosingItIsNot$'
foreach ($batch in 'main02','main09') {
    $tests = (Get-Content -Raw -LiteralPath "docs/verification/CoreWindowsPaths501/review3/$batch-filter.txt").Trim()
    swift test --skip-build -j 4 --filter $tests
}
```

## Windows 唯讀附件

1. 在 NTFS 建立正常帳號，製作密碼匯出檔，把同 ID 的本機附件替換成損壞資料、加上唯讀和隱藏屬性，再建立另一個硬連結。一般刪除 API 仍會拒絕。用密碼檔匯入後，使用者可以讀取新內容，保留位置及第三個名稱仍指向原始檔案，舊位元組、檔案身分、屬性及權限均保留。
2. 把存檔也設為唯讀，驗證附件已替換才讓 Windows 真的嘗試發布。發布回傳拒絕存取，確認尚未重新開檔前已還原原件。帳號能開啟，移除測試存檔的唯讀屬性後可再匯入。
3. 用檔案與父資料夾兩層的拒絕權限確認沒有略過 ACL。測試保留名稱是同一檔名、同一名稱的不同拼法、另一個檔案或身分不同時均不可參與解除連結。
4. 另以注入的失敗和移開保留目錄測試兩種情況。若原件確實在原位，不能清掉額外名稱也能開檔和新增附件。若仍在原位的是新附件而保留檔離線，既有測試要求阻止開啟混合狀態，原件回來後才回滾。

Windows 使用已核對身分和名稱的檔案控制代碼解除冗餘連結。沒有先清除整個檔案共用的唯讀屬性。成功復原後若無法清理額外名稱，該名稱可能留在保留目錄。

## 重新掛載和獨立複製

- 同卷重新掛載時，macOS 使用卷 UUID、建立時間與檔案編號判斷，POSIX 有穩定目錄建立時間時才會重新綁定改變的裝置號碼。Windows 保留原本的卷序號及完整檔案識別碼檢查。舊收據沒有額外資訊時，原磁碟未變仍可復原，沒有證據不放寬。
- 若收到另一份資料夾拷貝，不能用原磁碟的檔案編號清除新位置的資料。已發布的狀態可以重新開啟。尚未發布時，正常帳號與無關附件仍可用，受影響的附件暫停讀寫，阻止缺件匯出、本機覆蓋還原及不完整的密碼重匯，提示以完整的密碼匯出檔再匯入。
- 完整重匯在新存檔發布前先寫入對應到這份複本的完成依據。只有在存檔發布後才採認。舊交易只會移到 `attachment-interrupted-<UUID>` 保留，不依過時識別碼刪檔。如果發布後整理失敗，完成依據仍保留，新狀態與附件可讀，下次可重試整理。
- [Mac APFS 實機驗證與重跑腳本](remount/README.md)包含同卷及跨卷複製、換號重掛的 9 組對照，發布成功後立即退出或無權整理的兩組，另有重匯發布後退出再換號重掛的一組。最終送審版 12 組通過。二審版在最初 9 組中有 5 組失敗。早期試版曾在清理失敗後回報匯入失敗或再度鎖住附件，已用同一探針確認修正。這些是程序層級的實際中斷，沒有在實體磁碟上斷電。
- Windows 和 Linux 執行了正式的獨立複本及交易中斷測試，無實體卸載或換號。Linux 的改號案例在測試副本調整收據中的舊裝置編號，與 Mac 實際掛載驗證分開計算。

## 成功提示與介面

實際保留了本輪原始密文時，成功提示會附上 `attachment-recovery-<UUID>` 的完整路徑。直接匯入與使用者確認未驗證副本後再匯入都驗證過。重複匯入相同內容時不會拿舊目錄冒充這次的成果。保留路徑中的中文、空白、加號及類似平台名稱的字樣原樣傳遞。完成提示沿用匯入前的介面語言。外部 Swift 使用者若對 `StateRestorer.Completion` 作窮舉判斷，請補上 `.repairedAttachments(at:confirmed:)`。

Mac 最初有五個提示案例未通過。目錄列舉使用 `/private/var`，傳入的資料根使用 `/var`。測試改為用原始根目錄和列舉得到的檔名組合完整預期位置，比對實際保留檔案的身分或位元組。修正後的 5 案及本輪全量均通過。

## 測試條件與重跑

本輪沿用[三平台指令與套件範圍](../README.md#指令與邊界)。正式測試均使用隔離副本及合成資料。下列聚焦指令從倉庫根目錄執行。Windows 須在同一組四個實體核心的限制內啟動，另可指定 `--scratch-path` 到獨立建置位置。

```sh
swift test -j 4 --filter 'InterruptedRepairTests|TransferredRepairTests|PortableAttachmentRepairTests|MaterialTransactionTests|WindowsReadOnlyRepairTests'
swift test -j 4 --filter 'PortableBackupListTests|HostWordsTests|BackupPresentationTests'
swift test -j 4 --package-path core/Packages/AIROOMFiles --filter TransactionFilesTests
```

全量由 SwiftPM 的測試探索清單逐項核對，Windows 另與專案的 `windows/Scripts/test_windows.py`、`check_windows_tests.py` 清單比對。Windows 依命令列長度分組，NTFS 短暫存路徑與建置路徑依測試需要跨卷。Mac 的 Release、架構、獨立套件、SwiftPM 引用及無畫面驗收，Linux 的無畫面重播、ELF 相依、套件與 Release 等合計記錄 48 個檢查點。

- Windows 主套件、工具與子程序均在同一組實體核心 0–3 下，對應邏輯 CPU 0–7，遮罩 255，SwiftPM、MSBuild 平行度上限 4。全量與反向各用獨立的原始碼及編譯目錄。[逐批抽查](affinity.tsv)共 15 批，10,635 筆子程序紀錄均符合限制。
- Windows 長路徑開關 0、1 各 97 項通過，立即恢復原值 0 並另開程序獨立讀回，未重開機。[兩組逐項結果](long-path-flags.tsv)
- 對照當時 main `a9f88e74`，另建 Mac 副本帶入該版的四個 Host 測試檔。以 `swift test -j 5 --filter AIROOMHostTests` 執行，[280 項全部通過](combined-host.tsv)。沒有把 main 的測試加到本分支全量。
- OBS 33.0.3 由 Mac 的 AI Room 實際啟停本機錄影。驗證字幕、取消、停止以及 12 份設定還原後的檔案雜湊。H.264 1920 × 1080、AAC 48 kHz 雙聲道，5.250 秒，完整解碼 312 幀，305 幀亮度高於門檻，997 Hz 校準音實測 996.97 Hz。[錄影量測](obsSignal513R3-measurement.json)

## 反向驗證

[逐項變更與失敗結果](review-reverse.tsv) · [原版及還原對照組](reverse-controls.tsv)

- Mac 18 次，逐一直接改一處原始碼，重編並只選該測試，核對失敗內容後還原位元組，重編並重跑。最後再跑 14 個不同的指定案例。
- Linux 17 次，Windows 主套件 17 次與檔案子套件 2 次。只在驗證副本加入條件分支，先確認原版和全部關閉的對照，逐次只啟動一項，確認只有指定案例失敗。最後比對原始碼、重編並重跑整組。條件開關不存在於送審程式。
- 54 組均由指定案例檢出，還原後通過。跨平台同一項分開計數。逐項表內 `mutation` 是實際套用的替換，Windows 和 Linux 的變異原碼雜湊對應含整批條件的測試副本。重跑單項時先用 `swift test -j 4 --filter '類別/方法$'` 確認原版。將 `original` 換成 `mutation`，若表內含 `AIROOM_513_R3` 則把環境變數設為該列的 ID，再重編執行。最後取消環境變數、換回原始檔並重編驗證。

## 複核與限制

檔案模組負責核實連結身分與平台操作，交易負責採認和回復，儲存層只傳遞本次成功的保留位置。Host 與呈現層負責文字，沒有替 Core 引入 UI 框架。已檢查變更檔案的行數、相依性、舊收據相容性及早期版本失敗的重現案例。

本頁是作者驗證。審查者的實測與 GitHub CI 另計。未真人點選 WinUI、未呼叫真模型、未公開推流、未操作正式帳號資料，未驗 ReFS、OneDrive、跨機網路分享或完整發行 ZIP。
