# Windows Client 在等待回呼和 VTS 交握時的行為

[#522](https://github.com/GangeWang/AI-Room-Native/issues/522) · [原版 62ccc07c](https://github.com/GangeWang/AI-Room-Native/commit/62ccc07ce9991961d0bbe3c5469bf46416ae279b) · [測試修正 62927980](https://github.com/GangeWang/AI-Room-Native/commit/62927980bf791c75698477db055451c75572ba5d) · 2027-01-02，台灣時間

**相同輸入下，五個 Client 案例和一個模擬 VTS 斷線案例都能在原版用指定條件觸發失敗，修正後通過。** 一般與較高 CPU 負載的交錯比對中，兩版都沒有自然重現先前的失敗。原始事件沒有留下完整排程和連線時序，無法證明每次都是同一個原因。

## 獨立對照

Windows 11 x64 26300、NTFS、Swift 6.4.4、.NET SDK 10.0.405、PowerShell 7.7、Python 3.12.10。建置及測試共用同一組 4 個實體核心，邏輯處理器 0/1、2/3、4/5、6/7，遮罩 0xFF。實際 Swift 工具來自原版，與修正版的產品原始碼相同。Debug airoom-body.exe 的 SHA-256 是 `09D1499569D5ED23C38574C27B990E6B8C8CF0D78B26973AA7FE6FF31DEC4590`。資料為合成輸入，使用測試的管線、暫存資料夾和迴路連線。

| 只改變的條件 | 原版 | 修正版 |
|---|---|---|
| 在獨立程序中只給 .NET 執行緒池一個工作執行緒，依序執行原本的五案 | [五案逾時](worker-before.txt)，均停在 Starting。連續取樣顯示有工作排隊且可用工作執行緒為 0 | [五案完成](worker-after.txt)，包含重連、重開及過期回呼 |
| 首次領取連線前等 4,500 毫秒 | [連線重設](handshake.tsv)，發生在 GrantAndDrop 內第一個 Accept，刻意送出關閉訊息前 | 交握已完成，之後斷線、重連、復用授權、回報連線成功及關閉都通過 |
| 移除延遲，重建各自的測試 | 通過 | 通過 |

### 回呼為什麼需要非同步等待

測試用一條序列佇列模擬 UI。原本的迴圈每 20 毫秒阻塞等待一次。當模擬 UI 佔住唯一的工作執行緒，讀取 Host 回覆及傳遞狀態的工作就不能執行。現在等待時把執行緒還給池，仍由測試按順序逐一執行回呼。三處故意留到稍後才執行的舊回呼仍由各案決定執行位置。

每次等待共用一份五秒取消期限，收到無關回呼不重設。逾時能看到目標條件、當時狀態、已啟動的 Host 數、取出的回呼數及佇列長度。排程嚴重延滯時，取消例外可能較晚送達。新增案例要求等待 Ready 時必須能在同一個測試送出啟動回覆。

### 模擬 VTS 為什麼需要預先接線

WinHTTP 等待 HTTP 升級回應的期限為三秒。房間送出設定後，Body 可立即開始連線。原本測試要等房間端取得執行時間才接收 TCP 和處理升級。現在模擬端在發出設定之前準備首連，在刻意關閉首連前準備重連，各只接一次。重新授權、過期授權、多餘連線和關閉的檢查全部保留。沒有啟動實體 VTS、OBS、語音或外部模型。

新測試先讓迴路上的 ClientWebSocket 取得 HTTP 101，再讓房間取回連線。第三個連線仍必須看得見。另驗截斷、16 KiB 上限及中途取消。開發初版用 TCP 半關閉模擬截斷，送出 16 位元組卻收到帶完整結尾的 18 位元組。改成只半關閉時，直至取消也沒有收到 EOF。這兩次未通過。現在以固定記憶體串流驗證截斷及長度，保留真實迴路驗證交握和取消。未判定前兩次的網路成因。

## 一般和較高負載

[每輪 TRX 摘要及 CPU 取樣](runs.tsv) · [每件測試的時間](cases.tsv)

| 條件 | 每版輪數 | 原版每輪通過 | 修正版每輪通過 |
|---|---:|---:|---:|
| 一般負載，指定類別 | 2 | 30/30 | 35/35 |
| 較高負載，指定類別 | 6 | 30/30 | 35/35 |
| 一般負載，完整 Client | 1 | 187/187 | 192/192 |
| 較高負載，完整 Client | 1 | 187/187 | 192/192 |

兩版的 20 次執行共 1,278 筆結果，覆蓋 192 個不同名稱。每個數值代表通過的秒數，短橫線代表該輪未選取或舊版沒有該案。原本 187 個名稱全數保留。較高負載是在同一 0xFF 集合上啟動 8 個有時間上限的計算程序，與測試交錯執行，結束後回收。該時段整機 CPU 採樣為 100%，不能據此推算個別程序占用率。全組觀測 52 次，981 筆程序讀值均為 255。

## 反向驗證

[逐案刻意改動、原始失敗訊息與還原](mutations.tsv) · [畫面及增量兩層檢查](guards.tsv)

每輪從隔離的修正版副本變更指定的一處，重建並只跑對應測試。還原比對來源後，再建置並重跑同案。11 個單項中有 10 個使指定案例失敗，畫面物件檢查另做六案對照。所有還原後的重跑都通過。

| 改動 | 觀察 |
|---|---|
| block、drop | 同步卡住唯一能發出回覆的測試流程，等待已結束的斷言失敗。丟掉回呼則等不到 Ready，五秒後顯示 Starting，取出和排隊都為零。 |
| stream | 移除連線身分檢查後，前一個 Host 送來的 gone 改到同一個重連頁面。 |
| view | 改成把舊回呼傳給同名新頁面。首選的舊增量案例仍通過，因為 HostView 會忽略首次重設前的增量。擴跑六案時，另外五案都抓到額外通知。再拿掉 HostView 首次重設前的增量保護，六案全部失敗。還原兩處後 6/6。 |
| first、again、extra | 分別撤掉第一次、第二次的接線準備，對應案例收不到已安排的交握。若固定隱藏第三條連線，額外連線斷言失敗。 |
| eof、bound、cancel | 截斷後直接解析會錯收金鑰。放寬至 32 KiB 會錯過原上限。移除主動取消會等到外層期限。三案分別失敗。 |
| token | 要求重連帶上不同的合成值，既有授權比對失敗。 |

## 重跑方式

從兩個不同的乾淨工作樹各建置一次。以下命令使用 PowerShell 7，先依主機拓撲限制整棵程序樹共用同一組四實體核心。準備 Swift 6.4.4、.NET SDK 10.0.405、已鎖定的 Swift 套件和 NuGet 快取。用各自的空白建置目錄替換 `$scratch`。實測使用建好的本機相依來源，未呼叫外部服務。

```powershell
$env:AIROOM_LIVE_CLI = '0'
$env:AIROOM_LIVE_VTS = '0'
swift build --scratch-path $scratch --force-resolved-versions -j 4
$bin = swift build --scratch-path $scratch --show-bin-path
$env:AIROOM_HOST_EXE = Join-Path $bin 'airoom-host.exe'
$client = 'windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj'
$filter = 'FullyQualifiedName~HostClientTests|FullyQualifiedName~RealBodyTests|FullyQualifiedName~BodyAvatarPeerTests'
dotnet build $client -c Debug -m:3 -nodeReuse:false -p:UseSharedCompilation=false
dotnet test $client -c Debug --no-build -m:3 --filter $filter --logger trx
dotnet test $client -c Debug --no-build -m:3 --logger trx
```

- 單一工作執行緒對照用 [Program.cs](Program.cs.txt) 及 [Worker.csproj](Worker.csproj.txt)。將這兩個文字檔另存到每份測試副本根目錄下的新目錄 `runner`，移除最後的 .txt。執行 `dotnet build runner/Worker.csproj -m:3 -nodeReuse:false -p:UseSharedCompilation=false`，再執行 `dotnet runner/bin/Debug/net10.0-windows/Worker.dll open page reconnect recover delta`。只在這個測具程序設定工作執行緒上限。程式每 50 毫秒觀察是否完成，因此這份對照的毫秒數含觀察間距。
- 延遲對照在 `RealBodyTests.GrantAndDrop` 的第一個 `await avatar.Accept()` 之前暫時插入 `await Task.Delay(4500, deadline.Token);`，重建並用 `--filter FullyQualifiedName~DroppingDuringSetupRestartsWithoutFalseSuccessOrRepeatedApproval` 單跑。刪除該行後重建再跑。此處不延長任何產品或測試期限。
- 反向驗證依表格的 file、original、changed 欄逐一替換，每次只用對應測試的完整名稱篩選。view 額外跑 `AFrameQueuedForThePreviousOpeningCannotChangeTheNextOne` 和 `ReopeningTheSamePageIgnoresAnOldDeltaWaitingOnTheInterfaceThread`。第二步保留 view 變更，另移除 `HostView.Apply` 中在非當前頁面略過非 reset、非 gone 增量的提前返回，再還原兩處。

本頁只列作者本機 Windows 專項。整套驗收、Linux 手動補驗、GitHub CI 和獨立複核各自記在 PR。
