## 固定 OBS 測試時鐘同一步到期的喚醒順序並驗證取消

- 在原 UUID 字典版本只增加觀測編號。同一組輸入重跑四次，依序得到 3/2/1/5、5/1/3/2、3/1/5/2、1/2/5/3，證實發送順序不固定。這是測試替身問題。
- 測試時鐘使用遞增序號，按期限再按登記先後發送 resume。A 案的等待依序為 3、2、2、4 秒，一秒後補一個 1 秒等待，下一步推進兩秒應發送 2/3/5/1。B 案同時到期三人，取消中間一位只發送 1/3。
- 補驗剛好到期、未到期、取消後清理及同一步跨不同期限。驗的是呼叫 resume 的順序，後續工作何時執行仍由 Swift 排程器決定。保留全部 56 個既有聚焦案例，沒有更動產品時鐘、場景重查、開場或停止時限。

### 自審與 SOLID

核對 I22、I24，停止中擋還原與開播收播配對測試仍在。本次只變更測試替身及測試，不改正式依賴、協議、平台分層或儲存格式。

### 作者驗證

［Codex 2027-01-01 02:12 +08:00］

此為 #530、#533 第一候選與 #534 合併測試的隔離副本。分支各自送審，三張 PR 的內容沒有互相帶入。#533 後續另驗最終獨立版。macOS 27.3 arm64、Swift 6.4 為 2,638 通過、17 跳過。Nyarch Linux x86_64、Swift 6.4.3 為 2,069 通過、9 跳過。Windows 11 x64、Swift 6.4.4、.NET 10.0.405 為 3,262 通過、9 跳過。合計 7,969 通過、35 跳過、0 失敗。

Mac 的 23 階段與 Linux 的 18 階段均通過，分別包含 964、961 項無畫面測試。Windows 先核對拓撲，Job Object 和下層程序限同一組 4 個實體核心，另驗證 Release、封裝與 4 組遷移。

反向驗證共 12 組，Mac 4，Linux 4，Windows 4。每組均由指定案例抓到預期差異，還原後通過。

Mac 由隔離的 AI Room 測試宿主控制正式 OBS 33.1.0，檢查場景切換、字幕、錄影與全部停止。5.25 秒 H.264 1920×1080，解碼 312 幀，AAC 雙聲道 48 kHz，校正音 996.97 Hz。未推流。12 份設定還原一致，兩份試錄已清除。

35 筆跳過的名稱與主線相同，包含 34 筆需另啟用的帳號、CLI 或外部服務，以及 1 筆雙 VTS。舊版 .NET 另排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests 和 RoundtableLiveTests，不列入通過或跳過。不含獨立審查者簽核和新提交的 CI。另在 Windows 整合反向驗證啟動第 23 組附件鎖案例前，swift-test 使用 --skip-build 忙等，290 秒沒有 XCTest 事件。我停止該次基準子程序，保留先前 22 組結果，同一份來源重新啟動最後 2 組，通過、預期失敗及還原均有證據。中止的程序不算通過，未確認停滯原因。

主幹 289b95be。本次 [來源指紋](reviewed-files.sha256) 及 [Mac 獨立聚焦清單](mac-focused.tsv) 共 66 個通過案例。整體驗收的輸入清單 SHA-256 為 `f9f46f9e4f8a429ef5342c64c336ada7364edbb60c1673a8343d122b39c59907`。

[12 組套件](suites.tsv) · [各階段與日誌指紋](checks.tsv) · [跳過原因](skips.tsv) · [Windows 分組](windows-groups.tsv) · [子程序限制](affinity.tsv) · [重跑](rerun.tsv) · [OBS 量測](obs.json)

### 重跑

在隔離副本根目錄執行，保留 Package.resolved。Windows 先把工作程序及子程序固定到相同四個實體核心，再執行。同機所有驗證共用這四核，需先核對核心配對。

```sh
swift test --disable-automatic-resolution -j 4 --filter 'OBSTestClockTests'
swift test --disable-automatic-resolution -j 4
swift test --package-path core/Packages/AIROOMFiles -j 4
swift test --package-path core/Packages/AIROOMCrypto -j 4
```

聚焦指令用於快速檢查。完整案例名以表格為準。Windows 正式套件依 windows-groups.tsv 中的 TEMP 卷與 filter 分組，合計完整的 Swift 根套件。反向驗證每次只在獨立副本刻意移除表列的一項保護，用 swift test --filter 類別/方法 檢查指定斷言，再還原相同檔案重跑。編譯失敗、沒有執行案例或無關失敗不算命中。

[逐項變更、指定案例、失敗訊息與還原通過的日誌指紋](negative-checks.tsv)
