## 分開附件預覽與正式讀取，修復交易後同步顯示復原狀態

- 明確區分交易忙碌、附件不可用及已可讀。Mac 畫面遇到忙碌時可取消並退避重試，頭像、工位、茶歇室不會把暫時無法讀取當成永久缺件。快取鍵和實際顯示的立繪來自同一次查詢。
- 保留公開讀圖與正式儲存的等待行為。自審找到早期候選會讓 Mac 無畫面匯出將忙碌誤判為缺圖，已將非阻塞語意留在畫面預覽，新增真鎖測試證明正式讀取會等。用實體鎖身分阻擋同一執行緒重入，不同儲存根仍可各自工作。
- 持續顯示本機交易尚未成功回滾的處理方式，和搬移資料需重新匯入的警語分列。另核對圓桌與茶歇室加入附件、備份遷移與匯出後的警語。只在本機風險、未知狀態或回滾失敗時重讀，附件仍須完成交易才公布。
- 本機驗的是實體檔案鎖、UI 資料來源、公開讀圖契約和跨程序持有者退出。沒有用滑鼠點遍所有畫面、直接透過 CLI 指令派發匯出、讓網路磁碟離線或驗證 Vision 實際去背。同 UUID 舊立繪快取屬既有 Mac 議題，另列 #538。
- 首次新增測試變數未宣告，修正後重新編譯。起初從外層目錄啟動跨程序檢查，找不到子程序。改在隔離套件目錄執行相同的 MaterialLockCheck，得到 LOCK_OK。

### 自審與 SOLID

核對 I2、I4、I7、I13、I15、I19、I22，畫面狀態和寫入許可分開。平台鎖留在 AIROOMFiles，提示刷新用內部小介面，沒有擴大公開協議或 WorkbenchModel 責任。非阻塞只處理等鎖，讀檔與解密耗時仍受本機環境影響。

### 作者驗證

［Codex 2027-01-01 02:17 +08:00］

此為 #533 最新分支的獨立全量。macOS 27.3 arm64、Swift 6.4 為 2,552 通過、17 跳過。Nyarch Linux x86_64、Swift 6.4.3 為 1,988 通過、9 跳過。Windows 11 x64、Swift 6.4.4、.NET 10.0.405 為 3,163 通過、9 跳過。合計 7,703 通過、35 跳過、0 失敗。

Mac 的 23 階段與 Linux 的 18 階段均通過，分別包含 835、832 項無畫面測試。Windows 先核對拓撲，Job Object 和下層程序限同一組 4 個實體核心，另驗證 Release、封裝與 4 組遷移。

反向驗證共 66 組，Mac 28，Linux 19，Windows 19。每組均由指定案例抓到預期差異，還原後通過。Mac 中 10 組沿用首版，已核對相關程式與測試檔指紋相同，其餘 18 組在定稿重跑。

Mac 由隔離的 AI Room 測試宿主控制正式 OBS 33.1.0，檢查場景切換、字幕、錄影與全部停止。5.25 秒 H.264 1920×1080，解碼 312 幀，AAC 雙聲道 48 kHz，校正音 996.97 Hz。未推流。12 份設定還原一致，兩份試錄已清除。

35 筆跳過的名稱與主線相同，包含 34 筆需另啟用的帳號、CLI 或外部服務，以及 1 筆雙 VTS。舊版 .NET 另排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests 和 RoundtableLiveTests，不列入通過或跳過。不含獨立審查者簽核和新提交的 CI。

主幹 289b95be。本次 [來源指紋](reviewed-files.sha256) 及 [Mac 獨立聚焦清單](mac-focused.tsv) 共 241 個通過案例。整體驗收的輸入清單 SHA-256 為 `417bfc0118b9ab4b22ac4931579516c68531c93333792eea5906d83f7819a777`。

[12 組套件](suites.tsv) · [各階段與日誌指紋](checks.tsv) · [跳過原因](skips.tsv) · [Windows 分組](windows-groups.tsv) · [子程序限制](affinity.tsv) · [重跑](rerun.tsv) · [OBS 量測](obs.json)

### 重跑

在隔離副本根目錄執行，保留 Package.resolved。Windows 先把工作程序及子程序固定到相同四個實體核心，再執行。同機所有驗證共用這四核，需先核對核心配對。

```sh
swift test --disable-automatic-resolution -j 4 --filter 'ConcurrentMaterialAccessTests|StateOnlyRecoveryTests|InterruptedRepairTests|WorkbenchHostBindingTests|BackupPresentationTests'
swift test --disable-automatic-resolution -j 4
swift test --package-path core/Packages/AIROOMFiles -j 4
swift test --package-path core/Packages/AIROOMCrypto -j 4
```

聚焦指令用於快速檢查。完整案例名以表格為準。Windows 正式套件依 windows-groups.tsv 中的 TEMP 卷與 filter 分組，合計完整的 Swift 根套件。反向驗證每次只在獨立副本刻意移除表列的一項保護，用 swift test --filter 類別/方法 檢查指定斷言，再還原相同檔案重跑。編譯失敗、沒有執行案例或無關失敗不算命中。

[逐項變更、指定案例、失敗訊息與還原通過的日誌指紋](negative-checks.tsv)
