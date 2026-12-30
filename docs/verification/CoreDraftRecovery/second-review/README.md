# #523 二審修正與驗收

［作者驗證 Codex 2026-12-31 00:37 +08:00］程式 `d1e4f0f1`，對照 `669d07b1`。依 [Claude 二審](https://github.com/GangeWang/AI-Room-Native/pull/523#issuecomment-8226211771) 修正 #524 的適用範圍，補 #493 同話題新舊附件的驗證。下列結果均由 Codex 用合成資料重跑。Claude 的獨立案例與 GitHub CI 不併入本表。

## 哪些時候能寫主檔

| 狀況 | 實際驗證 |
|---|---|
| 正常載入後，執行中主檔才變得不可讀 | 待存指揮室訊息、工位輸入尚未自動存檔、先前寫入失敗且沒有新輸入，三種結束情況都能再開啟主檔。原有內容與最後修改都在。無待存修改時不寫 |
| 啟動即無法讀取、正等還原確認、僅在記憶體編輯 | 結束不動原始位元組。確認前保留未驗證的檔案，明確確認後才替換。寫入失敗仍提示並允許取消 |
| 備份、匯出、還原或匯入前 | 若主檔損壞，不因為先存指揮室而覆蓋它。無畫面宿主在重試之前還要通過 `store.preview`。失敗後再真正結束時若原本已成功載入，仍能補存 |
| 先前寫入失敗，指揮室仍有半秒計時器 | 恢復寫入後先備份再匯出。兩份副本都含新訊息，主檔當下仍舊，警告仍在。不再操作，等待原計時器寫回草稿與指揮室訊息一次後警告消失 |
| 同一話題已存舊附件，再加沒有檔案的新附件 | 拒絕備份與匯出，保留先前的匯出和待存修改。補齊新檔再做，備份內有兩個參照，匯出的兩份位元組都正確 |

[舊驗收](../review/README.md) 的「主檔不可讀時反覆要求結束不會覆寫」和反向 R18 僅適用於前版。啟動時沒有讀到資料，與曾成功載入後主檔又損壞，須分開判斷。支援重新寫回的是後者已存在的待存內容，沒有增加無條件修復檔案的行為。

## 重現與全量

從 `669d07b1` 的獨立副本只換本輪兩個測試檔，再換成本輪程式。Mac 兩次都執行下列測試。[105 項對照](focused.tsv)中舊版失敗 5 項，分別是三種結束時機、做副本後再結束與救援後計時器逾時。修正後 105 項都通過。新附件案例在舊版也通過，R10 驗證它確實能抓到錯誤的放行條件。

```sh
swift test --disable-automatic-resolution -j 6 --filter 'WorkstationHostTests|ManualBackupDraftTests|CommandRoomHubTests|HeadlessDeskHostTests|HostSessionTests|SettingsPageTests|DraftPersistenceTests|StateRestorerTests|ArchitectureBudgetTests'
```

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS | 2,477 | 17 | 0 |
| Linux | 1,920 | 9 | 0 |
| Windows | 3,088 | 9 | 0 |
| 合計 | **7,485** | **35** | **0** |

[分套件](suites.tsv) · [各測試類別](classes.tsv) · [新增名稱](added.tsv) · [與前版比對](compared.tsv) · [跳過清單](skips.tsv) · [階段及日誌雜湊](checks.tsv) · [六份變更檔案](inputs.tsv)

前版 7,505 項中，有 7,502 項同名且結果一致。三平台各移除一個舊預期 `testQuitDoesNotOverwriteADamagedFileForAnUnflushedCommand`，各納入六個新名稱，淨增 15 項。沒有新增跳過。獨立對照、重跑與反向測試均不重複計數。

- 依[原驗收重跑方式](../README.md#重跑方式)執行。macOS 27.3 arm64，Apple Swift 6.4。Linux x86_64，Swift 6.4.3。Windows 11 x64 NTFS，Swift 6.4.4 和 .NET 10.0.405。測試採用三份 Mac 快照、Linux 獨立目錄及兩個 Windows 測試目錄。Mac 的 2,276 份輸入一致，Linux 核對 670 份，Windows 以 `fb6e65e7` 的隔離工作副本套入 85 份檔案後核對。另對照文件以外的 Git 內容。
- Mac 23 個階段涵蓋 SwiftPM、套件相依圖、無畫面重播 743 項、外部套件使用、Core 與原生程式 Release。Mac 編譯警告位置與內容和前版相同。Linux 18 個階段包括 Release 和無畫面重播 740 項。無畫面腳本保留原有選案及斷言，在 Linux 另用 ELF 和 `readelf -d` 檢查載入相依。正式腳本逐一核對六個新名稱，Linux CI 要求 WorkstationHostTests 正好 28 項。
- Windows 在啟動測試前核對處理器拓撲，兩個目錄共用相同 4 實體核和 8 個 SMT 執行緒。整棵程序樹綁定遮罩 255，工具平行度上限 4。[工作與子程序抽查](affinity.tsv)共 2,595 筆。[14 組篩選條件和結果](windows-groups.tsv)恰好涵蓋 2,536 項主套件測試，逐名核對沒有遺漏或重複。另跑客戶端、舊版 .NET 離線測試、檢查器、Release、[測試封裝](package.json)和[四組舊資料搬遷](migration.json)。解壓比對 611 份檔案，未發布。
- 跨機預檢時 Linux 非登入 shell 找不到 Swift，改用已設定好的登入 shell。Windows 舊驗收程式跨日後按預期停止，另以當日日期核對拓撲再開始，未放寬四核上限。這兩項都在正式測試前處理。額外檢查不重複計入全量表。

## 反向驗證

[逐項修改、測試、預期原因、實際失敗及還原結果](review-reverse.tsv)和[完整對照組](reverse-controls.tsv)記錄各平台 12 個改動、10 個目標測試。R01–R04 檢查真正結束及三種待存來源。R05 檢查先取走計時器的錯誤。R06–R09 檢查備份、還原與匯入前覆寫主檔或吞掉錯誤。R10 以同話題有其他附件為由放過遺失的新檔。R11–R12 檢查拒寫提示與沒有修改時多寫一次。

在可丟棄的副本，將表中 `original` 唯一片段替換成 `mutation`，展開其中的 `\n` 和 `\t`。用 `swift test --filter '類別/方法$'` 執行對應案例，只有該測試真的執行且斷言失敗才算抓到。Mac 與 Linux 每次恢復原檔後重跑該項。Windows 在隔離副本一次編入條件版本，先不設開關確認通過，再按列設定 `AIROOM_B2_CHECK` 為單一編號，依序測試。最後清除開關，還原所有原始碼後重新編譯。三平台均核對雜湊並再跑 10 個目標測試。36 次反向都由指定測試抓到，還原後三平台的 10 個測試均通過。

## 實際程式與額外對照

[Mac 額外執行清單](mac-extra.tsv)採用測試副本和合成資料。程式啟動及結束由測試驅動，沒有使用真人帳號或正式安裝版的使用者資料。

1. 在隔離副本將 [BatchOneWindowTests.swift](BatchOneWindowTests.swift) 放入 `macos/Tests/AIROOMNativeTests`。指定 `QA_WINDOW_OUT` 為空資料夾，執行 `swift test --filter BatchOneWindowTests`。經 Workbench 與 AppDelegate 驗證立即備份、匯出、還原、匯入及結束。另驗無修改不動壞檔、有修改能救回、拒寫收到一次警告、選取消後不再編輯也能重試。確認動作使用注入的回呼。中英文工位畫面在送出前、回覆中、回覆後各渲染一次。上輪是 1900 × 1200 像素，本輪是 950 × 600。依本輪倍率重跑 `669d07b1` 的[舊版畫面測試](../review/BatchOneWindowTests.swift)，用 `swift check-view.swift 舊圖目錄 新圖目錄` [比較](check-view.swift)底部 7% 的狀態列，[六組相同](view-same-scale.txt)。沒有主張整張圖片相同。
2. 在相同測試目錄加入 [ArchiveQuitReadTests.swift](ArchiveQuitReadTests.swift)，兩版執行 `swift test --filter ArchiveQuitReadTests`。每次以 4,000 萬位元組的訊息加一筆待存草稿，直接計數 `prepareToQuit` 內的開啟與封存，再讀回比對。[各三次](quit-io.tsv)均由一次解密、一次封存降為零次解密、一次封存。測量只涵蓋這個呼叫，使用臨時裝置金鑰，不推算完整 App 的結束時間。
3. 另把[三個還原測試](RestoreTimerChecks.txt)臨時插入 `WorkstationHostTests` 類別內，執行 `swift test --filter 'WorkstationHostTests/testReview'`。先拒絕草稿存檔，再送指揮室訊息並觸發還原。在確認中、取消後、直接還原後各等 850 毫秒，確認沒有延遲覆寫。已還原時，安全副本保留失敗的草稿和新訊息。
4. 在 Windows 依[原實機步驟](../README.md#重跑方式)搭配[測試專案](../windows/Probe.csproj)和[本輪 Probe.cs](Probe.cs)，透過實際 HostClient 與 airoom-host.exe 驗證跨程序、跨資料根匯入和重開。原有舊附件遺失、移回原檔及清空草稿均通過。另在程式載入後以合成壞檔取代測試主檔，送出新草稿，確認主檔仍是壞檔就要求結束。從送出草稿到結束為 54 毫秒。重開後新文字、前一則中斷回覆及原附件內容均正確。 [實測輸出](windows-result.txt)。
5. OBS Studio 33.0.3 使用[原錄影測試](../mac/LiveOBSRecordingCheck.swift)及獨立 QA 場景。由 AI Room 開始與停止一次本機錄影。驗證字幕、全部中止及合成音源移除。[影片解碼](obsSignalDrafts-measurement.json)為 5.205 秒、311 幀，H.264 1920 × 1080 與 AAC 48 kHz。測試音設定為 997 Hz，實測 996.97 Hz。沒有推流，退出後[12 份設定](obsSignalDrafts-restoration.txt)雜湊全部復原。

## 自審與限制

`ArchiveState` 負責判斷存檔條件，結束用原本的寫入機制，備份、匯出及還原前則先驗證主檔。`CommandRoomRecords` 先檢查上次失敗，再取走排程。`BackupCenter` 保留凍結副本，還原時使用原有停寫及取消排程機制。刪除已無分支用途的報錯參數，沒有新增公開 API、欄位、儲存格式或 UI 相依，沒有改動 WorkbenchModel 的成員數。兩份來源檔各為 204、99 行，兩份測試檔各為 917、496 行。

未連真實模型、登入帳號或外部更新服務，未執行雙 VTS、前景 WinUI 選檔、真人鍵鼠或公開直播。舊版 .NET 的 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests` 為另外排除的外部整合類別，未列入 35 項 Swift 跳過數。未替審查者簽核。
