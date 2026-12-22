# #419 複審修正與驗證（1050）

Codex，2026-12-22，台灣時間。從 [079bfab](https://github.com/GangeWang/AI-Room-Native/commit/079bfabe0d70d6db28b4f1169c109a669a49656d) 接續 [Claude 的補修](README.md#驗收後補修)。受測程式為 [95e8fb4](https://github.com/GangeWang/AI-Room-Native/commit/95e8fb4ab338fa6b214e78308e59a9465af24266)，`macos` tree 為 `0ad138fcdf0f03ba7700eb20f9ea73077c2b1675`。以下是本輪 Codex 親自執行的結果。#307、#308 仍待合併後用同版進行，#372 另待覆核。

## 問題、修正與邊界

- **#417 開場**。使用者已在錄影，模型 40 ms 回覆、音源列舉延遲 120 ms。079bfab 連續三次觀察到語音與字幕先送出，然後才刷新音源及清空字幕。舊版 1bc393e 在這個情境會略過刷新，原本有收不到聲音的問題。1050 在一般對話與 AI 骨架共用的啟動路徑等待 OBS 初始化完成或回報錯誤，再進入發言流程。以相同的立即和 120 ms 模擬回覆重測，皆為刷新、初始化聊天室、切場景、語音與字幕。開場中已收到的主持人留言也保留。自動測試用暫停回覆取代固定毫秒數，確認按停止能解除等待，而且不會開始發言。OBS 本身仍會追蹤未完成的輸出，避免漏掉後續的停止動作。
- **#417 讀取失敗**。先前 `GetInputSettings` 逾時會直接跳過且沒有警告。現在逾時或其他拒絕會顯示可能無聲的提醒，並保留錯誤原因。只有確認選用來源不存在才略過這類查詢錯誤。以 [obs-websocket 協定的 ResourceNotFound](https://github.com/obsproject/obs-websocket/blob/master/docs/generated/protocol.json) 狀態碼 600 判定，不依賴伺服器的語言。不同目標、桌面擷取及其他來源仍不重設。
- **#418 跨日退出**。以合成資料和測試保護器建立存檔，再將該測試檔換成同名資料夾模擬寫入失敗。把退出啟用及確認回呼注入隔日日期。修前會替換舊提示並消耗每日開場。1050 在退出確認期間略過工作台啟用流程，測有舊提示和無提示都能保留原狀。取消後恢復可寫，正常再次啟用會把隔日日期寫入並解除失敗狀態。沒有修改系統時間。
- **#384 GIF**。用 `chart.png` 製作三幀 GIF。審查副本中的完整圖 1,075 位元組。切在第二、三幀的圖形控制擴充區塊之後，分別留下 1,034、1,058 位元組，ImageIO 只能看到一、兩幀。修前兩份都經 ZCodeTurnInput 放行，修後均拒絕。另驗證接上結尾、註解再接結尾都不能冒充下一幀。完整圖、最後一幀完整而只缺尾碼的圖仍接受。沒有宣稱能辨識所有壓縮資料損壞，截在完整幀邊界且沒有後續圖形線索仍無從判斷原幀數。
- **#411 家目錄**。設定讀取與子程序使用共用的路徑檢查。以空字串、相對路徑、父目錄、未展開的 `~/override` 和空白測試，均退回指定的備援值，子程序沒有收到 CODEX_HOME。另驗證絕對 HOME 及生圖收件。Windows 的個人目錄仍採 USERPROFILE，這輪未接入 Windows UI。

## 三平台與 SOLID 複查

[1,505 個不同名稱的逐案結果](cases1050.tsv)中，橫線代表未列入該目標。焦點測試為重複執行，不再加到全量。Mac 使用 XCTest 的每個 Test Case 結案事件，含 Core 與 Native。

| 環境 | 通過 | 失敗 | 跳過 | 相較 1048 增加的通過數 |
|---|---:|---:|---:|---:|
| macOS 27.3 arm64，Xcode 27.0，Apple Swift 6.4 | 1,484 | 0 | 17 | 10 |
| Mac 獨立無畫面 | 375 | 0 | 0 | 1 |
| Linux x86_64，Swift 6.4.3 | 1,022 | 0 | 9 | 8 |
| Windows x64 NTFS，Swift 6.4.3 | 865 | 75 | 76 | 8 |

1048 以 Claude 公開的統計數為對照。逐案比對則用 [1046 清單](cases.tsv)，兩版共同收錄者結果全部相符。1046 的一個 OBS 測試已由 Claude 拆成兩個。Windows 全量退出碼為 1，既有失敗分屬 #386（66）、#387（1）、#388（6）、#389（2）。首輪 SSH 在回傳時中斷，取回完整日誌後，用同一份原始碼重新執行，兩次 1,016 項結果逐名一致。兩台遠端均在獨立目錄執行，353 份傳輸檔案逐一對回本機摘要，完成後移除該輪遠端測試目錄。

- 三端各有 9 個需額外啟用的 CLI 或連外案例。Mac 另外跳過 3 個指揮與工作室、4 個 ZCode、1 個雙 VTS 案例。Windows 另外跳過 67 個固定 Unix Git 路徑檢查。沒有用真實帳號生圖、測 ZCode 訂閱、Windows C# 畫面或 ReFS。
- Linux release Core、Mac 與 Linux 相依圖和重播清單均通過。SwiftPM 外部產品、獨立目標、Apple 儲存及雙語 129 鍵在 debug 和 release 都通過。Package.resolved 未變。
- 16 個修改過的 Swift 檔案皆在專案限制內，架構測試通過。Core 維持無 UI 相依。開場等待透過 LiveBroadcasting 提供，原本同步的宿主有預設實作，非同步宿主需要實作等待。新增 OBSError.inputNotFound，外部若完整列舉 OBSError 分支，須補這一例。呈現警告和退出確認狀態留在 Mac 端。未增加 WorkbenchModel 成員或變更存檔格式。
- CI 和其他人的複驗不計入上述數字。本輪未推流，沒有進行 B 段總驗收。

### 重跑

在受測 commit 的 `macos/` 執行。各項分開保留輸出及退出碼。

```sh
# Mac
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'ScheduleAndReferenceTests|ProfileHomeTests|OBSAudioRefreshTests|ImageInputTests|AttachmentInspectionTests|AppleAttachmentInspectionTests|LoginFolderTests|WorkbenchEnvironmentTests/testCancellingQuitDoesNotReportAnotherFailureOnActivation|OBSShowDirectorTests|CLIPlatformTests|LiveShowEngineTests|OBSTests|LivePresentationTests|WorkbenchEnvironmentTests/testQuit|AccountProbeTests'
swift test -j 5
list="$(mktemp)"
swift test list --skip-build > "$list"
bash Scripts/check-replay-cases.sh "$list" AIROOMCoreTests
python3 Scripts/check-core-graph.py
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh debug
bash Scripts/test-swiftpm-consumers.sh release
git diff --exit-code HEAD -- Package.resolved

# Linux，新建的測試目錄
swift package clean
swift test -j 5
swift test list --skip-build > list.log
python3 Scripts/check-core-graph.py
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift build -j 5 -c release --target AIROOMCore
```

```powershell
# Windows，新的 NTFS 測試目錄
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test list --skip-build
```

Mac 定向 99 項通過。Linux 和 Windows 各自另跑以下篩選，分別 87 與 72 項通過。

```sh
swift test --skip-build --filter "OBSTests|LiveShowEngineTests|OBSAudioRefreshTests|CLIPlatformTests|LoginFolderTests|ProfileHomeTests|LoungeRoomEngineTests|AccountProbeTests|ScheduleAndReferenceTests"
```

## 修前、修後與反向驗證

先在 079bfab 只加入七項測試。一般開場、骨架開場、等待中停止、查詢逾時、跨日退出、GIF 缺幀、無效 HOME 都失敗。修正後七項通過，增加選用來源、協定狀態碼、開場插話及既有警告呈現的覆蓋。另將本機三版審查時使用的五案對照及三案原始探針分別套到受測副本，結果為 5/5、3/3，包含重複情境。

[逐項反向驗證](reverse1050.tsv)包含檔案、原文、替換文字、測試名、斷言失敗數、原因與還原結果。在 Mac 隔離副本一次只改一處。12 組都確認指定的單一測試失敗，還原後各自重跑通過，最後逐檔核對 Sources 與 Tests。準備時警告呈現篩選一度選錯類別，未執行測試。首次家目錄縮寫變異仍被另一層判斷擋住。兩次都不計為有效失敗，已校正並重跑。

重跑單組時，從專案根目錄以 `git archive 95e8fb4 macos` 解到新目錄。在該副本依 TSV 以 Tab 分隔、CSV 引號規則解析，再用 JSON 解出 `original_json` 及 `mutated_json`。確認原文只有一處再替換，在副本的 `macos/` 執行 `swift test -j 3 --filter '表內的類別/方法'`。確認是指定方法的斷言失敗，將檔案換回原文再跑同一條指令。

## OBS 實機和錄音

用 `./Scripts/package-app.sh` 封裝 0.6.0（1050），核對簽章後暫裝正式路徑。Computer Use 操作 AI Room。專案的測試工具準備獨立存檔、兩位合成成員、40 ms 回覆和本機錄影。OBS 33.0.3 先啟動，使用隔離 QA 設定，來源為 sck_audio_capture、模式 1、dev.airoom.native。每次先確認沒有在錄影或推流。QA236 開啟內建語音，關閉真人帳號、骨架與 VTS，最多三輪、間隔四秒。

| 次序 | 起始狀態和操作 | 觀察結果 |
|---|---|---|
| 1 | 啟動安裝版，進直播間開場，讓 AI Room 啟停本機錄影 | 22.717 秒，三次發聲，收到字幕，正常停止。 |
| 2 | 先由 AI Room 驗收工具在空白場景開始錄影，再啟動安裝版。第三句期間退出 | 49.514 秒，退出後仍在錄。第三段語音較短，只採計退出時的輸出保留。 |
| 3 | 重做先錄後開場，等畫面明示已完成三輪，再退出 | 63.334 秒。收播時 OBS 仍在錄影，計時 43 秒，退出後仍錄到 52 秒。原驗收工具確認輸出存活後才停止。三段發聲約落在 16.63–19.28、23.77–26.78、31.18–33.83 秒。 |

先錄的兩次是 AI Room 專案測試工具透過 OBSClient 模擬既有錄影。每段只有一次啟停，零推流，均收到字幕且以 ffmpeg 完整解碼。以 [原有指令](README.md#417-先開-obs-的收音)解出 48 kHz 雙聲道 PCM，另用 `ffmpeg -nostdin -i "$file" -map 0:a:0 -af silencedetect=n=-45dB:d=1.2 -f null -` 分辨發聲時段。見[逐段結果及 SHA-256](obs1050.tsv)。音訊檢查用於確認收音和時序，未作逐字聽寫。

三次收播原設定檔和場景集合均已切回。退出後對比各輪開始前的 12 檔，分別有 9、11、9 檔位元相同。確認差異只在兩個場景的預覽縮放與視窗佈局後已復原。最終 OBS 12/12、原安裝版 1024 的 41/41 檔案及簽章核對通過，使用者主檔摘要未變，兩支測試程序已離開。
