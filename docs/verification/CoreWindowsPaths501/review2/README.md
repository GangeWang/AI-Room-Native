# PR #513 初審後的修正與複驗

［驗證 Codex 2026-12-29 22:43 +08:00］

對照 [Claude 的初審](https://github.com/GangeWang/AI-Room-Native/pull/513#issuecomment-8186959418)。送審程式 `d495b735`，上一版 `10ebbfbc`，分支基準 `2ab1f898`。本次核對的是四個回歸和一個測試缺口。第 1–6 項已由 #504 合入，#501 的兩端簽核仍各自進行。

## 結果

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64，Swift 6.4 | 2,358 | 17 | 0 |
| Nyarch Linux 7.3.9 x86_64，Swift 6.4.3 | 1,807 | 9 | 0 |
| Windows 11 26300 x64 NTFS，Swift 6.4.4，.NET 10.0.405 | 2,969 | 9 | 0 |
| 合計 | 7,134 | 35 | 0 |

[各套件計數與日誌指紋](suites.tsv) · [逐案清單](cases.tsv) · [新增案例](added.tsv) · [跳過原因及原始碼位置](skips.tsv) · [檔案指紋](inputs.tsv) · [建置、架構與執行檢查](checkpoints.tsv)

與 #513 首版的 7,106 筆逐項比對。63 筆新增，無舊測試消失，35 項跳過的名稱相同。聚焦、重跑、中斷實驗、OBS 和反向驗證另計。舊 Windows .NET 的 302 項是離線範圍，另排除三類需要連線的 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests`。這三類不計入 35 項。

## 按留言重跑

### 1．已經有同 ID 的附件時，以密碼匯出檔救援

1. 用合成對話和附件製作有密碼的匯出檔，再修改本機姓名，以便分辨新舊狀態。分別破壞存檔及附件、更換裝置金鑰、只留下附件格式標頭。Mac 呼叫 `KeychainStateProtector`，使用記憶體內的測試金鑰。Windows 使用兩個獨立測試目錄和 `DeviceKeyProtector`。Linux 使用測試保護器及測試匯出器。
2. 本機狀態不能驗證時，第一次匯入須保留原始存檔且要求確認，附件保持原狀。確認未驗證副本後，匯入、重開、重匯出及逐位元比對均通過。只有附件壞掉時，正常保留目前狀態的備份，不額外要求確認。
3. 同 ID 且可解密的相同內容沿用原件。可解密但不同內容、檔案讀取失敗、金鑰服務停用都拒絕替換。僅當成功讀到原檔、卻無法辨識其加密格式或驗證內容，才由密碼匯入流程保留舊密文，安裝匯出檔的附件。一般新增材料不走此例外。
4. 在發布最後一步刻意失敗，確認兩份待修、一份相同與一份全新附件已就位後才丟錯。在呼叫 `load()` 前檢查兩份原件復原、相同檔身分沒變、新附件已撤回、存檔原封不動。再試成功。
5. Windows 第一輪 106 個聚焦案例有 1 個失敗，該案有 3 個斷言出錯。換裝置金鑰的案例得到 `underlyingCoreCryptoError(503316581)`。依鎖定的 swift-crypto 3.15.1，只辨認 BoringSSL 的 `ERR_PACK(ERR_LIB_CIPHER, CIPHER_R_BAD_DECRYPT)`。套件測試驗錯金鑰及截短資料能辨認，檔案權限、金鑰長度及不相關底層錯誤不能誤判。更新後 Windows 擴充聚焦 117/117 通過，完整套件結果列於上表。

成功後舊密文留在資料根下的 `attachment-recovery-<交易 UUID>/<附件 UUID>.aesgcm`。它未解密，沒有併入附件列舉或自動刪除。保留原檔供日後找回原金鑰再處理。匯出檔中沒有的附件不會由這次匯入修補。現有匯出會核對整個附件目錄，如果另外有本機檔案不可讀，匯出仍須中止以防漏件。

### 中斷與重試

`InterruptedRepairTests` 以正式交易建立中斷當下的磁碟內容，由新的儲存實例開檔。完整的保留清單包含磁碟與高低檔案識別碼。保留的是原密文的硬連結。整批就緒後才切換，切換前重新驗證檔案身分及原始位元組摘要。發布前的中斷復原舊檔，發布後保留新狀態。測試覆蓋保留後尚未移除、移除後未安裝、安裝後尚未發布、發布成功尚未清理，以及以下情境。

- 交易啟動前被換檔時拒絕取代，不留下卡住下一次匯入的紀錄。相同檔案身分但內容被修改也會擋下。
- 切換後若原路徑被其他檔案占用，或保留的檔案被換成身分不同但位元完全相同的檔案，保留現場及紀錄。排除問題後可以重試。
- 有效的交易尚未完成且保留檔離線時，拒絕以舊狀態配新附件開檔。保留檔可用後重新開檔會復原。已生效的收據損壞時拒絕匯出，避免將缺件誤認成沒有附件。

另在 Mac 實際中斷兩次獨立測試程序。寫入程序於發布前以 86 退出，新程序讀回原狀，再匯入成功。另一組於發布後以 87 退出，新程序讀回匯入結果及留存舊密文。兩組皆核對寫入和讀取的程序不同，重開前各有一份交易紀錄，完成後均已清掉。第一遍探針使用 7 字元合成密碼，依規則被擋在建立匯出檔，換成符合最短長度的測試密碼後才執行上述兩組。[探針來源](restart/RestartProbe513.swift)與[執行腳本](restart/restart.sh)僅供獨立測試程序使用，未加入一般測試探索。

在 Mac 的空白暫存目錄複製送審版原始碼後，於該副本的根目錄執行以下指令。腳本只啟動指定的 XCTest，探針用獨立隨機子目錄，沒有使用登入鑰匙圈。

```sh
probe=docs/verification/CoreWindowsPaths501/review2/restart
cp "$probe/RestartProbe513.swift" core/Tests/AIROOMCoreTests/
swift test list -j 5
bash "$probe/restart.sh"
```

### 2．Windows 清單中某一份備份讀不到

在 NTFS 建立可用和僅授權其他帳號的備份，先證實被拒的那份不能預覽。可用備份仍能列出、確認還原與刪除，讀不到的檔案保持原值。還原測試權限後重讀清單，略過數歸零。整層列舉失敗仍明確擋下，確認未驗證的保險副本仍需對應目前存檔。Host 測試另檢查中英文提示、刪光可用備份後仍提示略過、重新整理後提示消失。

### 3．Windows 深層 TEMP 與外部程式

以 247、248、259、260、300 個 UTF-16 單位的附件完整路徑測 Antigravity 的 `--add-dir`、提示和 PNG、PDF 實檔。另一組將暫存根本身加長到 300 單位，驗 Claude 讀檔、Codex / ZCode 的參數及暫存目錄清理。PDF 另驗實際轉出的 JPEG 頁面。對成員程式傳一般路徑，需要延伸拼法時在本機檔案讀寫的那一步轉換。首版要求外送 Codex 圖片使用延伸拼法的測試與反向預期由這一版取代。

### 4．附件與備份資料夾為連結時的說明

Mac、Linux 用符號連結，Windows 用 junction。新增、匯入與匯出拒絕非一般附件目錄。錯誤說明保留原檔並搬回資料目錄，跳轉目標無新檔。Windows 備份列舉、建立和還原也拒絕將檔案寫進被重新導向的目錄。兩個入口都有繁中和英文測試。

### 5．存檔暫時無法確認

Windows 分別用指向自己的 junction 模擬無法開啟的 `state.aesgcm` 及舊版 `state.json`。真正沒有檔案可以開啟新狀態，無法確認的路徑必須丟錯，不改寫原項目也不建立另一份存檔。反向驗證將存在性檢查換回 `fileExists` 會讓此測試失敗。

## 執行方式與資源上限

沿用[首版的全量指令與條件](../README.md#指令與邊界)，從套件根目錄跑以下聚焦測試，Windows 可另帶獨立的 `--scratch-path`。Windows 全量以專案的 `windows/Scripts/test_windows.py` 加上依探索清單分批的執行方式，使用專案檢查器交叉比對。Linux 另跑無畫面測試和 ELF 連結檢查。Mac 執行無畫面、架構邊界、各子套件及外部 SwiftPM 引用、Release Core 與 AIROOMNative 建置。

```sh
swift test -j 4 --filter 'PortableAttachmentRepairTests|InterruptedRepairTests|MaterialTransactionTests|InterruptedMaterialTests|AttachmentDeliveryPathTests|HostWordsTests'
swift test -j 4 --filter 'WindowsBackupPathTests|WindowsBackupReadTests|WindowsAttachmentPathTests'
swift test -j 4 --package-path core/Packages/AIROOMCrypto --filter testOnlyInvalidBoxesAreEligibleForRecovery
```

所有 Windows 編譯和測試共用實體核心 0–3。核對邏輯 CPU 的配對後，將程序與 Windows Job 限制為 0–7，SwiftPM 和 MSBuild 平行度 4。在 15 批中抽查 8,190 筆子程序紀錄，遮罩都為 255。[逐批抽查](affinity.tsv)保留所有執行紀錄，全量僅計最終版。

舊控制腳本第一次把 Windows 反向和全量指到同一目錄，連結器因 DLL 占用失敗。原碼還原並核對 51 個檔案，停止受影響的測試批次，該批及連結失敗均不計入通過。換新建置目錄後首次離線檢查因沒有本機套件目錄而停止，核對鎖檔與既有的兩份相依套件，再以離線模式建立新目錄。重跑前加入目錄不同的檢查。Windows 最終全量與反向驗證分開原始碼和建置輸出。

| 抽查表的非零執行代號 | 原因與後續 |
|---|---|
| `r2p1` | 首次換金鑰救援失敗。修正後 `r2p2` 117 項通過。 |
| `r2all-win`、`sw5131` | DLL 占用的干擾批次，連結失敗及已中止的全量均排除。 |
| `r2clean-win` | 新建置目錄尚無離線相依套件，未執行測試。`r2513warm` 完成核對，`r2verified-win` 全量通過。 |
| `sw5133` | 23 組中 W10 沒有觸發失敗，檢查程式依規則退出 1。實際原碼比對相同，還原重編後 22 個不同測試全過。另由 `d5134` 補測 W11。 |

Windows 長路徑開關原值 0。先確認沒有其他相關程序，依序在 0、1 執行相同隔離案例，各 77/77。結束後立即還原原值，另開程序回讀 0，沒有重開機。[兩組清單](long-path-flags.tsv)

## 反向驗證

50 組變異中有 49 組觸發指定失敗，Mac 13/13、Linux 13/13、Windows 23/24。全部還原後重跑通過。Windows 的 W10 只撤掉 Claude 本機讀檔時的延伸拼法。在這台 Windows 11、NTFS、Swift 6.4.4、LongPathsEnabled=0 上，Swift Data 仍能經普通深路徑讀到逐位元正確的圖片和 PDF。此組沒有造成可觀察錯誤，保留結果，不據此推論所有版本都能直接讀取。W11 在同一份隔離測試中直接改原始碼，讓第二份 PDF 的內容錯用第一張圖片。重新編譯後，原本同一個案例的 Base64 內容比對失敗。還原原檔再重編通過，證明它能辨識內容錯置。

[Mac 直接變異清單](mac-direct/README.md)列出每次改動、命中的測試與還原結果。獨立子代理在隔離副本直接改檔和重編。取樣後僅調整了非 Mac 編譯分支的錯誤辨識和獨立 Crypto 套件測試，送審版另跑完整 Mac 套件。本輪 [Windows、Linux 逐項紀錄](review-reverse.tsv)包含變異位置、內容、觸發原因及原版、變異與還原日誌指紋。除了 Windows W11 直接改檔外，其他 Windows 與 Linux 變異僅在隔離副本加入條件，確認未啟用任何變異時全綠，逐次啟用單一分支，要求只有預期案例失敗。最後逐位元核對所有變更過的原檔，重編並重新執行指定組。編譯失敗、跳過與未執行到測試都不算命中。

W11 直接換成表內的變異程式，不需識別碼。重跑其他單組時，從乾淨副本先以 `swift test -j 4 --filter '類別/測試名稱$'` 執行指定案例。依表內原碼和變異替換該處，將條件代入該列的識別碼，重編重測後換回原檔再重跑。Windows 反向預設長路徑開關為 0。各平台相同變異分開計數，不重複計入全量。

## 與測試期間合入 main 的 #512 交叉核對

#512 合併點 `1e89455f` 相較 `2ab1f898` 只更動四個 Host 測試檔與文件。用 #513 送審檔案另建 Mac 隔離目錄，把 `cli/Tests/AIROOMHostTests` 的 `CommandBench.swift`、`CommandRoomsPageTests.swift`、`HostBench.swift`、`WindowsPresenterTests.swift` 換成該合併點版本，再執行 `swift test -j 6 --filter AIROOMHostTests`。[Mac 實際執行的 277 項](combined-host.tsv)均通過，僅限 Mac 可用案例。這一組沒有算進三平台全量，Windows 專屬的 #512 新測試留給該線和合併檢查。未合併或重寫工作分支。

## OBS、靜態複核及限制

- Mac 以同一份送審程式額外載入隔離測試，透過 AI Room 控制 OBS 33.0.3 本機錄影和停止，測字幕與取消工作。錄到 5.205 秒，H.264 1920 × 1080 與雙聲道 AAC。完整解碼 311 幀，310 幀亮度超過門檻。997 Hz 校準音實測 996.97 Hz。停止後核對 12 份原設定完全一致，沒有推流。[量測](obsSignal513R2-measurement.json)
- SOLID 複核涵蓋儲存庫判斷附件狀態、交易處理檔案身分與重啟、平台套件判斷錯誤、Host 傳遞清單狀態與介面呈現。沿用注入的保護器與發布服務，沒有替 Core 引入介面框架。WinUI 狀態傳遞及換語言是靜態核對，Host 採實際測試。同一版 Host 與 WinUI 一起交付。舊 WinUI 不識別新的部分失敗訊息。
- 沿用合成資料及既有測試替身，沒有送真模型、真人操作 WinUI、實際打開 Antigravity 或其他成員桌面 App，也沒驗實體斷電、網路分享、OneDrive、ReFS 或完整發行 ZIP。程序退出只能證明程序中斷的情況。macOS 和 Linux 的既有編譯警告未列為失敗。
- 本頁是作者團隊實測。GitHub CI、Claude 初審和下一輪獨立複審各自計算。
