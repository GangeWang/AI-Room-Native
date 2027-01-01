## 避免舊專案保留後卡住整輪，安全沿用完整的衝突備份

- 成員 B 先把 A 保留的檔案縮小或移除，原本合規的本輪和 A 草稿都放得下，但重建 A 的起點會超限。已在修正前重現。若可安全同步的縮減仍不足，等補充時保留標記並讓其他任務先走。收到補充後保全草稿與待刪原件，提醒衝突，直到再按一次「繼續」才在最新本輪重做。沒有可證明的版本仍拒絕。
- 存檔失敗後重試，僅重用相同專案、輪次、任務、逐檔對照、完成標記及實際內容都相符的備份。權限與 Windows 復原中繼資料也參與核對。所有存取路徑都由當下合法清單重建，不會把備份索引欄位當作目的地。不相符的舊資料原樣保留。
- 加入空檔超過檔案數上限、四位元組限制下需六位元組、等待補充、重開再繼續、相同草稿重試、等長異動、缺完成標記、錯誤任務及損壞副本。Windows 補下載標記與檔案屬性兩例，檢查僅標記差異、另一任務已合入及驗收後原件。
- Linux 的兩筆疑點來自舊測試用建立日期判斷是否換過草稿。重播 531308 與 532303 時保留原目錄檔案描述符，改用 inode 交叉比對。原判斷再次產生相同四處差異。修正判讀後兩次均保留 A 的成果，八個追蹤檔各自符合本輪。第二筆沒有 B。兩次補充由腳本各送一次，收據涵蓋兩筆，沒有衍生任務。
- 上輪 2ce39ce4 的 12 組作者實機套件最終 7,832 通過、35 既有跳過，61 組反向還原通過。Windows 首輪有 8 筆失敗，重測通過，仍由 #433、#514、#522 追蹤，未聲稱時序風險已消除。舊版 0.7.1 各 14 筆為前一輪結果，本次另以兩組 Linux 種子重播。

### 自審與 SOLID

核對 I4、I12、I18 和未完成寫回保護。起點只讀確認過的版本，另存與發布的先後未調換。備份選擇歸檔案型別，決策仍在協調器。未變更公開介面或存檔格式。查找同任務備份會列舉已有資料夾，極大量歷史備份的延遲未單獨量測。

### 作者驗證

［Codex 2027-01-01 02:12 +08:00］

此為 #530、#533 第一候選與 #534 合併測試的隔離副本。分支各自送審，三張 PR 的內容沒有互相帶入。#533 後續另驗最終獨立版。macOS 27.3 arm64、Swift 6.4 為 2,638 通過、17 跳過。Nyarch Linux x86_64、Swift 6.4.3 為 2,069 通過、9 跳過。Windows 11 x64、Swift 6.4.4、.NET 10.0.405 為 3,262 通過、9 跳過。合計 7,969 通過、35 跳過、0 失敗。

Mac 的 23 階段與 Linux 的 18 階段均通過，分別包含 964、961 項無畫面測試。Windows 先核對拓撲，Job Object 和下層程序限同一組 4 個實體核心，另驗證 Release、封裝與 4 組遷移。

反向驗證共 26 組，Mac 8，Linux 8，Windows 10。每組均由指定案例抓到預期差異，還原後通過。

Mac 由隔離的 AI Room 測試宿主控制正式 OBS 33.1.0，檢查場景切換、字幕、錄影與全部停止。5.25 秒 H.264 1920×1080，解碼 312 幀，AAC 雙聲道 48 kHz，校正音 996.97 Hz。未推流。12 份設定還原一致，兩份試錄已清除。

35 筆跳過的名稱與主線相同，包含 34 筆需另啟用的帳號、CLI 或外部服務，以及 1 筆雙 VTS。舊版 .NET 另排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests 和 RoundtableLiveTests，不列入通過或跳過。不含獨立審查者簽核和新提交的 CI。另在 Windows 整合反向驗證啟動第 23 組附件鎖案例前，swift-test 使用 --skip-build 忙等，290 秒沒有 XCTest 事件。我停止該次基準子程序，保留先前 22 組結果，同一份來源重新啟動最後 2 組，通過、預期失敗及還原均有證據。中止的程序不算通過，未確認停滯原因。

主幹 289b95be。本次 [來源指紋](reviewed-files.sha256) 及 [Mac 獨立聚焦清單](mac-focused.tsv) 共 187 個通過案例。整體驗收的輸入清單 SHA-256 為 `f9f46f9e4f8a429ef5342c64c336ada7364edbb60c1673a8343d122b39c59907`。

[12 組套件](suites.tsv) · [各階段與日誌指紋](checks.tsv) · [跳過原因](skips.tsv) · [Windows 分組](windows-groups.tsv) · [子程序限制](affinity.tsv) · [重跑](rerun.tsv) · [OBS 量測](obs.json)

[Linux 原始兩組案例與逐檔證據](replay-evidence.md)

### 重跑

在隔離副本根目錄執行，保留 Package.resolved。Windows 先把工作程序及子程序固定到相同四個實體核心，再執行。同機所有驗證共用這四核，需先核對核心配對。

```sh
swift test --disable-automatic-resolution -j 4 --filter 'ProjectLimit|KeptTaskChanges|InterruptedTaskMerge|ProjectRound|ProjectConflict|ProjectWriteRecovery|ProjectMerge'
swift test --disable-automatic-resolution -j 4
swift test --package-path core/Packages/AIROOMFiles -j 4
swift test --package-path core/Packages/AIROOMCrypto -j 4
```

聚焦指令用於快速檢查。完整案例名以表格為準。Windows 正式套件依 windows-groups.tsv 中的 TEMP 卷與 filter 分組，合計完整的 Swift 根套件。反向驗證每次只在獨立副本刻意移除表列的一項保護，用 swift test --filter 類別/方法 檢查指定斷言，再還原相同檔案重跑。編譯失敗、沒有執行案例或無關失敗不算命中。

[逐項變更、指定案例、失敗訊息與還原通過的日誌指紋](negative-checks.tsv)
