# 以隔離副本重播

在含 Git 歷史與相同鎖版套件快取的測試副本執行。針對 SwiftPM，以下一般指令可共用。先關閉真實 CLI 和 VTS 測試旗標，工作目錄為專案根目錄。不要以個人檔案、正式房間或既有備份當作輸入。

```sh
swift test list -j 4
swift test --skip-build -j 4
swift test --package-path core/Packages/AIROOMFiles -j 4
swift test --package-path core/Packages/AIROOMCrypto -j 4
swift test --skip-build --filter 'ProjectInterruptedConflictTests|ProjectChoiceOverlapTests|TaskArchiveRetryTests|ProjectRetainedBackupTests|ProjectDeletionNoticeTests|ProjectLimitPromptTests|ProjectDeletionConfirmationTests|RoundLimitConfirmationTests'
python3 core/Scripts/check-core-graph.py
swift build -c release --target AIROOMCore -j 4
```

實測 Mac 為 macOS 27.3、Apple Silicon、Swift 6.4，Linux 為 Nyarch Linux x86_64、Swift 6.4.3。兩者主測試先編譯列舉再執行，分別用 6 和 5 個工作。用套件鎖檔與來源 SHA-256 核對前後內容。額外在兩平台執行 `core/Scripts/` 下的 `test-workspace.sh`、`test-material.sh`、`test-execution.sh`、`test-media.sh` 和無畫面重播。Mac 跑原版 `test-headless.sh`，另跑 `macos/Scripts/test-companions.sh`、`bash core/Scripts/test-swiftpm-consumers.sh` 的預設及 release 模式，以及 `swift build -c release --product AIROOMNative`。Linux 的隔離重播保留測試與斷言，將結尾檢查 macOS 測試包的部分換成 `readelf -d` 檢查 ELF 及 `swift test --skip-build`。另檢查實際匯入模組，確認沒有引入 Apple 介面。

Windows 11 x64 26300、NTFS、Swift 6.4.4、.NET SDK 10.0.405。工作區和 TEMP 分居兩卷。先核對主機的實體核心配對，整個程序樹放入同一組四個實體核心。此機的邏輯處理器 0–7 對應四核，遮罩 255。其他主機需另驗拓撲。設 `DOTNET_PROCESSOR_COUNT=4`，Swift 用 `-j 4`，.NET 用 `-maxcpucount:4 -p:UseSharedCompilation=false -nodeReuse:false`。所有 Windows 重播與反向均受相同上限約束。

在已設好上述限制的程序執行 `windows/Scripts/test_windows.py --base 62ccc07c --scratch <短建置目錄> --logs <空紀錄目錄> --offline`。本次外層包裝另將腳本內的建置平行度限制至四，並對 Windows 展開測試清單的指令長度分組。取出 WindowsFileTreeTests 和指揮室工作者測試，其餘依類別分組，每批估計展開長度不超過 20,000，逐組核對列舉和結果，確認不重複、沒有漏跑。用戶端另傳入本輪編好的 `AIROOM_HOST_EXE`。舊 .NET 套件的離線測試排除 `ZCodeAppServerLiveTests`、`ProjectFlowLiveTests`、`RoundtableLiveTests`，這三組需外部帳號，未列為通過。

## 舊檔、程序中斷與 Mac 介面

1. Mac 在專案根目錄執行 `python3 -B docs/verification/ProjectConflictRecovery/replay_conflict_071.py`。保留 15 GiB 可用空間，Git 須能讀取 `db8abea0`。實作時未提交的檔案用同腳本的 `--worktree` 選項。每種選擇各有三個中斷位置、兩種日誌，核對 [legacy.tsv](legacy.tsv) 所列版本、送出次數、備份數和最後驗收內容。
2. **只在臨時副本**複製本目錄的 `ArchiveRestartProbe.swift` 到 `core/Tests/AIROOMCoreTests/`，執行 `swift build --build-tests -j 4`。用 `swift build --show-bin-path` 取得產物目錄。準備一個新建、空白且私有的目錄，將絕對路徑設為 `ROOM_RESTART_HOME`。只執行 `AIROOMCoreTests.ArchiveRestartProbe/testProcessExitAndResume`。Mac 用 `xcrun xctest -XCTest <案例> <產物目錄>/AIROOMCoreTests.xctest`，Linux、Windows 分別用目錄內的 `AIROOMCoreTests-test-runner` 或 `AIROOMCoreTests-test-runner.exe`，以案例名稱為第一個參數。Windows 需將對應版本的 Swift、XCTest 和 Testing 執行環境加入這個程序的 PATH。
3. 同一目錄分三次啟動新程序，`ROOM_RESTART_STEP` 依序為 `make`、`retry`、`finish`。前兩次故意在完成前退出 83，最後一次正常退出 0。每次核對 `round-recovery` 只有一個相同子目錄、兩個內容檔的檔案識別碼不變，只有第三次有 `complete`。原始檔 A、草稿 B 及兩份備份內容分別核對。完成後移出測試探針，不能把它當成一般套件測試。
4. Mac 另用臨時副本，把 `ui531/` 的兩個 Swift 檔、`ProjectResumeWindowCheck.swift` 和鄰近 `ProjectLimitRecovery/RoundConfirmationReplay.swift` 放入 `macos/Tests/AIROOMNativeTests/`。把 `ProjectLimitRecovery/Boundary2B.swift` 及 `ProjectLimitRecovery/first-review/ProjectCapacityReplay.swift` 放入 `core/Tests/AIROOMCoreTests/`。執行 `swift test -j 3 --filter 'Boundary2B|ProjectCapacityReplay|RoundConfirmationReplay|ProjectResumeWindowCheck|ConflictButtonReplay|ProtectedPanelReplay'`，確認六個案例都有完成。實測視窗按鈕、保護狀態、取消、連續兩次續做與補充，以及容量邊界。

## 反向驗證與錄影

- 由 [reverse.tsv](reverse.tsv) 的檔案、原保護、變體欄取出一列。換行顯示為 `\n`。在隔離副本只替換該處，以方法欄篩選重跑。Swift 測試傳入 `--filter 類別/方法`，用戶端測試傳入 `--filter FullyQualifiedName~方法`。應先確認原版有執行且通過，再確認變體因指定斷言失敗，最後還原逐位元組比對並重跑。不能把編譯失敗或沒有執行案例算成命中。
- 實測共用 Swift 驗證在隔離來源中建置可切換的變體，控制組不開變體，再以新程序每次只開一個、關閉後重跑，最後復原原檔重編整組。介面則按項改檔、還原及重編。開關、故障注入及測試資料均未加入產品。
- OBS 使用隔離場景與合成畫面，確認未直播、未錄影，再由 AI Room 開始本機錄影，切換畫面、回讀字幕、播放 800 毫秒 997 Hz 的測試訊號，連續送出兩次停止並核對只取消一次。用 ffprobe 核對音軌與影像，FFmpeg 解碼 48 kHz 單聲道，以 20 毫秒區塊量有效音訊、正向零交越頻差小於 4 Hz，至少 120 幀且逾七成畫面有亮度。最後還原原設定逐檔比對。對照 [obs.tsv](obs.tsv) 的影片雜湊與量測，不附含本機狀態的原始紀錄。
