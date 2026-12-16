# be706a6 起的完整累積審查（Claude）

**審查終點 [53696cb](https://github.com/GangeWang/AI-Room-Native/commit/53696cbbf8837f64a5e6334975c8c0c6bdc3daf0)（#328 的 head）。** 審查時 main 是 9d4434d，還不含 #328，所以用 #328 的 head 當終點，程式碼和 #328 合併後的 main 相同。基線 [be706a6](https://github.com/GangeWang/AI-Room-Native/commit/be706a6f25a0de86fd68589e3b4d41ec5d087e0b)。

Claude 2026-12-16 08:18 +08:00 寫。這份是 Codex 在 #328 做的 #235 之外，另一份獨立的靜態審查，沒有重跑 Codex 的 178 個路徑表，也沒有實機。

Codex 於 2026-12-16 08:36 +08:00 校正變更行數、占比及三個測試的類別歸屬，對照兩端原始碼與 [#333 的 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49682413749/job/153034937132)。

## 範圍

- `git diff be706a6 53696cb`：255 檔，+21,681／−1,140，360 個提交（77 個合併）。
- `macos/Sources` 增加 4,112 行、刪除 956 行。以全倉庫新增與刪除合計 22,821 行為分母，產品碼占 22.2%（AIROOMCore 14.1%、AIROOMNative 7.7%、AIROOMApplePDF 0.4%），`macos/Tests` 占 44.5%，`docs/verification` 占 27.1%。各項分別四捨五入。
- Windows 的 `windows/` 沒有改動。

## 怎麼審的

每個 PR 在合併前都做過兩層審查（自己的差異、對 be706a6 的累積差異）。這次只看終點的整體，重點放在單一 PR 看不到、要疊起來才會出問題的地方：

1. **存檔狀態的寫入點**：在終點搜尋所有寫 `storageAvailable`、`memoryOnly` 的地方，確認 I2（只在記憶體 ⇒ 不能存檔）在每個寫入點都成立。
2. **還原入口和忙碌判斷**：列出所有 `BackupCenter.replace／confirm／cancel` 的呼叫端，以及兩個 `RestoreHost` 的 `canRestore`，核對 I5、I6、I13。
3. **Core 入口權限**：把 Core 各引擎、Session、`HeadlessDeskHost` 的 public／package 函式逐一列出，看第一個 guard，找沒有權限檢查卻會改存檔或寫檔的入口。
4. **磁碟寫入**：搜尋 Core 和 App 所有 `storeAttachment`、`save`、`createDirectory`、`write(to:)`，回頭看所在函式有沒有存檔檢查（I4）。
5. **畫面停用條件**：列出所有依存檔狀態停用的按鈕，再找沒有任何存檔條件、但會呼叫受限入口的畫面（I10）。
6. **房間目標**：搜尋 `?? active…ID` 這類「指定 ID 失效就改用目前選取」的寫法（I23）。
7. **測試有沒有消失或變弱**：比對 be706a6 和終點所有 `func test…` 的名稱，再看累積差異裡刪掉的 `XCTAssert`、新增的 `XCTSkip`。
8. **SOLID**：看整串拆分後的 Core／App 邊界。

## 結論

**沒有找到這串引入的新錯誤。** 審查期間已經記下的疑慮都還在 TODO 雜項（見下面「這串引入、仍開著的」）。這次另外找到三件，都是 be706a6 就有或不影響行為，已開雜項 issue。

### 這次新找到的（都是靜態推論，沒有實際測出來過）

| issue | 來源 | 內容 |
|---|---|---|
| [#330](https://github.com/GangeWang/AI-Room-Native/issues/330) | be706a6 就有 | 只在記憶體或存檔不能用時，排程頁「建立排程／儲存修改」仍可按。`AutomationEngine.saveSchedule` 拒收時回報「請填寫有效的排程名稱、時間與內容」，畫面接著清空表單。 |
| [#331](https://github.com/GangeWang/AI-Room-Native/issues/331) | be706a6 就有 | `ImageGenerationEngine.storeReference` 沒查存檔狀態就寫加密附件，只靠畫面擋；取消畫圖視窗會留下沒被引用的參考圖。和這串定下的「Core 入口自己擋」不一致。 |
| [#332](https://github.com/GangeWang/AI-Room-Native/issues/332) | 這串留下的小事 | `ArchiveStore.storageAvailable` 仍可寫，正式程式碼沒人用，只有兩個測試用。不影響行為。 |

### 這串引入、仍開著的（審查時已記）

- #329 工位文字框在存檔不能用時沒停用（#328）。
- #230、#231、#233 ZCode 續談與回覆解析的疑慮（#178、#185）；#229 附件檢查重複（重構）。
- #287 OBS 第一次切場景逾時，只觀察（#275、#278）。
- I20 的推論：存檔後隱私規則變嚴時，排程每次 tick 都被擋、重報錯誤，過寬限期記跳過。

### be706a6 就有、仍開著的（摘要）

#224 降版改寫成員程式、#226 ZCode 功能缺口、#207–#210 和 #208 的 Windows 那半、#234、#238、#239、#240，以及這次的 #330、#331。

## 逐項核對（終點 53696cb）

1. **寫入點（I2）**：正式程式碼寫 `storageAvailable`／`memoryOnly` 只剩 `ArchiveState`（didSet、`acceptLoadedState`）、`LaunchSequence`（讀檔失敗）、`BackupCenter`（還原成功、需要確認、取消或確認後失敗）。`memoryOnly = true` 只在 `enableMemoryOnlyEditing`，呼叫端是 `cancel` 和「確認後失敗」，兩者都只在 `.needsConfirmation` 把 `storageAvailable` 設成 false 之後才走得到。成立。唯一的例外是 #332 那個沒人用的 setter。
2. **還原（I5、I6、I13）**：Mac 的還原、匯入、確認、取消都經過 `WorkbenchModel` → `BackupCenter`，另一個入口是 `HeadlessDeskHost`。兩邊的 `canRestore` 都用 `Workstation.canRestore`，忙碌判斷來自同一個 `ActivityState.anythingRunning`（工位、茶歇、圓桌、專案、直播、指揮室；畫圖用 `roomRunning`）。`BackupCenter` 有 `isRestoring` 防重入，確認時再查一次 `canRestore`（I22）。成立。
3. **Core 入口（I11、I12）**：#317、#328 補完後，列出的入口都有 `canEdit` 或 `storageAvailable`（或經由 `canStart`、`writableStore`、工位的 `desk`）檢查。沒有檢查的只剩停止類（stop、stopAll、clearStop，刻意保留）、唯讀查詢，以及指揮室的 `setBudgetLimit`（指揮室這串沒改，沿用 be706a6）。`resolveProposal` 在 be706a6 沒有 guard，現在已有 `canEdit`。
4. **磁碟寫入（I4）**：be706a6 只靠畫面擋的四個（`storeMemberImage`、`backup`、`exportPortable`、`deleteBackup`）現在都在函式內查 `canPersist`。還沒跟上的只有 #331 的 `storeReference`。`BackupCenter.cancel` 進入只在記憶體時會建工作資料夾（a247bb6 為 I8 刻意加的），和工位在不能存檔時不建個人資料夾的做法不同，但不寫存檔內容。
5. **畫面（I10）**：成員、設定、工位、圓桌、茶歇、舞台、專案頁都依三態停用。完全沒有存檔條件的畫面是排程頁、成員生活編輯、直播房、指揮室。生活編輯的新增、修改記憶走 `canEdit`，失敗時保留輸入；直播房、指揮室這次沒逐一看。排程頁的新增會清空表單，就是 #330；#328 給排程開關和刪除加了 `canEdit`，在讀不到存檔時按了沒反應也沒說明，併在 #330 一起看。
6. **房間目標（I23）**：只剩 `LoungeStore.roomID(_:)` 在沒指定 ID 時用目前選取，Core 會先確認指定的 ID 還在。成立。
7. **測試**：be706a6 的 770 個測試名稱在終點都還在，排程、舊專案與參考圖三案在兩端都屬於 [`AIROOMCoreTests.SmallEngineTests`](MacA279/cases.tsv#L744-L746)。累積差異刪掉 32 行 `XCTAssert`，抽查都是改寫成新斷言或搬到 Core（例如停止時的取消改成先算 `expected` 再比對），沒有新增 `XCTSkip` 或 `XCTExpectFailure`。終點 CI 1,278 項（1,261 通過、17 跳過、0 失敗）。

## SOLID（整串累積）

- **S**：`WorkbenchModel` 從 I14 記的函式 48、屬性 29 降到終點的 42、28，啟動、還原、工位、茶歇、專案、直播的接線搬進 Core 的 `LaunchSequence`、`BackupCenter`、`DeskSession`、`LoungeSession`、`ProjectSession`、`LiveSession`。存檔權限現在分在三層（畫面停用、Store、Core 引擎），`HeadlessDeskHost` 另有自己的 `ready`。各層判斷一致，但沒有一個共用的權限物件，新增入口時要記得三處。
- **O**：新增執行器仍要改 `Executor` 的 `acceptsFiles` 和各處 switch，已記在 #214。
- **L**：`RestoreHost` 兩個實作（Mac、無畫面）語意一致，無畫面的 `startBackgroundWorkIfAllowed` 是空的，協定允許。`RoundtableDeliberation.post`、`ProjectFlowServices.post` 改回傳 Bool（#328），所有實作的 false 都代表「沒收下」。
- **I**：新協定都很小（`RestoreHost` 4 項、`StoppableWork` 2 項、`DeskComposer` 2 項、`LaunchSteps`）。
- **D**：Core 透過 `ScopedFileAccess`、`DraftSaveScheduling`、`CLIRunning`、`StateProtector` 取得平台服務，但 `PlatformDefaults` 仍在 Core 裡放 Apple 預設實作，所以 Linux 編不過（#284、#285、#286 處理中）。

## 沒測

- 沒有實機。Mac 實機由 #236 補。
- Windows 沒有接共用 Core，沒有驗證 public API 改動（`post` 回傳 Bool 等）對 Windows 的影響。
- Linux 上 Core 仍編不過（#286），CI 的 Linux 步驟是「診斷用、失敗不擋」。
- Codex 的 178 個路徑、反向驗證（mutations.tsv）沒有重跑。
- 這次的三件都沒有寫測試去重現。
