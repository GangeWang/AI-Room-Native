# macOS 啟動、儲存、鎖頭與帳號提示驗證

基準為 #190 合併點 `c83e369`。四項各有一筆修正和測試。每項都曾單獨套用至相同的乾淨基準，編譯後執行本項回歸測試和五項架構檢查。每輪還原副本並比對原始檔，確認下一項沒有帶入前一項程式碼。

## 實測結果

| 修正 | 單獨通過 | 累計相關通過 | 累計全套通過 | OBS 秒數 |
| --- | ---: | ---: | ---: | ---: |
| `a247bb6` 只在記憶體時的工作資料夾 | 7 | 41 | 861 | 5.184 |
| `bdca547` 手動寫入和刪除備份 | 7 | 68 | 863 | 5.250 |
| `5606649` 工具列鎖頭 | 6 | 41 | 864 | 5.184 |
| `7197bde` ZCode 登入狀態 | 7 | 54 | 866 | 5.184 |

每輪全套皆為 17 跳過、0 失敗。逐項比對上一輪測試名稱與結果，既有項目均相同。最後共 883 項，跳過的為 15 項 CLI 或模型、1 項線上版本檢查和 1 項 VTube Studio 實測。

1. **工作資料夾**。用無法解密的合成存檔啟動，取消還原及確認後還原失敗原本都會在 `CommandPlan.workingDirectory` 報 `invalidWorkspace`。進入記憶體模式時建立預設工作資料夾，確認前不建立。保留原始資料與安全副本。測到 CLI 工作目錄檢查，沒有啟動真實模型。權限不足或路徑已被一般檔案占用時仍由既有檢查回報錯誤。
2. **手動寫入**。直接呼叫模型方法，驗證載入中、等待還原確認與取消還原後均不能寫入頭像、手動備份、匯出或刪除備份。原本在測試副本上可刪除未驗證的安全副本。修正後預覽和還原仍可使用，正常儲存時四種操作皆成功。還原過程本身的安全備份沒有被擋下。
3. **鎖頭**。SwiftUI 對 `background` 和 `surface` 的色彩解析結果顯示，淺色模式對比分別從 1.172、1.282 提高到 5.423、5.935。深色維持 12.872、11.405。以原黃色建立對照，測試底線為 3。另用 SwiftUI 離屏算繪圖示，未量測正式版半透明工具列在不同桌布下的實際像素。
4. **ZCode**。使用隔離目錄和假程式，驗證已登入、未登入及不支援格式。改變合成檔案後，舊結果留到下一次背景檢查才更新。設定、工作台和提醒共用檢查結果。不啟動 ZCode，不使用真實帳號，不改變官方 App 登入流程。

每輪另外透過 AI Room 控制 OBS 33.0.3 本機錄影，確認字幕、啟停、1920 × 1080 H.264、AAC 音訊、原有設定及場景還原。四次退出都回報 `-128`，另查已無 OBS 程序及測試連接埠監聽。

## 回歸測試

在專案根目錄重跑。第一行驗證上述七個案例，第二行跑全套。

```sh
cases='RecoveryTests.testCancellingAnUnverifiedRestoreKeepsEditsInMemoryOnly|RecoveryTests.testAConfirmedRestoreThatFailsKeepsEditsInMemoryOnly|RecoveryTests.testManualWritesWaitForLoadThenWorkInSavedMode|RecoveryTests.testPendingAndCancelledRestoresProtectSafetyCopyAndAllowRecovery|StorageLockContrastTests|ZCodeTests.testProbeDistinguishesUnreadableSignInUsingOnlyTheSuppliedHome|OfficialCLIAccountChecksTests.testZCodeFormatStatusIsCachedUntilAnotherCheck'
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter "$cases")
(cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test)
```

[反向補丁](MacStartupStorageSettings_revert.patch) 僅供獨立副本重現。保留鎖頭取色方法並回傳原本的黃色，讓對比測試可編譯。遇到舊版沒有的登入狀態，測試以同名的原始字串檢查。下列指令需要完整 Git 歷史及前面設定的 `cases`。撤回時七項都應失敗，套回後七項都應通過。

```sh
patch=docs/verification/MacStartupStorageSettings_revert.patch
snapshot=$(git log -1 --diff-filter=A --format=%H -- "$patch")
check=$(mktemp -d)
git archive "$snapshot" -- macos "$patch" | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  git apply --check "$patch" && git apply "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter "$cases")
  git apply -R "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter "$cases")
)
```

## 自審

記憶體狀態轉換由 `ArchiveStore` 負責，手動寫入仍在動作入口檢查。取色集中在 `StudioTheme`。登入格式判斷由背景帳號檢查處理，沿用可注入的家目錄及檢查器。公開列舉 `OfficialCLIStatus` 新增 `unreadableSignIn`，現有使用端都已更新。沒有擴充 `WorkbenchModel` 成員、變更存檔格式或引入新的 UI 相依至 Core。
