# 規劃 18 第 4C 批　CLI 平台選擇

Codex 於 2026-12-20 在 #401 合併點 `393633f50c042c24ff3e05178f57bba07a6ec229` 建立基準。Refs #286。[交接規劃](../../HANDOFF_CORE_STEP18.md) · [逐案結果](cases.tsv) · [反向驗證](reverse.tsv) · [建置、環境與錄影摘要](checks.txt)

## 介面及行為

- [CLIPlatform.swift](../../../macos/Sources/AIROOMCore/CLIPlatform.swift) 由編譯目標選擇實作。CLIHost 集中程序環境與家目錄來源。查找使用 CLIExecutableLookup，登入內容使用 CLILoginPlanning，可個別注入。沿用既有的 runner、帳號檢查與工作站注入入口。
- [MacExecutableLayout.swift](../../../macos/Sources/AIROOMProcesses/MacExecutableLayout.swift) 保留 Mac 安裝位置、Claude 版本排序和已驗證的安裝目錄優先規則。實際執行檔檢查繼續交給 [ExecutableDiscovery](../../../macos/Sources/AIROOMProcesses/ExecutableDiscovery.swift)，包含排除資料夾、解析符號連結及 Mac 架構檢查。
- [CLIEnvironment.swift](../../../macos/Sources/AIROOMCore/CLIEnvironment.swift) 保留原本的允許清單。選程式時參考主機 PATH，子程序只用所選程式所在目錄及平台預設路徑，保留停用自動更新的設定。工作區的獨立測試組裝不再需要假的 CommandPlan。
- [LoginScript.swift](../../../macos/Sources/AIROOMCore/LoginScript.swift) 在建立目錄之前判定可否提供登入指令。Mac 的 `contents` 保留原本無須 try 的預覽語法，已用 SwiftPM 外部客戶端編譯確認。非 Mac 呼叫 `contents` 需要 `try`，可捕捉 `CLIPlatformError`。各平台的 `write` 都可拋出錯誤。若外部客戶端窮舉 `OfficialCLIStatus`，需處理新增的 `.unsupportedPlatform`。

| 平台 | 查找與環境 | 登入 |
|---|---|---|
| macOS | 完整指定路徑優先，保留已知 .app 展開規則。自動查找依序為內附 CLI、PATH、原本的系統與使用者目錄。 | 原有 zsh 與 .command，保留五種程式的登入或桌面導引及 0700 權限。 |
| Linux | 從 PATH 的絕對目錄依序選取，略過空白段和相對目錄，再查系統目錄及家目錄。支援明確指定及 ~/。不用 Mac 安裝包。 | Claude、Codex、Antigravity 產生 /bin/sh 的 .sh。預設使用各自的暫存子目錄。DeepSeek Harness 和 ZCode 桌面登入回報不支援，不寫檔。 |
| Windows | 家目錄優先取 USERPROFILE。自動查找及指定 CLI 路徑都明確拒絕。對已指定且檔案存在的 ZCode、DeepSeek 保留既有本機登入狀態讀取，沒有啟動程序。 | 預覽和寫入都回報不支援，沒有建立登入目錄。Windows 原生程序能力歸 #386，權限與 ACL 歸 #389。 |

登入測試只使用暫存替身。Linux 驗的是 CLI 查找、腳本生成和執行。桌面產品實際登入、Linux 整套宿主和 Windows .NET 換核均未驗收。

## Codex 實測

| 環境 | #401 基準 | 4C 結果 |
|---|---|---|
| macOS 27.3（26C62）arm64，Xcode 27.0，Apple Swift 6.4 | 1,394 通過，17 跳過 | 1,401 通過，17 跳過，0 失敗。新增 7 項均過。 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1 | 968 通過，9 跳過 | 976 通過，9 跳過，0 失敗。新增 8 項均過。相依圖與 Release Core 建置通過。 |
| Windows x86_64，NTFS，Swift 6.4.3，Git 2.55.0.windows.3 | 824 通過，77 失敗，76 跳過。兩次逐名相同。 | 831 通過，**76 失敗**，76 跳過。新增 6 項均過。定向 44/44。 |

所有原有通過項目仍通過，無名稱消失或新增跳過。非 Apple 兩台收到相同的 345 個共用檔案。Mac 494 份套件檔逐一核對，Package.resolved 未變。Mac 全量及無畫面合併比對 A 段 `06b37de`，1,508 筆結果和 5 份固定測資雜湊一致。

- Mac 獨立無畫面 332/332，含平台測試。Release 定向 190 通過、4 項真實 ZCode 跳過。獨立工作區 23/23、媒體 7/7、附件交易 15/15、執行層 8/8、AIROOMFiles 36/36、AIROOMCrypto 3/3。相依圖、架構預算、SwiftPM 外部客戶端 Debug 和 Release、兩支 companion 與六組交握通過。
- 第一次 Mac 定向有 1 項失敗。ArchitectureBudgetTests 抓到 DesktopApps 直接呼叫 isExecutableFile。改回共用 ExecutableDiscovery 後，定向 111 通過、4 跳過，最終全量也通過。沒有放寬架構檢查。
- Windows 最終失敗依既有追蹤單分為 #386 共 66 項、#387 共 1 項、#388 共 6 項、#389 共 2 項、#395 共 1 項。詳見 cases.tsv 的 windows_issue。登入檔舊案例從失敗轉為通過，驗的是 Windows 拒絕且無副作用。Mac、Linux 仍驗檔案與目錄的 0700，不以拒絕建立檔案代替 Windows ACL 驗收。
- Windows 第一版候選的 Antigravity 附件測試通過，基準兩次及最終版在第 81 行失敗。該行直接比較兩次產生的 JSON 位元組，與 [#395](https://github.com/GangeWang/AI-Room-Native/issues/395) 一致。附件路徑斷言通過。這批沒有修改該程式或測試。
- Mac 預設 17 項跳過含 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、真實 ZCode 4。Linux 沿用其中的 Antigravity、工作樹沙箱、外部模型目錄和線上發行共 9 項。Windows 另有指揮室引擎 34、交付 17 和工作樹 16 項固定檢查 /usr/bin/git。該主機的 Git 已安裝，但這 67 項仍沿用原有的跳過條件。完整名單在表內。

## 證據和重跑

[逐案清單](cases.tsv) 每列為一個完整名稱。base 與 base-* 是合併版，base2 是用同一個 Windows 執行檔再跑一次。cfocus 是架構錯誤的首次定向，f1C 和 trial-* 是中間版，verified 是最終版。negative-* 是故意改壞的遠端測試，restored-* 是還原後的定向。橫線代表未選取，skipped 為測試框架的跳過。

Mac 從 macos 目錄執行，獨立腳本使用乾淨的暫存套件。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'CLIPlatformTests|WorkstationTests|CoreTests.CoreTests|ClaudeDesktopLayoutTests|OfficialCLIAccountChecksTests|WorkstationHostTests|ZCodeTests|DeepSeekHarnessTests|ArchitectureBudgetTests|SecurityTests|CLIExecutorRoutingTests|CLIOutputIntegrationTests|ExecutionAdapterTests|AccountQuotaTests|QuotaProcessTests|ZCodeResumeTests|CallEventTests|DeskReplayTests|LiveShowEngineTests|WorkbenchHostBindingTests|AgentSessionTests|AgentSessionReplyTests'
for suite in workspace media material execution; do
  bash "Scripts/test-$suite.sh"
done
swift test --package-path Packages/AIROOMFiles -j 4
swift test --package-path Packages/AIROOMCrypto -j 4
for mode in debug release; do
  bash Scripts/test-swiftpm-consumers.sh "$mode"
  bash Scripts/test-companions.sh "$mode"
done
python3 ../docs/verification/Execution285/companions.py debug release
```

Linux 在共用套件目錄執行 `python3 Scripts/check-core-graph.py`、`swift test -j 5` 和 `swift build -j 5 -c release --target AIROOMCore`。Windows 在 NTFS 的暫存目錄用 PowerShell 執行下列指令。基準第二次使用 `swift test --skip-build`。未變更正式 Git 設定或 CLI 帳戶。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test --skip-build --filter "CLIPlatformTests|WorkstationTests|WorkstationHostTests|LiveShowEngineTests|DeskReplayTests"
```

### 登入腳本與反向驗證

[CLIPlatformTests](../../../macos/Tests/AIROOMCoreTests/CLIPlatformTests.swift) 在 macOS 和 Linux 以名稱含空格和單引號的本機替身實際跑生成的腳本。輸出應依序為 Claude 的 `1|auth login`、Codex 的 `1|login`、Antigravity 的 `1|`，並且各只出現一次，程序結束碼為 0。1 代表停用自動更新的設定已傳到子程序。另測完整指定路徑、無效指定不得回退、目錄不可當執行檔、PATH 順序，以及 Linux 在同時存在合成 Mac bundle 時仍選取 Linux CLI。舊 Mac 安裝目錄測試在不同主機明確指定 Mac 規則，保留既有路徑斷言。

[reverse.tsv](reverse.tsv) 每列記錄原文、暫改、篩選名稱、觸發原因和還原結果。M01–M12 在 Mac 同一份隔離副本逐項進行，每次只套一列，反斜線 n 表示換行。執行 `swift test -j 4 --filter '類別/方法'`，確認指定 XCTest 真正失敗，立即還原後才做下一列。12/12 命中。前後各 56/56 通過，篩選式如下。

```bash
swift test -j 4 --filter 'CLIPlatformTests|WorkstationTests|CoreTests.CoreTests|ClaudeDesktopLayoutTests|WorkstationHostTests|ArchitectureBudgetTests'
```

L01 在 Linux 刻意選錯 Mac 實作，測試偵測到 Mac 的 Claude bundle 搶先、搜尋路徑混入 Homebrew 和不應產生的桌面登入命令。W01 在 Windows 把不支援的查找改成回傳空清單，測試抓到錯誤類型不符以及帳號狀態誤報 missingExecutable。兩台均只改動 CLIPlatform.swift。逐檔回復後以同一組 `CLIPlatformTests|WorkstationTests|WorkstationHostTests|LiveShowEngineTests|DeskReplayTests` 篩選，Linux 用 `swift test -j 5 --filter` 驗 46/46，Windows 用 `swift test -j 8 --filter` 驗 44/44。共 14/14 項反向驗證命中。

### OBS 與範圍

使用 Mac OBS 33.0.3 及[既有隔離設定](../Media285/README.md#mac-裝置驗證)。獨立副本把 [LiveOBSRecordingCheck.swift](../Media285/LiveOBSRecordingCheck.swift) 放到 macos/Tests/AIROOMNativeTests，從 macos 執行 `swift build --build-tests -j 3`。確認沒有其他 OBS 作業後啟動本機 4467 埠與臨時密碼，依前述設定提供四個環境變數。執行 `AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck`。

AI Room 使用合成回覆 Cold Start QA277。確認背景、字幕與錄影開始。兩次全部中止只取消工位、直播各一次。錄影完整停止，ffprobe 顯示 H.264 1920 × 1080、AAC、5.205 秒，`ffmpeg -v error -xerror -i "$movie" -map 0 -f null -` 完整解碼成功。原本的設定檔和場景集合已還原，僅關閉這次的 OBS，正式存檔雜湊未變，影片留在本機。

以上皆為 Codex 在三台主機實測。未登入真實模型、未啟動 VTS 或公開直播、未換裝正式 App、未做 ReFS、.NET 與 Windows 新宿主實測。沒有新增遠端 CI 或他人簽核。僅完成規劃 18 第 4C 批，最後雙宿主驗收與封存留第 5 批。

## 累積自查與 SOLID

對照 `06b37de` 至 #401 的既有驗證、累積差異及本批修改。以下依程式檢查與上述回歸比對整理，實際反向測試以表列 14 項為限。

- I1–I9、I15、候選 I22。保留儲存三態、重載、取消、備份與還原資格判斷。沒有更動存檔欄位、持久化方法或鎖定檔。
- I10–I13、I20、候選 I23。帳號狀態新增不支援的顯示，工作、編輯、還原和房間路由的條件不變。Mac 的帳號查找與寫入流程沿用原指令。
- I14。WorkbenchModel 的上限保持 30 個函式、2 個實例 var、2 個 @Published。程序與可執行性檢查留在 AIROOMProcesses，UI 框架沒有進入 Core。
- I16–I19、I21、候選 I24。未改登入格式判讀、續接、專案清理、附件以及中止配對規則。核對工作站指定家目錄、執行路由、回合及 OBS 測試。Windows 的未通過清單獨立列出。
- S、I。查找、登入與子程序環境各自處理單一工作。查找和登入介面分開，主程式只把真正需要的介面交給呼叫端。
- O、L、D。選平台集中在 CLIHost，預設依編譯目標，測試也能代入其他平台規則。保留共同的檔案與架構檢查。未提供的功能先回傳有型別的錯誤，客戶端可區分「不支援」與「找不到」。代價是要維護非 Mac 預覽的錯誤處理，以及新增帳號狀態的窮舉分支。
