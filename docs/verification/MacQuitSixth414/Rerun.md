# 1043 重跑指引

在有圖形登入的 Mac 上，準備保留 Git 歷史的獨立工作樹，分別檢出 A 段 `06b37de`、五審前 `75cf5de` 與 `d2412a6`。以下以各版的 `macos` 為工作目錄。A 段定向條件取自 [Mac 簽核指引](../MacASignoff/Rerun.md) 的 `focus` 變數。新建一份另供反向測試的副本，正式工作樹保持乾淨。

## 五審的兩個案例

在 75cf5de 的專用副本只加測試。以下第一個測試命令預期失敗。確認兩個案例都實際進入失敗斷言，未發生建置或前置條件錯誤。

```bash
git -C .. diff 75cf5de d2412a6 -- macos/Tests/AIROOMNativeTests/WorkbenchEnvironmentTests.swift | git -C .. apply
swift test -j 5 --filter 'testReturningFocusDoesNotResaveTheMouthParameter|testFocusingTheMouthParameterDoesNotWriteOrReportFailure'
```

切換到乾淨的 1043 副本。先跑上方同一個篩選，再執行下面三組，依次應為 56、4、16 項通過。其餘欄位、C6、N1 和 N7 的準備步驟見 [1041 重跑方式](../MacQuitFifth414/Rerun.md)。

```bash
swift test -j 5 --filter 'WorkbenchEnvironmentTests|WorkstationHostTests|ChatDraftBookTests|QuitConfirmationTests'
swift test --skip-build --filter 'testClosingNoticeRestores|testFailedSaveWarnsUntilARealRetrySucceeds|testHeadlessQuitSeesFailureDuringFlushAndCanRetry'
swift test --skip-build --filter 'testReturningFocusDoesNotResave|testFocusWithoutAnEdit|testFocusingTheMouthParameter|testClosingNoticeRestores|testEditedTextKeeps|WorkbenchSettingsTests'
```

純聚焦案先讀取合成主檔，點進 `MouthOpen` 再比較檔案內容。接著把**該測試的暫存主檔**換成同名目錄，切回輸入框，檢查失敗旗標、提醒及欄位編輯器。重取焦點案使用 `abcde`、x、y 和兩次提醒，檢查每次內容及游標。舊版各有四筆及兩筆斷言失敗。

## 全量與平台

先在 06b37de 跑 `swift test -j 4` 和 `bash Scripts/test-headless.sh`。接著在 1043 跑整段。列表按模組及方法核對，[cases.tsv](cases.tsv) 將五個同名案例分開列出。跨平台依 [#306 環境](../BReview306/Rerun.md) 和 [1041 平台命令](../MacQuitFifth414/Rerun.md) 執行，產品改用 1043。

```bash
set -euo pipefail
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5
bash Scripts/test-headless.sh
swift test list --skip-build > "$TMPDIR/airoom-1043-cases.txt"
bash Scripts/check-replay-cases.sh "$TMPDIR/airoom-1043-cases.txt" AIROOMCoreTests
test "$(grep -c 'AIROOMCoreTests\.WorkstationHostTests/' "$TMPDIR/airoom-1043-cases.txt")" -eq 16
python3 Scripts/check-core-graph.py
swift test --skip-build --filter "$(cat ../docs/verification/MacAcceptance307/test-filter.txt)"
swift test --skip-build --filter 'ZCodeTests|ZCodeResumeTests'
swift test --skip-build --filter 'WorkbenchEnvironmentTests|DeskInputTests|CompositionShortcutTests'
swift test -j 5 -c release --filter 'WorkbenchEnvironmentTests|QuitConfirmationTests|ChatDraftBookTests|DeliveryReplayTests|DeskReplayTests|HeadlessDeskHostTests|StateRestorerTests|WorkstationHostTests'
focus="$(grep "^focus='" ../docs/verification/MacASignoff/Rerun.md | cut -d"'" -f2)"
test -n "$focus"
swift test --skip-build --filter "$focus"
swift test -j 5 -c release --filter "$focus"
python3 ../docs/verification/Execution285/companions.py debug release
for p in AIROOMFiles AIROOMCrypto; do swift test --package-path "Packages/$p" -j 4; done
for p in material workspace execution media companions; do bash "Scripts/test-$p.sh"; done
for c in debug release; do bash Scripts/test-swiftpm-consumers.sh "$c"; done
git diff --exit-code -- Package.resolved
```

Windows 和 Linux 各在隔離的原生暫存路徑解開共用套件、測試及腳本。排除 Mac 原生和 Apple 專用目標，保留鎖定檔。預先以 `bash Scripts/test-material.sh --stage Scripts/isolated-material` 產生獨立套件，workspace、execution、media 同樣處理。用 1043 再產生一次測試包，比對實際傳輸的兩份 452 筆清單及雜湊。遠端執行下列命令。Windows 在 NTFS 使用 `-j 8`，指定 `AIROOM_TEST_FILESYSTEM` 為 NTFS、`AIROOM_TEST_GIT` 為 git.exe 路徑。全量結束要保存失敗碼，另跑後續定向案例。

```bash
swift test -j 5
swift test list --skip-build
swift test --skip-build --filter "WorkstationHostTests|ChatDraftBookTests|HeadlessDeskHostTests|DeskReplayTests|DeliveryReplayTests"
swift test --package-path Packages/AIROOMFiles -j 5
swift test --package-path Packages/AIROOMCrypto -j 5
```

Windows 四個獨立套件各用 `swift test --package-path Scripts/isolated-material -j 6` 替換名稱，再執行 `swift run --package-path Scripts/isolated-material MaterialLockCheck`。Linux 執行四支套件腳本、相依檢查、Release Core 及 [workflow 的 12 步](../../../.github/workflows/core-linux.yml)。[不變量表](Invariants.md) 依測試名稱對回各台實際結果。

## 每次只改一項

表中換行攤平，依檔案和原始片段確認唯一位置。編譯失敗、零案例、命中其他測試或環境錯誤均不能列入。每次先保留位元組，改動後確認預期測試與失敗原因，再以原內容還原，重跑、核對來源。Windows 和 Linux 每次變更與還原後先執行 `swift package clean`。

1. [退出表](reverse.tsv) 中 Native、Core 分別是 `Sources/AIROOMNative`、`Sources/AIROOMCore`，`(remove)` 表示移除。Mac 使用 `swift test -j 4 --filter '類別/方法'`，還原後跑上面的 56 項。遠端使用平台平行度和 `--filter "WorkstationHostTests.方法"`，還原後以 `WorkstationHostTests|ChatDraftBookTests` 核對 20 項。
2. [B 段表](series-reverse.tsv) Mac 各跑指定案例，套件案例附上 `--package-path Packages/套件名`。每次還原後重跑同一案。整批前後以 `DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|ArchitectureBudgetTests` 核對 41 項。遠端重跑 M29、M30，還原後以 `DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|MemberRosterTests.testStateFromBeforeTheSplitStillReads` 核對 32 項。
3. [探測表](probe-reverse.tsv) 採 [#410 準備步驟](../AccountProbes407/README.md)，同樣逐項確認失敗及還原。整批前後以 `AccountProbeTests|AntigravityTests|CLIPlatformTests|WorkstationHostTests|OfficialCLIAccountChecksTests|ArchitectureBudgetTests|ExecutionAdapterTests` 核對 73 項。
4. 將每台的測試清單複製到 Mac，各次僅移除[表列的一個名稱](replay-gate.tsv)，用 `bash Scripts/check-replay-cases.sh 清單路徑 AIROOMCoreTests` 驗證能擋下，並以原清單重跑。此項只改清單。

## 正式安裝位置和實際按鍵

以 Xcode 27.0 的 macOS SDK 執行 `./Scripts/package-app.sh`。核對簽章、arm64 的三個執行檔和版本。保存原安裝版、檔案摘要及輸入法。把 1043 暫放在 /Applications。按 [#307 的 XCUITest 範本及隔離資料步驟](../MacAcceptance307/Rerun.md) 與 [1041 的 76 次流程](../MacQuitFifth414/Rerun.md) 執行。所有寫入失敗只在專用的暫存家目錄製造，先確認程序、視窗、目錄身分與正式主檔摘要。目錄切換 0500 前記下身分，測試中斷也要恢復 0700。執行 XCUITest 若遇本機認證，須由機主在 Mac 上確認。不要記錄密碼。

- **嘴型五步**　進入直播間 VTS 設定，選初始值為 `MouthOpen` 的欄位。記錄測試主檔摘要與時間，0700 下聚焦、移開，不得改檔。改成 0500 再點回 Mouth 右側，確認無提醒。連續打 x、y、z，每次先等儲存失敗，分別用 Return、Esc 和滑鼠關閉，核對在同一欄位且沒有重跳。恢復 0700 後 ⌘Q，重開核對完整值。保存的五步名稱為 mouth-stage、mouth-focus、mouth-keys、mouth-exit、mouth-read。
- **舊檔與移轉**　在另一份具有歷史的 165a2b7 執行相同打包命令。核對 941 和 1043 都由同一團隊簽署。只在隔離家目錄第一次啟動時提供合成舊格式 `seed307`。由 941 正常開檔面板加入 `sample941.txt`，內容為 `Offline synthetic fixture. AI Room 941 to 1043.` 加一個 LF。結束，檢查主檔為加密格式、附件已封存。用 1043 開相同目錄，確認文字與附件，追加 b，結束再開。記錄是否另需授權，對照主檔、附件摘要與識別。
- **匯出與匯入**　用一次性密碼匯出至獨立位置。儲存面板可能是獨立視窗，用實際產出的檔案核對。以 `PortableExportCodec.open` 搭配 `AppleExportCryptography` 在私有測試中核對 48 位元組。另準備無附件且文字為 `seed307` 的新目錄，預覽時讀取完整值，在視窗內按「先備份目前資料，再匯入」，避免選到同名 Touch Bar 按鈕。重開確認 `seed307b`、附件、先前狀態的備份和加密主檔。匯入後附件密文可變，識別與內容須一致。
- **OBS**　依 [本機錄影步驟](../MacQuitReview414/Rerun.md) 做兩輪。確認 OBS 無既有錄影或推流，備份 QA 設定，每輪用獨立的合成目錄和一次性連線密碼。從 AI Room 開始及結束錄影，觀察字幕與 OBS 日誌，逐輪核對啟停次數、場景、音訊和影像，結束後比對並還原設定。只還原已確認由測試改動且沒有後續編輯的檔案。

```bash
ffprobe -v error -show_streams -show_format -of json "$MOVIE"
ffmpeg -v error -xerror -i "$MOVIE" -map 0:v -map 0:a -f null -
shasum -a 256 "$MOVIE"
```

## A 段加驗

參照 [A 段簽核](../MacASignoff/Rerun.md)，只在獨立副本放入 [MacA279 的測試範本](../MacA279/fixtures.md)。工作台改讀 `model.lifecycle.host.isLoaded` 和 `model.archiveStore.storage`，畫面注入改用 `element.workbenchEnvironment(model)`，測試視窗設為透明。語音範本引入 `AIROOMAppleStage`。把畫面證據輸出到獨立私有目錄。實際 CLI 需要已授權的測試帳號，只傳送合成輸入。啟用旗標前先指定篩選，尤其不要整套啟用真實服務。

```bash
QA279_EVIDENCE="$EVIDENCE" swift test -j 5 --filter 'StageAAcceptance|A279FixtureTests'
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'AntigravityLiveTests|LiveCLITests|CommandRoomLiveTests|UpdateCheckTests.testTheLiveReleaseRecordParses'
AIROOM_LIVE_CLI=1 swift test --skip-build --filter 'CommandCommanderLiveTests|CommandWorktreeSandboxLiveTests'
```

雙 VTS 需要額外開兩個視窗。先確認機主同意、沒有現用 VTS、8001 與 8002 均空閒。先在私有位置複製 Live2DModels，按相對路徑逐檔核對摘要。執行 `AIROOM_LIVE_VTS=1 swift test --skip-build --filter NativeVTSLiveTests`，同步記錄兩埠的監聽程序與出現順序。只退出這次新啟動的程序，確認兩埠關閉。對變動的設定做逐欄比對，保存前後副本。在另一個空目錄試還原並核對所有原始摘要，不要直接覆蓋使用中的模型。

最後檢查原版 App、正式主檔、測試目錄權限、輸入來源及 OBS 設定。測試清單和實際限制見[本輪報告](README.md)。
