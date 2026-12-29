# #504 三審修正與驗證

［驗證 Codex 2026-12-29 18:45 +08:00］

[Claude 三審](https://github.com/GangeWang/AI-Room-Native/pull/504#issuecomment-8181424110) 針對 `73a9b32a`（程式 `55bc8708`）。本輪程式為 `b38454ff`，修正範圍仍在 #501 的第 1–6 項。第 7–9 項、共用第 14 項及 #506 不在本輪結案範圍。

## 工位能否丟棄與還原

| 原工作資料夾或副本狀態 | 動作與結果 |
|---|---|
| 原代號消失、上層 junction 或目錄 symlink 已經斷開、原目錄變成檔案 | 在原副本寫入未套用的修改。直接換資料夾仍保留修改。明確丟棄後，工作副本和快照都保留於 AI Room 回收區，可換資料夾，能在列出位置讀回修改。重新連上原目錄仍不允許自動還原。另行確認才能清除。 |
| Windows 回報為網路磁碟機 | 注入磁碟種類，使用隔離的本機路徑做對照。這個來源無法確認時，只允許明確丟棄轉為手動取回。網路磁碟不得當作受信任的私有回收根，此案例未向網路送出查詢。 |
| 來源被占用 | 對來源開啟不共用的 Win32 目錄控制代碼，確認丟棄被拒、回報使用中，內容、可撤銷狀態仍在。釋放後丟棄並還原兩份，異動仍在。 |
| 缺少基準、私有路徑異常、寫回未完成 | 原有副本不完整的處理保留。只把外部來源核對納入這次的手動取回例外。私有路徑、來源為個人目錄、未完成寫回以及非明確丟棄仍依原保護判斷。 |

Host 改用「無法確認原工作資料夾」，不再把代號消失或無法驗證的來源一律說成遭刪除。中文與英文分開驗，並與副本缺少基準的訊息對照。舊收據欄位維持相容。

## 掛載路徑與專案提示

- **Volume GUID**　以 Win32 從測試目錄的控制代碼取得磁碟區名稱，建立指向同卷隔離子目錄的真實 NTFS junction，驗證工位、App 資料根、指揮室工作樹和 Git 資料的回收與還原。另以合成掛載點記錄驗證單獨的磁碟區根名稱、非正規 GUID、無分隔符、越界路徑和不合法檔名。沒有把任意裝置命名空間開放給使用者輸入。
- **磁碟根**　以普通代號的磁碟根為 junction 目標，驗證根目錄的二次核對，再透過它存取已確認屬於測試的子目錄。只將該子目錄設為原始工作區。結束時先解除測試建立的單一連結，不走訪其指向的根。
- **同一專案兩筆副本**　舊、新兩種命名分別建立兩筆真實回收紀錄，讓第一筆確實符合密封收據和原資料身分。兩筆時不指引使用者還原任一份，也不更動內容。只剩符合的那筆時才提供還原引導。
- **架構複查**　來源無法驗證時能否手動取回由 Core 決定。磁碟種類、實體目標、連結固定及控制代碼留在 AIROOMFiles。私有收據寫入沿用 ACL、名稱和不覆寫檢查，取得掛載目標後不再假設必有 DOS 代號。Host 和 WinUI 負責使用者看到的文字。針對測試用途可替換磁碟種類和來源識別，不引進額外依賴容器。

## 本輪驗證

| 平台 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| macOS 27.3 arm64、Swift 6.4 | 2,330 | 17 | 0 |
| Linux 7.3.9 x86_64、Swift 6.4.3 | 1,779 | 9 | 0 |
| Windows 11 x64 26300、NTFS、Swift 6.4.4、.NET 10.0.405 | 2,876 | 9 | 0 |
| 合計 | 6,985 | 35 | 0 |

本表列送審版實測，每個平台的每個案例只算一次。由 `55bc8708` 的 7,008 筆增加 12 筆，共 7,020 筆。相同的 35 筆依既有條件跳過。舊版 .NET 離線另排除的 3 類線上測試未計入分母。Windows 桌面 x64 Release 0 警告、0 錯誤，舊 .NET 離線 302 項通過。GitHub CI 與後續他人驗收不在本表內。

[平台與套件](suites.tsv) · [逐例清單](cases.tsv) · [新增案例](added.tsv) · [跳過原因](skips.tsv) · [舊版離線排除](legacy-exclusions.tsv) · [受測檔案與送審雜湊](source-proof.tsv) · [四核心樣本](affinity.tsv) · [Unix 檢查](unix-checks.tsv)

1. 以獨立工作目錄和合成資料執行。[原始重跑方法](../README.md#重跑) 的 Swift 根套件、AIROOMFiles、AIROOMCrypto、Windows 檢查器、Client 與舊 .NET 離線測試皆納入。逐平台比對探索的完整名稱與實際結果，外加的精選、反向測試與重播未重複計入。Windows 使用 C 槽及 E 槽的隔離暫存區，主套件按互斥清單分批。整批共用四個實體核心（邏輯處理器 0–7，mask 255），限制所有子程序，Swift `-j 4`、MSBuild `-maxcpucount:4`，移除測試程序的備份與還原特權。四核心工作物件共 15 批，抽樣 13,684 筆子程序，均在遮罩 255 內。抽樣含原測、刻意失敗和重跑。
2. 在 Windows NTFS 執行下方指令，包含 65 個聚焦案例。65 項原測與補強雙語斷言後各通過一次。最後再加入 DeepSeek 與 Git，合計 96 項全過。執行時 CPU 抽樣和測試輸出共用日誌，擷取時只移除可辨識的 CPU 抽樣行並核對完整案例名稱。
3. [反向變異逐項清單](review-reverse.tsv) 的 original 和 mutation 為單一替換片段，反斜線 n 表示換行。可以在拋棄式副本依序跑原版、只改該條、復原，同一個案例使用 `swift test -j 4 --filter '測試類別/方法名$'`。驗證要求只命中該案例，編譯失敗、跳過或沒有執行均不算成功。先驗 13 項指定案例全過、加入切換條件但不啟用時 13 項仍通過，再逐一啟用 19 處改動。每次只啟用一處、執行對應測試，19 次均抓到預期問題。程式復原後再跑 13 項全過。第 20 組直接在隔離副本移除 YAML 清理，改前和還原後各跑過一次。20 組的還原檔案雜湊均與原版相符。
4. [OBS 量測](obs.json)　Mac 上由 AI Room 的隔離測試啟停 OBS 33.0.3，本機錄影 5.250 秒。H.264 1920 × 1080、AAC 48 kHz 雙聲道。完整解碼 314 幀，308 幀高於亮度門檻，997 Hz 校準音量測為 996.97 Hz。字幕、工作取消、停止和設定還原皆核對。未推流，結束後 12 份原設定的 SHA-256 全數相符。

```sh
swift test -j 4 --disable-automatic-resolution --filter 'WindowsDeskOriginTests|WindowsRecycleRootTests|WindowsRecycleSymbolicLinkTests|WindowsRecycleVolumeTests|WindowsCommandRetirementTests|WindowsProjectRecycleTests|SettingsRecycleTests'
```

## 失敗紀錄與重跑

[三輪 Windows 主套件結果](windows-attempts.tsv)及[單跑與指定測試](reruns.tsv)保留了前兩輪結果。時間為台灣時間，均在 2026-12-29。三輪所用的產品程式完全一致。兩次調整都在測試程式，檔名與雜湊可核對。

| 批次 | 輸入與結果 |
|---|---|
| `review504r3` | Windows 首輪主套件 2,342 通過、9 跳過、2 失敗。跨資料夾的 DeepSeek 替身回報工作目錄不符，沒有如預期用完整前情續跑。Git 雙輸出替身的標準錯誤比預期多 55 位元組。 |
| 單獨複驗 | 上一版 `55bc8708` 與此次版本的隔離副本各跑兩項，皆通過。測試名稱、結果和輸出雜湊見上表連結。失敗當時未記下原始標準錯誤的完整內容，尚未證實共同原因。已記入 [#510](https://github.com/GangeWang/AI-Room-Native/issues/510)，保留兩道原斷言。 |
| `second504r3` | `SettingsRecycleTests.swift` 的斷言改為分開測中文與英文。兩項前次失敗都通過。另有一次 DeepSeek 測試把共用暫存區裡原本就有的 41 位元組舊版提示檔 `airoom-dsh-slot-4` 誤判為本輪遺留的 YAML。這次主套件共 2,343 通過、9 跳過、1 失敗。 |
| 受控重現 | 在獨立 TEMP 以不覆寫方式放入同名的合成提示檔，內容為 1 到 41 的連續位元組。舊版 `DeepSeekHarnessTests.swift:118` 的前綴清單斷言失敗。新版讓替身記錄收到的第 4 個參數，驗實際生效的 patch 檔案名稱及清理結果。停用該次清理時第 124 行 `XCTAssertFalse` 失敗，還原後通過。結束時舊提示檔的內容與 SHA-256 完全相同。 |
| `done504r3` | 最終版增加 `DeepSeekHarnessTests.swift` 的針對性檢查。Windows 重跑完整主套件、檔案與加密套件、桌面 Debug、Client 與檢查器。Mac、Linux 重跑完整主套件並比對重跑前後的檔案指紋。其他未受測試檔變動影響的檢查沿用同輪結果。 |

重跑這兩個偶發案例及完整的 96 項聚焦測試，可使用下列指令。Windows 先限制父程序及子程序共用同一組四實體核心。要重現舊提示檔影響，使用全新的本機測試目錄作為 TEMP 與 TMP，放入上述 41 位元組檔案，勿清除既有續談資料。

```sh
swift test -j 4 --disable-automatic-resolution --filter 'testASessionFromAnotherFolderRestartsWithTheFullPrompt|testDrainsBothOutputsWhileSendingInput'
swift test -j 4 --disable-automatic-resolution --filter 'DeepSeekHarnessTests|DeepSeekCopyTests|DeepSeekHintTests|GitProcessRunnerTests|WindowsDeskOriginTests|WindowsRecycleRootTests|WindowsRecycleSymbolicLinkTests|WindowsRecycleVolumeTests|WindowsCommandRetirementTests|WindowsProjectRecycleTests|SettingsRecycleTests'
```

## 交付範圍

測試在 #504 自己的分支上執行。對照 `origin/main` 的 `9d80ab46`，重疊的 TODO、Client 測試專案、工位與中斷卡片逐檔試合沒有文字衝突。此處未把 #505 或 #507 的整合結果算為作者實測。

### 限制

選用 Windows 確認未指派的代號模擬重開話題時失去原磁碟的情境。沒有真的拔碟、建立網路分享或掛卸磁碟。Volume GUID 指向隔離子目錄的 junction 與裸根記錄有分開驗證，未完整驗收無磁碟代號的新磁碟從選取開始的流程。系統長路徑開關為 0，本輪沒有變更。沒有真人操作 WinUI、實際 OneDrive、真模型或雙 VTS。CI 和 Claude 的確認各自另計。
