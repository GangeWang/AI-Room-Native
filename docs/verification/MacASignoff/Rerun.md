# 924 重驗與交接

本次 PR 的三方驗收以 [e5eda54](https://github.com/GangeWang/AI-Room-Native/commit/e5eda54ac03b7f705470428bd701259555ae620f) 為候選。Claude 自行重驗 #236、#279 後，在對應的 TODO 項目簽名並記錄實際結果。GangeWang 在前兩方完成後執行 [#359](https://github.com/GangeWang/AI-Room-Native/issues/359)。保留未測原因，每位驗證人只記錄自己實際做的事。

## 版本、安裝與隔離

在乾淨的 924 候選提交執行。重建請先核對來源，避免用後續增加驗證文件的提交重算 App 版號。已安裝同版時可直接核對版本及簽章。下列安裝步驟會把現有 App 移到垃圾桶。

```bash
git rev-parse HEAD HEAD:macos
git rev-list --count HEAD
cd macos
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
./Scripts/package-app.sh
./Scripts/install-app.sh
app="/Applications/AI Room Native.app"
codesign --verify --deep --strict "$app"
plutil -extract AIROOMGitCommit raw "$app/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$app/Contents/Info.plist"
for f in AIROOMNative airoom-body airoom-command
do
  lipo -archs "$app/Contents/MacOS/$f"
done
```

預期提交簡碼 `e5eda54`、版號 `924`、三個執行檔皆為 arm64。測試環境與逐項證據見[驗收說明](README.md)。產物不附真實登入、OBS 憑證、原始主檔、模型原文、含個人路徑的日誌、截圖或影片。

使用獨立的合成資料，先核對正式加密檔的 SHA-256，完成後再次比對。每次只啟動一個正式版程序，個別指定測試的 `CFFIXED_USER_HOME`。啟動前先在該環境確認 Foundation 回報的 Application Support 路徑確實位於測試主目錄。測試工具只附加至已確認的安裝路徑和 PID。若正式資料有變化、路徑不符、無法驗證唯一實例或測試視窗未取得焦點，即停止派送。只退出該測試實例，保留原本輸入來源和使用者資料。

## 全量與重點

在 `macos` 執行。以下命令使用獨立測試結果，各次重複執行不加總。

```bash
swift build --build-tests -j 5
swift test --skip-build
bash Scripts/test-headless.sh
focus='StreamOutputCompatibilityTests|DeskEngineTests|DeskReplayTests|ProjectStoresTests|LoungeRoomEngineTests|LiveShowEngineTests|LiveSessionTests|RoomHandoffTests|SmallEngineTests|ArchitectureBudgetTests|WorkbenchStopAllTests|RoundtableEngineTests|InterfaceLanguageTests|ProjectOutputCompatibilityTests|ProjectPresentationTests|LiveOutputCompatibilityTests|DeskPresentationTests|ProjectStorageTests|SuspendedWorkflowTests|ProjectFlowCoordinatorTests|QuotaAndStateTests|ProtectedWriteTests|CommandRoomStoreTests|CommandRoomHubTests|CommandRoomEngineTests|CommandRoomDeliveryTests|CommandWorktreeTests|CommandPresentationTests|RoundtableTests|RoomPresentationTests|CatalogCompatibilityTests|ImageGenerationEngineTests|ScheduleAndReferenceTests|BackupPresentationTests|AutomationEngineTests|SharedStateBridgeTests|RoundtableStoreTests|BackupCenterTests|LaunchSequenceTests|GeneratedImageTests|EditorInteractionTests|DeskInputTests|DraftEditorTests|ChatDraftBookTests|StateRestorerTests|LiveStageDirectorTests|OBSShowDirectorTests|ProjectFlowTests|ProjectFlowExtrasTests|ProjectWorkspaceTests|LiveStagePresentationTests|LiveStageTests|LiveStageSetupTests|VTubeStudioClientTests|NativeVTSTests|CompositionShortcutTests'
swift test --skip-build --filter "$focus"
swift test -c release -j 5 --filter "$focus"
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

從每份日誌擷取完整 XCTest 類別、方法與 passed、skipped、failed，逐一核對[測試表](cases.tsv)。`907` 欄為舊版預設結果，`full`、`headless` 為 924 預設結果，`-` 表示未排入該批。不要把 Swift Testing 額外顯示的零項當成 XCTest 總數。

### 重播與反向檢查

1. 在獨立的候選副本中執行 `swift build --build-tests -j 5` 及 `swift test --skip-build --filter DeskReplayTests`。兩個宿主皆應分別符合[16 列預期](checkpoints.tsv)。
2. 只在該副本更動 `Tests/Fixtures/desk-replay.json` 陣列索引 4 的 `calls`，由字串 `"1"` 改為 `"2"`。執行上一步測試和 `bash Scripts/test-headless.sh`。兩端都應只有 `testRecordedDeskAndRecovery` 在 `Checkpoint 5 normal` 的呼叫次數失敗。
3. 逐位元組還原原始測資並核對摘要，再跑同兩條命令。應分別為 5/5、231/231。其他反向驗證沿用 [#358 的 29 組替換與復原方法](../Composition356/Mouse.md)。

## #236 的分項測試

只在隔離副本的測試目標加入[既有驗收替身](../MacA279/fixtures.md)。完整設定與 907 的[操作表](../MacFinalA/UI.md)、[重跑步驟](../MacFinalA/RERUN.md)一致。使用者既有授權涵蓋合成測資和少量模型額度，不需輸入或公開帳號資訊。真人驗收不需要執行下列自動化批次。

**雙 VTS 測試前**，先確認 VTS 未在使用、兩個連線埠空閒。將可能載入的模型設定（含 `*.vtube.json`）按相對路徑備份在專案與 VTS 目錄以外的私人位置，核對來源及備份 SHA-256。排除授權憑證，勿提交原檔。若無法確認測前副本，先略過下方 VTS 指令。只結束本輪啟動的程序，退出後再比對模型檔，區分儲存時間、次數及實際設定。若有變更先保留差異，取得本人同意後才還原，避免覆蓋其他編輯。

```bash
export QA279_EVIDENCE="$(mktemp -d)"
swift build --build-tests -j 4
swift test --skip-build --filter 'StageAAcceptance|A279FixtureTests'
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'Acceptance279ExecutorTests|AntigravityLiveTests|LiveCLITests|CommandRoomLiveTests|UpdateCheckTests.testTheLiveReleaseRecordParses'
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'CommandCommanderLiveTests|CommandWorktreeSandboxLiveTests'
AIROOM_LIVE_VTS=1 swift test --skip-build --filter NativeVTSLiveTests
```

- 四個執行器各用乾淨的臨時資料夾，唯讀送出 `Synthetic acceptance check. Use no tools. Reply with only <code>.`。Claude、Codex、DeepSeek、Gemini 的代碼依序為 `QUARTZ-3281`、`MINT-3282`、`PEAR-3283`、`CEDAR-3284`。逐項確認回覆去頭尾空白後完全一致。
- 圓桌三模式核對交接呼叫數、終態、存檔及附件。新舊專案檢查兩個語言和四種狀態。VTS 開始前檢查程式和埠皆未在用，透過專案啟動器執行，再比對兩個測試程序及連線埠，測後只退出這兩個實例。
- OBS 依[實錄步驟](../RoomAndLiveSessions.md#obs-實錄與平台驗證)，先確認沒有既有的錄影或推流。只使用獨立 QA 場景集合、設定檔和本機錄影輸出。分別核對 OBS 自己的錄影啟停日誌、設定還原，以及下列影片檢查。

```bash
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json input.mkv
ffmpeg -v error -xerror -nostdin -i input.mkv -map 0 -f null -
shasum -a 256 input.mkv
```

## 安裝版畫面操作

測試先從 924 產生獨立的合成存檔。畫面測試透過 XCUITest 附加至現有的正式版實例，不以測試程式再啟動一份 App。記錄文字輸入前、確認選字後、再次送出後的內容及發言筆數。每個合成帳號只用測試資料，記錄 XCUITest 的輸入來源及還原結果。

1. **三欄雙按**。工位和茶歇室選兩位本機替身，直播用相同替身、純文字與停用 OBS 的測試設定。分別在三個欄位輸入[表列原稿](installed-input.tsv)去掉最後一個「３」的前綴。先清空並比對前綴，拒絕未清空或混入上一輪的草稿。用系統注音，派送 s、u、3，每鍵後等 180 ms。只在欄位取得焦點且顯示預期原稿時按 ⌘Return。約 800 ms 後取樣，應仍為原稿且發言為零。第二次再按，約 1.25 秒後取樣，應清空並有一則完整文字。主持人欄先核對「已插話」提醒，再按「確定」與「停止直播」。以發言區的實際文字和筆數比對，AI 成員的額外發言另算。
2. **原稿重現**。依 [907 問題案例](../MacFinalA/IME.md)分別準備「ｍ３」「ｐ４」「ｐ７」。在相同前綴後派送 s、u、3，每鍵等 130 ms。從最後一次等待結束計時，保存當下快照。依序多等 1,600、3,800、0 ms，確認仍有「先完成選字」且顯示完整原稿後按一次 ⌘Return，80 ms 後開始取樣。觀察欄位從組字變為一般狀態，核對全文和本機替身計數。[逐筆時序](reproduction.tsv)中時間均為毫秒，包含取得快照的等待。第一批在完成 m3 後切換到下一筆的清稿檢查失敗，留下完整的 m3 取樣。之後清稿快捷鍵合成逾時，p4 和 p7 改用獨立的初始草稿分開重開。
3. **四工位**。使用合成空白話題、現有可用帳號，預先放入 `Synthetic local test. Please reply with only <code>. Do not open files or use tools.`。依序使用 Claude 的 LIME9241、Codex 的 MINT9242、DeepSeek 的 PEAR9243、Gemini 的 PLUM9244。核對成員名稱與完整草稿後只按一次傳送。逐一讀回對應的回覆值、字元長度、尾端位元組及空白草稿，退出重開，再讀一次。若完全相等的查詢沒有命中，先核對原值和筆數，不自動重送。
4. **備份、拒絕、取消及重試**。另外用一個乾淨的測試主目錄，第一個工位草稿為 `seed924`。於設定與連接的資料與備份頁按「立即備份」，保存加密備份雜湊，正常退出。確認只在該測試目錄保留原合成檔，再以 24 bytes 的 `SYNTHETIC-UNREADABLE-279` 取代合成主檔。重開、確認停止寫入，再選手動備份預覽。將還原按鈕捲入可視區，按「恢復這份備份…」及「先備份目前資料，再恢復」，在不可驗證警告選「取消」。輸入 `draft924` 並確認組字，等 1.6 秒，核對暫存提示、發言與主檔。不應把清單第一筆視為原手動備份。預覽不可讀副本後，選回來源和大小正確的手動備份，重新預覽及確認。僅在上述隔離檔案內選「繼續覆蓋目前資料」。應恢復 `seed924`。退出重開後再核對原稿、備份摘要、兩份 24 bytes 的安全副本及正式主檔雜湊。
5. **OBS 正式版**。先以觀察端選用測試用設定檔及場景集合，再以錄影輸出、停用 VTS 與語音、兩位替身、主題 QA236 的合成資料開啟安裝版。只在該設定按「開始直播」，確認切換到節目場景、畫面及字幕更新、OBS 正在錄影。約八秒後按「停止直播」，等待 OFF AIR 和 OBS 停止，核對錄影起停各一次、無推流、原設定還原並退出。在另一份同源副本呼叫兩次中止，再檢查各工作取消次數。

完整原始驗收保留於 [MacFinalA](../MacFinalA/README.md)。其他人複驗時請自行記錄成功與失敗，包括未跑項目和原因。合成測試結果不代替真人驗收。
