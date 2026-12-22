# #421 切場逾時後的補錄與場景不存在提示

Codex，2026-12-22（台灣時間）。[Claude 對 9374c2f 的複審](https://github.com/GangeWang/AI-Room-Native/pull/421#issuecomment-7943672896)指出 OBS 恢復時先回舊場景會漏錄，未建立場景也缺少修復提示。這輪以 [74113ad](https://github.com/GangeWang/AI-Room-Native/commit/74113adda1647ef43bfea2ddee88d0a07fad9b92) 受測，封裝版 0.6.0（1061），`macos` tree 為 `faa725a2afee0fa42e2e02e460e131c2825f3bce`。程式基底是 [9374c2f](https://github.com/GangeWang/AI-Room-Native/commit/9374c2f13ed4fdaee44b1709d052df6dc0c02fce)。下列實測由 Codex 執行，Claude 先前的試驗、後續複審及 GitHub CI 均另計。

## 行為與限制

- **P2**　僅當 `SetCurrentProgramScene` 逾時且首讀得到有效的其他節目名稱才重查。首次回讀仍有原本的 10 秒逾時。從第一個舊名稱算起，以單調時鐘共用額外 1 秒，每次先等 180 毫秒，最多再讀 5 次，請求只用剩餘時間。不足再等一次就提前結束，過期回覆即使名稱正確也捨棄。此期限約束重查階段，不包含前面的切場或首讀，排程延遲可能讓工作較晚返回。
- 讀取失敗、只有預覽、名稱缺漏或空字串時不重查。收播或更換連線會阻止後續查詢與新輸出。每個 `StartRecord`、`StartStream` 前仍各自只確認一次節目場景。最後確認與啟動是兩個 OBS 請求，外部操作者仍能在兩者之間換場。首句等候上限仍是 10 秒。
- **P3**　只有切場失敗且回覆碼為 600 才映射至 `OBSError.sceneNotFound`。導播回報 `missingScene`，Mac 說明已略過新錄影或推流，並提示按「建立／更新直播場景」。按鈕名稱已與 `LiveStageView` 核對。切場 400、讀取節目 600 維持一般請求失敗，讀取輸入來源 600 仍是 `inputNotFound`。
- **介面與責任**　OBSClient 解析協定，OBSShowDirector 控制重查及輸出時機，OBSPresentation 負責 Mac 呈現。沿用可替換的 OBSControlClient，未改動其方法、存檔或 WorkbenchModel。公開的 OBSError 多一個列舉值，外部完整列舉的 switch 需補分支。這是靜態審查結論，SwiftPM 外部引用實測僅涵蓋專案現有的用法。

## 本次實測

[逐案清單](cases1061.tsv)含 1,543 個不同測試名，橫線表示該目標沒有此項。定向、無畫面與[補充清單](additional1061.tsv)均獨立列出，不加回全量。與 [1059](cases1059.tsv) 逐目標、逐案比對，原案沒有消失或改變通過、失敗、跳過狀態。三平台各新增 12 項通過，另更新既有 Mac 警告文案測試。

| 目標 | 通過 | 失敗 | 跳過 | 定向通過 |
|---|---:|---:|---:|---:|
| macOS 27.3 arm64，Xcode 27.0，Apple Swift 6.4 | 1,522 | 0 | 17 | 141 |
| Mac 獨立無畫面 | 376 | 0 | 0 | — |
| Nyarch Linux x86_64，Swift 6.4.3 | 1,057 | 0 | 9 | 81 |
| Windows 11 專業版 x64，NTFS，Swift 6.4.3 | 900 | 75 | 76 | 81 |

- Mac 三個測試目標分別通過 Native 401、Execution 8、Core 1,113。另跑 Crypto 3、Files 36、material 15、workspace 23、media 7、execution 8 共 92 項全過。獨立命令與身體程式 Debug 建置、跨程序的第二位寫入者等待原程序退出檢查均通過。SwiftPM Debug、Release 各驗雙語 129 鍵與外部 target，`Package.resolved` 無變動。
- 兩台實機透過 SSH 在各自新目錄跑 Swift 套件。以共用原始碼、測試、Packages、Scripts 與兩份套件資訊組成，未搬入 Apple 專用目標及快取。核對傳輸與 354 個來源檔案摘要。Linux Release Core 及 Mac、Linux 的相依圖、重播清單均通過。
- Windows 全量退出碼 1，75 個失敗案例對應 #386（66）、#387（1）、#388（6）、#389（2）。按測試名計數，同一測試的多個失敗斷言只算一次。定向 81 項零失敗。這輪沒有修復上述既有差異。
- 跳過的 9 個共用案例需另啟用 CLI 或連外。Mac 再跳過 3 個指揮及工作室、4 個 ZCode、1 個雙 VTS。Windows 另跳過 67 個依賴 Unix Git 固定路徑的案例。沒有登入模型或實際推流，未驗 Windows UI、ReFS 或雙 VTS。

## OBS 33.0.3 實機

使用專案 `Scripts/package-app.sh` 的簽章版。先比對正式 1024 簽章、檔案與主檔摘要，確認沒有其他 AI Room、OBS、錄影或串流。暫裝 1061，使用獨立資料目錄、一次性本機 WebSocket 密碼、QA 場景集合和應用程式專用音源。以 Computer Use 操作安裝版，測試主題 QA236，Claude Code 和 Codex 是本機替身，三輪對話，開啟語音，僅本機錄影。兩輪各自從測試用 OBS 啟動，確認空白 `Scene` 和目標 `AI Room 直播` 皆存在。

兩輪都在安裝版啟動前，先用同版 Core 的獨立測試程式跑下列檢查。這三個檢查只觀察啟動要求，沒有轉送到真實輸出。

1. 模擬切場逾時，讓實際節目一直停在空白場景。預期與實際皆為 `sceneUnconfirmed`、0 次啟動。
2. 將切場目的地替換成隨機且不存在的場景名稱，發給真實 OBS。兩次皆經由 OBSClient 收到對應 600 的錯誤，導播回報 `missingScene`，畫面仍是空白場景，錄影與推流均未啟動。畫面文案以呈現測試檢查，沒有刪掉現有場景做 UI 故障測試。
3. 模擬切場逾時，先保留 OBS 實際回傳的舊名稱，再切到目標，才把舊回覆交給導播。兩次都先讀舊場景、再讀目標、最後確認目標，啟動要求各一次。

| 本機錄影 | 實際結果 | 片長 | 非零 PCM 取樣 |
|---|---|---:|---:|
| 安裝版自行開錄 | 從空白場景切入目標，完成 3 輪，自動停止 | 22.592 秒 | 862,376 / 2,164,608 |
| 切場真正逾時後補錄 | 同版 Core 測試程式確認後開錄，安裝版收播退出仍在錄，原程式停錄 | 48.469 秒 | 863,052 / 4,648,832 |

**第二段的實際時序**　僅對本輪新開的 QA OBS 操作。先核對 PID、執行檔、專用監聽埠與沒有任何輸出，再於切場前由獨立程序送 SIGSTOP，10.5 秒後在 finally 送 SIGCONT，實測約 10.515 秒。導播使用 1061 的 OBSShowDirector、OBSClient 與獨立測試轉接器。轉接器在真實切場請求收到逾時後，透過同一連線取得 3 次真實節目回覆，依序為舊場景、目標、目標。最後一次是開錄前的獨立確認。僅允許一次本機 StartRecord，確認 OBS 已在錄才重設空白測試場景、啟動安裝版。安裝版隨後切入目標，收播後退出，OBS 仍顯示錄影 38 秒，原程式再以 GetRecordStatus 確認並停錄。這一次真實暫停驗證的是 Core 補錄，安裝版在同一段驗證保留既有錄影。沒有把前一輪 Claude 的 3 次試跑列入。

兩檔各有一次開錄、一次停錄、零推流，安裝版的主題與字幕進入 OBS。H.264 1920×1080、AAC 48 kHz 雙聲道全長解碼成功，依靜音區間兩段各有 3 段聲音。[軌道與 SHA-256](obs1061.tsv)保留數值，原始影片、設定與密碼不入庫。可用下方指令重驗本機檔。

```sh
ffprobe -v error -show_streams -show_format -of json "$file"
ffmpeg -nostdin -v error -xerror -i "$file" -map 0 -f null -
ffmpeg -nostdin -i "$file" -map 0:a:0 -af silencedetect=n=-45dB:d=1.2 -f null -
ffmpeg -nostdin -v error -xerror -i "$file" -map 0:a:0 -f s16le - | python3 -c 'import array,sys; a=array.array("h",sys.stdin.buffer.read()); print(max(map(abs,a)), len(a)-a.count(0), len(a))'
```

兩次都切回原設定檔與場景集合。OBS 退出時分別有 9/12、11/12 個檔案與該次開始前相同。核對差異僅限視窗佈局及預覽縮放，還原後摘要 12/12 相符。正式 1024（`eae06e0`）的 41 個檔案、簽章及使用者主檔摘要都已核對，測試程序與連接埠已釋放。

## 重跑與反向驗證

從受測提交的 `macos/` 執行，兩台遠端各用獨立目錄。全量、定向、建置及各腳本分開記錄退出碼。Windows 全量失敗後仍執行定向與清單。

```sh
# Mac
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'OBS|LiveShowEngineTests|LiveSessionTests|LivePresentationTests|RecoveryTests|ArchitectureBudgetTests'
swift test -j 5
list="$(mktemp)"
swift test list --skip-build > "$list"
bash Scripts/check-replay-cases.sh "$list" AIROOMCoreTests
python3 Scripts/check-core-graph.py
bash Scripts/test-headless.sh
bash Scripts/test-swiftpm-consumers.sh debug
bash Scripts/test-swiftpm-consumers.sh release
swift test --package-path Packages/AIROOMCrypto -j 4
swift test --package-path Packages/AIROOMFiles -j 4
for check in material workspace media companions execution; do bash "Scripts/test-$check.sh"; done
git diff --exit-code HEAD -- Package.resolved

# Linux
swift package clean
swift test -j 5
swift test --skip-build --filter 'OBS|LiveShowEngineTests'
swift test list --skip-build > list.log
python3 Scripts/check-core-graph.py
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift build -j 5 -c release --target AIROOMCore
```

```powershell
# Windows
swift test -j 8
swift test --skip-build --filter "OBS|LiveShowEngineTests"
swift test list --skip-build
```

[反向逐案清單](reverse1061.tsv)列出每次替換的檔案、原文與變更、精確測試篩選、斷言失敗數、原因與還原結果。隔離目錄中逐次只改一處，13 次皆只有指定的一項測試執行且斷言失敗，還原後原指令各通過一次。結束時比對 Sources、Tests 無差異。

| 組別 | 刻意改壞後觀察 | 還原 |
|---|---|---|
| S01–S04 | 拿掉重查漏掉兩項輸出。放寬最後確認會在換場後繼續。只含預覽也重查會誤啟動。首查無回覆仍繼續會從 1 次變 4 次。 | 4/4 通過 |
| S05–S07 | 重查拿到 10 秒而超出預算。信任過期的正確名稱也會啟動。重設期限使第二次重查時間未縮短。 | 3/3 通過 |
| S08–S09 | 拿掉等待後的守門，停止或換線後查詢從 1 次變 2 次。重查逾時還繼續會誤開輸出。 | 2/2 通過 |
| N01–N04 | 遺失導播對應時顯示通用警告。將 600 改判為 601 會漏報。忽略代碼會誤判 400。舊文案缺少略過新輸出及正確按鈕名稱。 | 4/4 通過 |

重現單組時，在獨立目錄解開 `git archive 74113ad macos`。用 Tab 分隔及 CSV 引號規則讀表格，JSON 解碼 `original_json`、`mutation_json`，確認原文只出現一次才替換。進入副本的 `macos/` 執行 `swift test -j 3 --filter "$filter"`，確認預期斷言失敗。還原檔案，重跑相同指令，核對只有同名測試通過。編譯失敗與零測試不算成功抓到錯誤。

另以隔離測試替身重跑前輪 6 案，皆通過。切場中停止不再查音源，重連不沿用舊工作，節目仍錯時不開錄，正常恢復先補音源再開錄，下一場停用 OBS 不保留上一場警告。預設等待上限測試故意暫停切場，實測 10.025 秒釋放首句並回報 `openingDelayed`。這 6 案使用本機額外測試檔，未加進正式全量。正式新增案例可用上方 Mac 定向指令重跑。
