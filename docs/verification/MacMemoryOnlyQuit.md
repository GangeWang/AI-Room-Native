# Mac 只在記憶體時結束與還原驗證

基準為 #244 合併點 `37d276b`。結束判斷與還原測試從 `90522d4` 開始，`0cec188` 補上還原等待狀態，`b19e945` 修正 Mac 視窗攔下結束指令的問題。只有 #195 改變產品行為，#197～#200 驗收既有還原及提議流程。

## 自動測試

在儲存庫根目錄執行。第一組涵蓋五個結束測試與兩個還原案例。

```sh
cases='QuitConfirmationTests|testASecondUnreadableFileAfterASuccessfulRestore|testConfirmingARetryAfterItsSourceDisappears'
(cd macos && swift test --filter "$cases")
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

[反向補丁](MacMemoryOnlyQuit_revert.patch) 將記憶體模式和「還原確認框等待中」兩種情況改回直接結束，保留測試和 `.saved`、`.unavailable` 分支。在獨立匯出區驗證，預期只有 `testQuittingWithMemoryOnlyChangesNeedsConfirmation`、`testQuittingWhileARestoreQuestionIsWaitingNeedsConfirmation` 和 `testMemoryOnlyEditsStillNeedConfirmationWhileARetryQuestionIsWaiting` 失敗。撤銷補丁後五項都應通過。

```sh
patch=docs/verification/MacMemoryOnlyQuit_revert.patch
snapshot=$(git log -1 --format=%H -- docs/verification/MacMemoryOnlyQuit.md)
check=$(mktemp -d)
git archive "$snapshot" -- macos "$patch" | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  git apply --check "$patch" && git apply "$patch" || exit 1
  swift test --package-path macos --filter QuitConfirmationTests
  git apply -R "$patch" || exit 1
  swift test --package-path macos --filter QuitConfirmationTests
)
```

在 `90522d4` 的第一版反向測試，只有記憶體模式的斷言失敗，還原後三項通過。全套共 896 項，879 通過、17 跳過、0 失敗。對照 #244 的 891 項逐名比對，結果全部一致。

後續修正（Claude 審查 #245 時發現）：在只用記憶體時再按一次「恢復這份備份」，確認框等待期間儲存狀態是 `.unavailable`，但先前的修改仍只在記憶體中，原本的判斷會直接結束。修正後確認框等待中也會詢問，訊息說明不會覆蓋資料、只在記憶體中的修改會遺失。全套 898 項，881 通過、17 跳過、0 失敗，和 `776b2c3` 逐名比對，原有結果全部一致，新增兩項通過。套用上方反向補丁後只有三項預期案例失敗，撤銷後五項全過。這一版尚未驗證實際的結束指令。

在隔離 Mac 上操作 `0cec188`，原生提示開著時按 ⌘Q 或從 App 選單結束，程式留在原處，沒有顯示預期的結束警告。改用工作室內的確認畫面後，結束要求能抵達 AppDelegate。最終 `b19e945` 的全套 898 項有 881 通過、17 既有跳過、0 失敗。與 `0cec188` 逐名比對，結果相同。相對 #244 新增的七項均通過。反向測試仍只讓上述三項失敗，撤銷後五項全過。

## Mac 實機重跑

只在隔離副本做故障測試。保留 AppDelegate、設定、工位、人物卡和還原服務，在臨時編譯副本的入口替換測試資料來源。每次啟動用全新目錄及記憶體金鑰。可複用 `RecoveryTests.swift` 中的 `TestStateProtector` 並匯入 CryptoKit。停用啟動問候及版本檢查。測試用 App 應有獨立的套件識別碼。不要修改正式版的 Application Support 或 Keychain。

```swift
// 僅用於臨時副本，root 是本次新建的空目錄。
let store = try LocalStateStore(root: root, protector: TestStateProtector())
var saved = SavedState()
saved.settings.userName = "QA-Restored"
saved.settings.checkForUpdates = false
try store.save(saved)
let backup = try store.backup()
let file = root.appendingPathComponent("state.aesgcm")
try Data("fixture-A".utf8).write(to: file)
let model = WorkbenchModel(store: store, startsBackgroundWork: false)
```

1. **#197** 啟動出現解密失敗提示。從「設定與連接」的「資料與備份」預覽手動備份，選「恢復這份備份」，先備份再恢復。確認未驗證的副本已保留，再按「繼續覆蓋目前資料」。檢查稱呼回到 `QA-Restored`，儲存回到 `.saved`。
2. **#198** 保持同一次執行，在上述隔離目錄把目前檔案改為 `fixture-B`，重做相同還原。再次出現確認，兩份未驗證副本的路徑不同，分別比對到 A、B。這次按取消，工具列改成黃色鎖。
3. **#195** 在黃色鎖狀態按 ⌘W，確認主視窗關閉而程序還在。再以 ⌘Q、App 選單及「結束 AIROOM」確認會出現警告。Esc 或「取消」保留當下工作，再次 ⌘Q 不會疊出兩個警告。只有點「結束」才退出。另測 `.saved` 及沒有等待確認的 `.unavailable` 直接退出。每次結束後如需繼續驗證，以新合成資料重新建立前置狀態。
4. **#199** 取消覆蓋後再次恢復手動備份。在第二次確認時，一輪保留來源，成功回到正常存檔。另一輪在第二次確認框出現時才把測試用 `backup` 移到隔離目錄內的其他位置。按確認應回報找不到來源，回到黃色鎖。自動測試另檢查先前輸入的記憶、損壞的主檔和副本均保留。
5. **#200** 在黃色鎖時，準備只有兩句合成訊息的 Claude 工位話題，內容為固定偏好「用繁體中文先列測試結果，再說細節」和成員的確認。僅在已授權使用模型時，從話題選單按「請成員從這個話題提議記憶」。實機使用真實 Claude CLI，人物卡出現符合偏好的一條待審提議。沒有按「保留」。執行前與確認退出後，主檔、三份未驗證副本和移開的手動備份 SHA-256 逐一相同。

### #195 還原時要求結束

1. 第一次啟動遇到解密失敗，依 #197 走到「目前存檔無法驗證」。即使還沒編輯，這時要求結束也會詢問。取消結束後，核對原本的副本路徑仍在。這是刻意保守的取捨，等待時無法只靠儲存狀態區分有沒有編輯。
2. 取消覆蓋並關閉提醒。在成員管理新增一條合成記憶，再選同一份手動備份，停在「目前存檔無法驗證」。此時「開始新對話」停用，按 Return 不會覆蓋。
3. 分別按 ⌘Q、App 選單的「結束」及工作室「結束 AIROOM」。每次都應看到「還原還在等你決定」。用 Esc 或取消返回時，核對當次副本路徑沒有改變。再取消還原，回到成員管理讀回原本那條記憶。
4. 分兩輪驗收結束和覆蓋。在等待時確認結束，重比主檔和所有未驗證副本，內容仍是 `fixture-A`。另一輪明確按「繼續覆蓋目前資料」，稱呼回到 `QA-Restored`，正常存檔後 ⌘Q 不再詢問。

實機驗證使用獨立編譯的測試副本。⌘W 收到原生關窗事件，應用程式選單及 ⌘Q 直接操作。選單列圖示未由工具直接點擊，改由驗收選單載入相同的 `StudioMenuBar`，點其「結束 AIROOM」按鈕。確認框中英文均檢查過。#200 實跑在精簡圖示綁定前，精簡前後工位、模型執行及記憶流程相同。驗收用的操作選單、資料和金鑰沒有加入產品。

## 額外檢查

- SOLID 檢查涵蓋結束事件、提示、資料來源與原有還原邏輯。AppDelegate 弱參照目前工作室，每次結束重讀儲存狀態。QuitConfirmation 將狀態判斷與 AppKit 互動分開。RestoreConfirmation 只負責呈現，沿用既有的確認和取消動作。核心模組、WorkbenchModel 成員數、存檔格式及既有還原服務均未改動。架構預算測試通過。
- AI Room 控制 OBS 33.0.3 本機錄影。補驗時 `0cec188` 錄得 5.184 秒、310 幀，最終版 H.264 1920×1080、AAC、5.250 秒，逐幀讀回 313 幀。收到字幕，全部中止能停止錄影。清理時退出指令回報 -128，覆核原設定檔和場景集合已恢復，沒有殘留 OBS 程序或測試埠監聽。沒有對外推流。
