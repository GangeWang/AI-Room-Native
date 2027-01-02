# 全量驗收清單

基底為 `62ccc07c`，非文件輸入清單的 SHA-256 為 `4916c5440ac57c77ee7565f9a1d851250d86fda1c97a81f63e650e0c8ea26439`。核對實測檔案可用 [相對路徑與 SHA-256](inputs.sha256)。

| 平台 | 套件 | 列舉 | 通過 | 跳過 | 失敗 |
| --- | --- | ---: | ---: | ---: | ---: |
| mac | root | 2763 | 2746 | 17 | 0 |
| mac | files | 49 | 49 | 0 | 0 |
| mac | crypto | 6 | 6 | 0 | 0 |
| linux | root | 2174 | 2165 | 9 | 0 |
| linux | files | 43 | 43 | 0 | 0 |
| linux | crypto | 6 | 6 | 0 | 0 |
| windows | root | 2902 | 2893 | 9 | 0 |
| windows | files | 63 | 63 | 0 | 0 |
| windows | crypto | 6 | 6 | 0 | 0 |
| windows | client | 187 | 187 | 0 | 0 |
| windows | checker | 18 | 18 | 0 | 0 |
| windows | legacy | 302 | 302 | 0 | 0 |

[套件與日誌雜湊](suites.tsv) · [全量分類](suite-index.tsv) · [本批相關測試逐項結果](cases.tsv) · [逐項跳過理由](skips.tsv) · [附加檢查](checks.tsv) · [核心限制抽樣](cpu.tsv) · [OBS](obs.tsv)

主套件比對列舉、開始與結束，另列子套件和額外重播。分類表每個類別末欄為該類完整測試名稱依 Unicode 排序，每行一筆、結尾也含 LF，以 UTF-8 計算 SHA-256。本批清單按相關測試類別篩選，已計入各自主套件。

Mac 為 macOS 27.3 arm64、Swift 6.4。Linux 為 Nyarch Linux x86_64、Swift 6.4.3。分別在對應專案根目錄執行下列指令。兩端都先關閉真實外部帳號和 VTS 的測試開關，正式套件編譯使用鎖定的相依版本。

```sh
swift test list
swift test --skip-build
swift test --package-path core/Packages/AIROOMFiles
swift test --package-path core/Packages/AIROOMCrypto
python3 core/Scripts/check-core-graph.py
bash core/Scripts/test-workspace.sh
bash core/Scripts/test-material.sh
bash core/Scripts/test-execution.sh
bash core/Scripts/test-media.sh
swift build -c release --target AIROOMCore
```

Mac 另驗無畫面重播、發行版 App、附屬工具和獨立 SwiftPM 使用端的預設與 release 模式。Linux 的無畫面測試使用相同的來源清單，結尾以 readelf 核對 ELF 相依並執行全部案例，另驗沒有 Apple 模組。兩端合計 41 項附加檢查，不將重跑計入主套件通過數。

Windows 為 11 x64 26300、Swift 6.4.4、.NET SDK 10.0.405、NTFS。TEMP 和工作目錄在不同磁碟區，啟動前核對實體核心拓撲。本機邏輯 0–7 對應四個實體核心，所有工作共用遮罩 255。以 Windows Job 設上限並抽查子程序。Swift 最多四個工作，.NET 設 DOTNET_PROCESSOR_COUNT=4、-maxcpucount:4，停用節點重用及共用編譯。

重跑 Windows 使用 windows/Scripts/test_windows.py 的 --offline 模式，--base 62ccc07c，--scratch 與 --logs 分別指定短的空白建置目錄與新日誌目錄。外層啟動器將原腳本的平行數限制為四，依列舉清單拆開長的 SwiftPM 篩選參數，逐案核對無重複或遺漏。用戶端帶入實際建好的 AIROOM_HOST_EXE。舊 .NET 測試另排除 ZCodeAppServerLiveTests、ProjectFlowLiveTests、RoundtableLiveTests 三種外部帳號情境，不算通過。

OBS 33.1.0 以本機隔離場景實際錄影。由 AI Room 開始、切換畫面、讀回字幕與停止。送出 800 毫秒 997 Hz 合成訊號，解碼影片和 48 kHz 音訊。有效片段正向零交越與目標相差須小於 4 Hz。兩次送停止只取消一次，重驗 12 份原始設定完全一致，核對後清除測試影片。未公開推流、未執行人工操作或線上模型的付費驗收。

以上是作者實測，CI 與獨立複審另列。

本次聲音量測等 OBS 回報錄影時間滿 1.2 秒後才加入合成來源，避開起錄瞬間。

[Windows 封裝、授權與搬遷](windows-package.md)
