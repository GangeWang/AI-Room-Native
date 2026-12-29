# Windows 官方 DeepSeek 實測

## 結果

2026-12-29，Windows 11 x64 26300、NTFS、LongPathsEnabled=0、Swift 6.4.4、.NET SDK 10.0.405。官方程式的簽章狀態 Valid，CLI 回報 `0.4.0-rc.1`。使用已登入帳號、預設模型 `deepseek-flash`、合成文字和唯讀權限。[遮蔽後的結果](result.txt) 記錄兩次請求與同一個工作階段的比對。測試 10.146 秒通過。

1. 同一名成員的固定副本已有資料。原檔是兩層相對路徑，60 個 a、斜線、115 個 b、.txt，共 180 個 UTF-16 單位。先把第一個隨機碼留在舊副本，將原檔改成第二個隨機碼。
2. 經 `CLIProcessRunner.runDetailed`、唯讀副本和真正的官方 CLI 執行。只要求讀該檔並回答內容。模型答對第二個碼，舊副本仍保有第一個碼。程式取得非空的工作階段識別碼。
3. 釋放原位置，把原檔改成 `removed`。不准使用工具，要求接續上一輪、僅回答剛才的碼。驗證 `resumed`、工作階段相同、模型答對第二個碼。守住了「檔案較深且位置被占用」和「原位置釋放後續談」兩個條件。

這台桌面安裝只找到 `dsh.cmd`，SSH 工作階段 PATH 沒找到 dsh。Windows 版 AI Room 不直接執行批次檔。這次使用 [原生測試轉接器](Program.cs.txt)，以參數陣列呼叫官方安裝目錄中實際的 CLI 入口。它只轉送標準輸入、輸出、錯誤及退出狀態，保持原工作目錄。沒有把轉接器放入產品、沒有修改 PATH、沒有讀取金鑰內容。**發行版的搜尋和直接啟動尚待 #501 第 14 項驗證。**

## 重跑

在已獲同意的小額測試帳號和拋棄式副本進行。真實測試會產生兩次請求，官方工具可能保留自己的工作階段紀錄。不要直接在含私人資料的資料夾使用。先核對官方安裝版本、簽章與 CLI 入口。Windows 所有程序套同一組四個實體核心的限制，包含子程序。

1. 把 [Probe.csproj.txt](Probe.csproj.txt) 和 [Program.cs.txt](Program.cs.txt) 複製到空白的測試工具目錄，移除兩個檔名的 `.txt`。執行 `dotnet build Probe.csproj -c Release -maxcpucount:4 -p:UseSharedCompilation=false -nodeReuse:false`。確認 `bin\Release\net10.0\QADeepSeek.exe --version` 回報相同版本。
2. 在隔離原始碼根目錄先跑 `swift test -j 4 --disable-automatic-resolution --filter 'DeepSeekCopyTests|WindowsCLIDirectoryTests|CLIExecutorRoutingTests|DeepSeekHarnessTests|HostWordsTests'`。通過後才把 [測試](LiveDeepSeek504Tests.swift.txt) 複製到 `core/Tests/AIROOMCoreTests/LiveDeepSeek504Tests.swift`。
3. 在這個測試程序的環境設定 `AIROOM_QA_DSH_EXE` 為上面產生的原生執行檔絕對路徑。執行 `swift test -j 4 --disable-automatic-resolution --filter 'testLiveSyntheticReadOnlyDeepSeek504$'`。比對紀錄的布林結果。使用標準測試探索前把探針移回工具目錄，結束隔離程序。
4. 第一次以未明確轉接標準串流的測試啟動器呼叫，連版本輸出都讀不到。這次請求有無計費無法確認。補齊轉接後，原版備用目錄在啟動前被 `WindowsCopyBudget` 拒絕。修正後替身精選 42 項通過，再執行上述兩次真模型驗證。沒有另外證明真模型在固定舊路徑的首次讀取，該情境由正式的替身測試覆蓋。

實機驗證之後另補待驗收專案的保護和 Windows 測試程式的路徑輸出。核對雜湊時確認 DeepSeek 產品實作、CLI 執行和工作副本邏輯與送審版相同。沒有把替身、真模型或任何重跑重複加進全量的通過數。
