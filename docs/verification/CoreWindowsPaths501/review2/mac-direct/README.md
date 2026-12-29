# Mac 密碼匯入與中斷復原反向驗證

［驗證 Codex 2026-12-29 21:48 +08:00］

在 macOS 27.3（26C62）arm64、Apple Swift 6.4（swiftlang-6.4.0.34.1）實測。以 PR #513 的 10ebbfbc 加上本輪修正建立隔離副本，另備 SwiftPM 的建置、離線依賴快取及測試目錄。所有輸入均為合成資料，Mac 使用正式的密碼匯出入與記憶體測試金鑰，未存取登入鑰匙圈。中斷和失敗注入案例使用測試保護器。

原版共 17 項通過，含 7 項匯入救援及 10 項交易中斷復原。每輪只替換一處產品原碼並重編，僅執行該列的指定案例。13 次都確實執行並因預期原因失敗，退出碼均為 1。每次按原始位元組還原、核對雜湊、重編並重跑同一項，13 次均通過。最終重跑原有 17 項全過，未跳過任何一項。

| 編號 | 變異與實測結果 | 還原後 |
|---|---|---|
| M01 | 拒絕修復缺少本機檔頭的附件。存檔和附件都損壞時，確認未驗證副本後仍無法匯入。 | 通過 |
| M02 | 把另一把裝置金鑰造成的驗證失敗直接往外拋。確認後無法匯入，換過金鑰的裝置仍無法讀回附件。 | 通過 |
| M03 | 把所有解封錯誤當成附件損壞。模擬取得裝置金鑰失敗及保護服務不可用時，兩次都錯誤地改寫存檔並隔離完好的附件。 | 通過 |
| M04 | 讀不到本機附件時直接略過。測試先證實該處是普通檔且讀不到內容，匯入卻繼續並改寫存檔。 | 通過 |
| M05 | 匯入前略過保險備份。損壞存檔沒有先要求使用者確認保留的副本。 | 通過 |
| M06 | 取消已能讀取的同 ID 附件內容比對。匯入錯誤地成功，另一個待修附件和目前的存檔也被改動。 | 通過 |
| M07 | 發布失敗時跳過含修復項目的立即回滾。在重新開檔前，兩件舊附件仍是替換後的內容，新增附件和保留目錄也還在。 | 通過 |
| M08 | 清理時連非空的保留目錄一起移除。單一截斷附件雖能修復，成功後已找不到該保留的舊密文。 | 通過 |
| M09 | 回滾時略過把舊檔連回原位置。發布失敗後兩件舊檔都讀不到，回滾報錯且後續重試失敗。 | 通過 |
| M10 | 只安裝全新附件，漏掉兩件修復檔。進到存檔發布回呼前仍缺少原本要修復的兩個 ID。 | 通過 |
| M11 | 把無法解析的已啟用收據當成沒有交易。缺少附件的狀態仍能匯出，沒有拋出讀取錯誤。 | 通過 |
| M12 | 開啟存檔時忽略交易復原失敗。保留檔暫時不在，載入卻沒有擋下新舊資料混在一起的狀態。 | 通過 |
| M13 | 規劃後、保留前被外部換檔時，強制走已啟用的回復流程。復原報錯，尚未改動原名的交易無法完成清理。 | 通過 |

[逐項變異與證據](reverse.tsv) 列出檔名、替換前後的原碼、測試名稱、失敗行號、改動前後及還原的 SHA-256，以及兩次執行日誌的 SHA-256。測試直接拋出錯誤時，行號欄記作 `throw`。

## 重跑方法

1. 在獨立副本執行兩組測試，確認基準全部通過。

       swift test -j 5 --disable-automatic-resolution --filter 'PortableAttachmentRepairTests|InterruptedRepairTests'

2. 讀取 TSV 時使用定位字元分欄。依每列的 `file` 和 `original` 找出唯一對應原碼，以 `mutation` 取代。這批前兩列的 `\n` 代表換行。將變數 `test` 設定為這列的測試名稱，執行下列指令。

       swift test -j 5 --disable-automatic-resolution --filter "$test"\$

3. 確認只有指定測試執行並因該列列出的原因失敗。還原原始檔，核對 SHA-256，重跑同一指令。確認通過後才測下一列。全部完成後再次執行第 1 步。

## 範圍與版本

這份紀錄使用 2026-12-29 21:43:51 +08:00 的修正版。開發中的早期副本另跑過 7 項與 10 次變異，更新交易收據與載入處理後，本表的 13 次均從更新後副本重新驗證。兩輪結果未重複加總。這組實測限 Mac 的密碼匯入及復原，未操作介面、Windows、Linux 或 OBS，其他驗收另計。

比對 21:45:29 後的修改時，共用套件的後續分支受 `#if !os(macOS)` 限制，另有套件本身的測試檔更新。本表的 Mac 結果沒有涵蓋這兩個檔案的後續更動。

- 本輪 2,064 項來源輸入的 SHA-256 清單雜湊為 `41909d5d44fc1be772e483fe1cfb83e770fefd7bae9f6a37f159605cedd41819`。還原後逐項比對一致。
- 原版的測試日誌 SHA-256 為 `d0481baadabe84bf8126cda419a72beac57573b8abd2f5b6cf0ef09c5dfa8288`。
- 全部復原後的測試日誌 SHA-256 為 `a8dbcda0ceb82749fb52e5dd317212bf14643af18a37e93f5a79cad360c7ec12`。

| 檔案 | 原檔 SHA-256 |
|---|---|
| `core/Packages/AIROOMCrypto/Sources/AIROOMCrypto/AuthenticatedCipher.swift` | `a4a8d8592662394a68e198b8718df2eaeac6177ce903b59088eaf162a349ee45` |
| `core/Packages/AIROOMFiles/Sources/AIROOMFiles/TransactionFiles.swift` | `9ea25e094669800b78b4ec29ae667caf89f74c2f07e5e6cf6f4aae37912ab90b` |
| `core/Sources/AIROOMCore/AttachmentVault.swift` | `16bd20b690e9d32adb9869dc42f51849159c5b3ea32a6525cf6e5f5cfe32c46a` |
| `core/Sources/AIROOMCore/LocalState.swift` | `6088f8ea4a2f9c9bce0759bd92d1b4fdbb4bd1b184f6841d497a9f4ac8cc144f` |
| `core/Sources/AIROOMCore/MaterialTransaction.swift` | `2392dddf9fd16584a8f2c119426a6e1b387e3dcec422d9055e0e5b1a245371fe` |
| `core/Sources/AIROOMCore/SealedFiles.swift` | `561b4a93c486dfbb37d7eb692b309c9051be8fe5c3ca7491684091e5a96e3893` |
| `core/Sources/AIROOMCore/StateBackups.swift` | `10fa2826eb1b74d706b6904c618cd528a53afb4e9a042995819b55d394ea0d1c` |
| `core/Sources/AIROOMCore/StateRestorer.swift` | `b24da4156656fed03f3a50b04f41dd62f82eae6e759caf5ee20338501956ffa5` |
| `core/Tests/AIROOMCoreTests/InterruptedRepairTests.swift` | `d160018f485434df4de8771e6f54ad98cb045747fa24ccb2f01cfc92508c6f17` |
| `core/Tests/AIROOMCoreTests/PortableAttachmentRepairTests.swift` | `6254108f31c4e699a7cafb4a26defdd8e5a3d16d38f497a9061a51fec51dfab1` |
| `macos/Sources/AIROOMAppleStorage/KeychainStateProtector.swift` | `88147c7282c96f473925c6bef997a67cdd10461ee0855a75fbbc447507469aec` |
