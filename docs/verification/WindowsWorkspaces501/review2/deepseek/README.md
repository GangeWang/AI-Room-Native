# Windows DeepSeek 實機驗證

2026-12-29 在 Windows 11 x64、NTFS、系統長路徑值 0、Swift 6.4.4、.NET 10.0.405 測試。官方 DeepSeek Harness 簽章為 Valid，CLI 回報 `0.4.0-rc.1`。使用原有登入、預設模型 `deepseek-flash` 和唯讀權限。流程共發出兩次合成文字請求，[布林結果與原始日誌摘要值](run.txt) 顯示 9.733 秒通過。未讀取或輸出金鑰內容。

## 操作與預期

1. 在測試專用目錄放一個合成檔。相對路徑為 60 個 a、斜線、115 個 b 和副檔名 `.txt`，共 180 個 UTF-16 單位。第一個隨機碼保留在原本的唯讀副本。另建立 16 個有辨識內容的同名備用目錄。
2. 將來源改為第二個隨機碼。使用真正的 CLIProcessRunner 和唯讀權限，要求官方 CLI 只讀該檔並回答內容。實際答對第二個碼，原副本的第一個碼與其他 16 個目錄均完整。讀到保存的新位置編號大於 16。
3. 釋放原本固定副本，將來源文字改為 `removed`。重建執行器，要求接續上一輪且不用工具，只回答剛才給的碼。比對工作階段識別碼相同、`resumed` 為真、答案為第二個碼。沒有向模型送出其他私人資料。
4. 原始碼根目錄的普通測試不包含此探針。實際跑過的 400 筆重讀與 1,024 筆上限是合成儲存測試，不需模型。

## 如何重跑

- 使用拋棄式測試副本和已授權額度的帳號。真模型會計費，也可能由官方程式保留測試對話。所有建置及測試的子程序共用已核對的四個實體核心。
- 先跑 `swift test -j 4 --disable-automatic-resolution --filter 'DeepSeekCopyTests|WindowsCLIDirectoryTests|CLIExecutorRoutingTests|DeepSeekHarnessTests|HostWordsTests'`，本輪 47 項全過。
- 這台官方安裝提供批次入口 `dsh.cmd`，沒有原生 `dsh.exe`。依[上一輪說明](../../review1/deepseek/README.md)核對官方程式與 CLI 入口後，把 [Probe.csproj.txt](Probe.csproj.txt) 和 [Program.cs.txt](Program.cs.txt) 複製到空白工具目錄並去掉 `.txt`。執行 `dotnet build Probe.csproj -c Release -maxcpucount:4 -p:UseSharedCompilation=false -nodeReuse:false`。以 `bin\Release\net10.0\QADeepSeek.exe --version` 核對版本。
- 將 [LiveDeepSeek504Tests.swift.txt](LiveDeepSeek504Tests.swift.txt) 複製到隔離的 `core/Tests/AIROOMCoreTests/LiveDeepSeek504Tests.swift`。僅在該測試程序的環境內把 `AIROOM_QA_DSH_EXE` 設成工具的完整路徑，執行 `swift test -j 4 --disable-automatic-resolution --filter 'testLiveSyntheticReadOnlyDeepSeek504$'`。完成後將測試檔移離測試目錄，核對原始碼未變。
- 測試轉接器以參數陣列啟動原廠的程式和 CLI，轉送標準輸入、輸出及退出狀態，維持工作目錄。未修改系統 PATH，沒有把轉接器裝進產品，亦未放寬批次檔的執行限制。正式產品的自動偵測與直接啟動仍需在 #501 第 14 項處理。
