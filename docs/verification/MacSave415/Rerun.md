# 重跑 #414 複審後的修正

最終產品為 [0dbd4c5](https://github.com/GangeWang/AI-Room-Native/commit/0dbd4c5c37b3b68831ef13c173de0b9f9faf436d)（0.6.0，1032）。要對照連續提醒的問題，使用 [1d70662](https://github.com/GangeWang/AI-Room-Native/commit/1d706625b3a1ff6ec049cc4aff463d29aff305ae)（1031）。[第一筆](https://github.com/GangeWang/AI-Room-Native/commit/0568721c6558224501c4006a1678c162721a35d0) 處理寫入失敗，後兩筆只動 Mac 畫面與原生測試。固定產品提交重跑，測試範本和紀錄則取自包含本文的提交。

## Mac

乾淨且有完整歷史的工作樹，在 `macos` 執行。保留各組的退出碼和完整 XCTest 報告。全量不開啟真實服務。

```bash
set -eu
umask 077
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 5
bash Scripts/test-headless.sh
results="$(mktemp -d /private/tmp/airoom-cases.XXXXXXXX)"
swift test list --skip-build > "$results/cases.txt"
bash Scripts/check-replay-cases.sh "$results/cases.txt" AIROOMCoreTests
swift test -j 5 --filter 'WorkbenchEnvironmentTests|DeskInputTests|CompositionShortcutTests'
swift test --skip-build --filter "$(cat ../docs/verification/MacAcceptance307/test-filter.txt)"
swift test --skip-build --filter 'ZCodeTests|ZCodeResumeTests'
swift test -j 5 -c release --filter 'WorkbenchEnvironmentTests|QuitConfirmationTests|ChatDraftBookTests|DeliveryReplayTests|DeskReplayTests|HeadlessDeskHostTests|StateRestorerTests|WorkstationHostTests'
for package in AIROOMCrypto AIROOMFiles; do
  swift test --package-path "Packages/$package" -j 4
done
for suite in execution media workspace material companions swiftpm-consumers; do
  bash "Scripts/test-$suite.sh"
done
bash Scripts/test-swiftpm-consumers.sh release
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
./Scripts/package-app.sh
python3 ../docs/verification/Execution285/companions.py debug release
git diff --exit-code -- Package.resolved
```

## 非 Apple 主機

先確認主機、磁碟格式、Swift 版本和工作目錄。在各自主機建立全新空白目錄。依 [#410 的傳輸範圍與驗證環境](../AccountProbes407/README.md) 帶入 macos 套件、鎖檔、Scripts、Packages、共用 Sources 和非 Mac 測試。排除編譯產物、Apple 專用目標和原生 UI 測試。先在 Mac 的獨立副本用下列命令產生四份給 Windows 的測試套件，再一併傳送。這次兩台使用同一包 451 個來源輸入，以 tar 的 SHA-256 核對。另逐檔比對最終提交的共用程式與測試。

```bash
for s in material workspace execution media; do
  bash "Scripts/test-$s.sh" --stage "Scripts/isolated-$s"
done
```

Linux 在登入 shell 執行。

```bash
set -eu
swift test -j 5
swift test list --skip-build > list.log
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift test --skip-build --filter 'WorkstationHostTests|ChatDraftBookTests|HeadlessDeskHostTests|DeskReplayTests|DeliveryReplayTests'
python3 Scripts/check-core-graph.py
swift build -j 5 -c release --target AIROOMCore
for p in AIROOMFiles AIROOMCrypto; do swift test --package-path "Packages/$p" -j 5; done
for s in material workspace execution media; do bash "Scripts/test-$s.sh"; done
```

Windows 在 NTFS 用 PowerShell。每組各自保留輸出與 `$LASTEXITCODE`，全量的既有失敗和定向驗證分開判讀。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test list --skip-build
swift test --skip-build --filter "WorkstationHostTests|ChatDraftBookTests|HeadlessDeskHostTests|DeskReplayTests|DeliveryReplayTests"
foreach ($p in 'AIROOMFiles','AIROOMCrypto') {
    swift test --package-path "Packages/$p" -j 5
}
foreach ($s in 'material','workspace','execution','media') {
    swift test --package-path "Scripts/isolated-$s" -j 6
}
swift run --package-path Scripts/isolated-material MaterialLockCheck
```

## 反向驗證

依 [reverse.tsv](reverse.tsv) 一次只改一處。每個平台保留正常、刻意改壞及還原三組輸出。表中 `Core/` 對應 `Sources/AIROOMCore/`，`Native/` 對應 `Sources/AIROOMNative/`。片段的換行顯示為空白。Mac 單案把測試類別和方法之間的點改成斜線，以 `swift test -j 4 --filter '類別/方法'` 重建並確認失敗測試名稱。還原後執行 `swift test -j 4 --filter 'WorkbenchEnvironmentTests|WorkstationHostTests|ChatDraftBookTests|QuitConfirmationTests'`。

Windows、Linux 分開核對 ArchiveState.swift 和 WorkstationHost.swift 的檔案摘要。每次傳輸後先 `swift package clean`，再用 `swift test -j 8 --filter "類別.方法"`（Linux 用 5），還原後的篩選是 `WorkstationHostTests|ChatDraftBookTests`。即使 SwiftPM 退出碼是 0，也要確認實際命中數。第一次只用增量建置的遠端結果不採用。

## 1031、1032 正式路徑實測

沿用 [#307 安裝與隔離方式](../MacAcceptance307/Rerun.md) 和 [#413 退出矩陣](../MacQuit413/Rerun.md)，把候選提交換成本頁版本。每次只啟動一份 `/Applications/AI Room Native.app`。確認 PID、執行檔、焦點和隔離路徑。驗證程序只設定 `CFFIXED_USER_HOME`，不改正式家目錄。先核對正式資料摘要，再操作。

1. 使用 `qa-recovery` 的合成工位 `seed307`。以 ⌘→ 及 Delete 變成 `seed30`，等超過 800 毫秒，正常退出再重開。核對讀回文字，保存測試主檔摘要。
2. **僅限剛建立的測試目錄。** 將隔離家目錄下的 `Library/Application Support/AIROOMNative` 解析為實際路徑，確認每層都在指定的 `/private/tmp/airoom-acceptance-ui.*` 裡，主檔不是連結。以 `O_DIRECTORY | O_NOFOLLOW` 開目錄，核對 inode 與擁有者，記下原模式。用 `fchmod` 暫時設為 `0500` 並確認無法寫入。在 `finally` 中透過同一個描述符回復原模式，不對任何真實家目錄、上層目錄或檔案套用權限變更。
3. 同一輸入框再刪一字成 `seed3`，出現寫入失敗提醒時直接按一次 Return。確認提醒消失，未存提示和草稿仍在。分別用 ASCII ⌘Q 和選單 Quit，核對「上次儲存失敗」警告，按 Esc 取消。
4. 再刪一字成 `seed`，這次提醒開著就測兩種退出，取消後再用 Esc 關閉提醒。舊檔摘要仍須相同。回復目錄權限，再刪一字成 `see`。等候寫回，確認未存提示解除。退出、重開，讀到 `see`。
5. 另開一份全新隔離資料重做步驟 1、2。刪成 `seed3` 後選單退出，僅在確認所屬測試程序與警告文字後選「結束」。恢復原模式，核對磁碟內容未變，重新啟動應讀到 `seed30`。
6. 以可控草稿時鐘驗兩位成員在 800 毫秒內結束、最新附件和寫入失敗。原生視窗以 `NSTextView.setMarkedText` 設定「ㄅ」，觸發提醒，插入「北」取代選字，再檢查提示和文字。數字鍵盤與 ⌘Return 另由 CompositionShortcutTests 驗證。使用者實體鍵盤與自動送鍵分開記錄。
7. 按 #307 的流程另跑四個 Core 與正式工位、手動備份、24 bytes 不可讀檔、恢復與雙重取消。兩次既有 QA 場景由 AI Room 操作 OBS 啟停，只使用一次性密碼。每輪比對原始設定摘要和排序後 JSON，用 ffprobe 檢查軌道、ffmpeg 全片解碼。確認錄影已停、沒有推流，再退出 OBS。請勿上傳原始日誌與設定。

## 系統注音與第二則提醒

在新建的合成工位完成前述步驟 1、2。確認輸入來源是系統注音，工位的 CLI 指向 #307 替身，逐次核對事件檔和原隔離主檔。每次從本次草稿尾端接續，查看 [ime.tsv](ime.tsv) 的長度和換行數。每一筆都用獨立的 XCUITest，退出和重開另外驗。

1. 在輸入框按 ⌘→，用 XCUITest `app.typeText("draft414")`，等 1.6 秒。鍵盤配置會影響實際文字。確認出現「先完成選字」，畫面尚無 `workbench.notice.dismiss`。不可寫的案例此時應已有「有未儲存的修改」。條件不符就停止，不要送出。
2. 用 `app.typeKey(.enter, modifierFlags: [])` 模擬數字鍵盤 Enter。等兩秒，讓換行後的新一次寫入也完成。核對選字結束、出現儲存失敗提醒。按一次 `.return`，等 1.6 秒，提醒須消失，警告仍在。另一筆改用 `.escape` 關閉。1031 兩筆無法關閉，1032 均成功。滑鼠點確定是對照，不可拿來補算鍵盤成功。
3. 回復可寫後再組字並按數字鍵盤 Enter。確認只多一個 LF、沒有失敗提醒。再次進入不可寫狀態，三次分別用 `.escape`、`.return` 和 `.return` 加 `.command` 結束選字，各按一次 Return 關閉提醒。核對文字與換行，確認沒有任何替身被呼叫。每輪離開時還原權限與輸入來源。
4. 不用測試目錄權限也能抓第二則提醒問題。在 1032 隔離副本只移除 `WorkbenchNotice` 的 `.id(message)`，跑 `swift test --filter WorkbenchEnvironmentTests/testReplacementNoticeRespondsToReturnAndEscape`。即使第一個事件已被處理，第二則提醒仍不會消失。還原同一行後重跑，兩種關閉方式都要通過。

## OBS 設定比對

先確認 OBS 與 AI Room 都未開啟，記錄目前設定檔和場景集合，專用測試位置須只有本人能讀。**開始前另存原檔**，單有摘要無法還原或逐欄比對。本次 1032 取 `user.ini`、`global.ini`、`plugin_config/obs-websocket/config.json`、`basic` 下的 JSON 與 INI，共 12 份。不要帶出密碼、路徑和個人場景內容。每輪從全新合成資料啟動，使用 #307 的 OBS 步驟。

結束後比對各檔 SHA-256，JSON 逐一用 `jq -S .` 正規化再比，INI 只記錄差異鍵名。若基準與現有檔案不符，先確認差異，保留原始結果。不要直接覆蓋使用中的設定。錄影驗證以 `ffprobe -v error -show_streams -show_format` 和 `ffmpeg -v error -xerror -nostdin -i "$movie" -map 0 -f null -` 為準。
