# B 段總驗收前的三項修正

**最新驗證請見 [1074 初審後修正與實測](Review1074.md)**。以下保留 1070 的觀察及其重跑步驟。

Codex 於 2026-12-22（台灣時間）以 [#421 合併點 ef86440](https://github.com/GangeWang/AI-Room-Native/commit/ef86440aef10729e65fc89ea5e96075fe2893b17) 開始。受測提交 [51485a7](https://github.com/GangeWang/AI-Room-Native/commit/51485a7d82dc07339a63745fc537f0b872fe98e1)，以專案腳本封裝的 0.6.0（1070），`macos` tree 為 `cfbf56c2b2b5f8f6200c8927368e0d429227126e`。以下由 Codex 實測，GitHub CI 和 Claude 的獨立複審另計。本輪不結案 #307、#308 或 #372。

## 行為、自審與回歸

### [#224](https://github.com/GangeWang/AI-Room-Native/issues/224#issuecomment-7946769566) 未知程式保留原名

- 修前在 ef86440 解碼內建 Claude Code、Codex 與新增成員，將 `executor` 改成 `Unknown CLI 7 / 測試`。寫回重開和重設人物卡兩個測試都失敗。原本缺少欄位的舊檔與五種已知後端通過。
- [ed77c18](https://github.com/GangeWang/AI-Room-Native/commit/ed77c187d12449187773878f1e2403533eacf551) 保留選擇的原始字串並沿用同名存檔鍵。只有缺欄位或 null 才沿用早期預設。未知程式在記憶體成為 `Executor.unavailable`，不列為可用程式，成員停用、保存後仍為停用。未知名稱經過正規化、重設、加密存檔讀寫仍保留。手動改選實際程式會清除舊的會話和模型設定，需再啟用成員。
- 測試覆蓋直接送出保留草稿、覆寫工作執行器也不能走到 CLI 查找、登入檔無副作用、不可擔任指揮或工具工作者。既有可用成員的模型清單、執行路由、人物卡和舊存檔仍跑原測試。修後定向 69 項通過。
- 自審另發現刷新清單把未知程式當作 Codex 的路徑。用替身依序刷新不可用及 Codex，修前紀錄兩次 Codex，修後分別為零次與一次。7e2e91d 明列能查詢的提供者，工位和記憶頁也隱藏不適用的控制。隔離副本的 ModelCatalogLoaderTests 和 UnknownExecutorTests 共 9 項通過。
- 限制包括外部完整列舉 Executor 的 switch 要處理新增狀態。這項保護從含修正的讀取端才生效，已發行且沒有這項修正的舊版照舊。過往已被覆寫的程式名稱無法從現有資料推回。

### [#340](https://github.com/GangeWang/AI-Room-Native/issues/340#issuecomment-7946771998) 工作站和帳本共用同一個 runner

- [88ed87b](https://github.com/GangeWang/AI-Room-Native/commit/88ed87b8b44a9fc2a4d0a2033695d8d83d47c4a6) 移除 Mac 指定初始化器重複的 runner 參數。建立新狀態採用注入的服務，組裝已有狀態則以狀態擁有的 runner 執行工作、套用預設和觀察用量。保留 CLIRunning 介面，套件內增加唯讀取用。
- 在 `WorkstationUsageTests` 故意讓現有狀態與服務帶入不同實例。透過正式 CLIProcessRunner 送出 Codex 工位的合成草稿 `fixture`，在查找程式位置時令替身失敗，沒有真的啟動 CLI。修前帳本 total、notSent 均為 0，修後各 1，delivered 及另一位成員都是 0。定向 104 項通過。這是故意錯接實例重現，沒有證據顯示先前正式入口實際漏記。

### [#342](https://github.com/GangeWang/AI-Room-Native/issues/342#issuecomment-7946775560) 畫面、進度與通知的語言

[16ce946](https://github.com/GangeWang/AI-Room-Native/commit/16ce9466b13e78425092f16c072dc4adb77dbcaa) 依 TODO 合併後的四個範圍處理。用具名事件及實際輸入驗證，沒有把粗掃行數當作漏譯總數。

| 範圍 | 核對重點 |
|---|---|
| 茶歇室、圓桌、排程 | 房間拒絕、摘要、日常發言、排程提醒、六種通知及兩種進度。中文姓名、原文換行及檔案路徑保留 |
| #344 工位、備份、成員 | 工作副本、套用數量、撤銷、備份刪除與未驗證副本、成員忙碌、記憶、圖片和通知 |
| #347 直播、OBS、VTS | 限制、主持人、逾時、身體程式、場景、狀態、輸出及最新開場警告。VTS 錯誤碼、授權、手臂參數、開啟埠以及骨架診斷 |
| #349 專案 | 新舊專案提示、六種階段、四種任務、六種通知及額度等待。驗證排序、重複任務、舊存檔與完整參數 |

- 保留狀態事件，到呈現時查詢語言。以工作站回呼測試正在進行的房間與專案從繁中切至英文即時重繪，送出新通知按目前語言產生標題。專案原本用 `ProjectStage.quotaLabel` 直接顯示。畫面另行呈現，磁碟格式不動，既有等待紀錄只轉換已知樣式，保留未知內容。
- 初測有英文介面仍預期固定中文的舊斷言，分別補英文期望並保留繁中對照。初次全量又驗到英文專案流程的兩條舊斷言，改為分別以兩種語言實際完成規劃，核對進度、通知、原文和次數。測試使用漢字書寫系統而非連共用標點也涵蓋的集合，排除 `Reminder · lunch` 分隔點造成的誤判。擴大定向 468 項通過，補目錄回歸後 469 項，加入對話列測試後 470 項。
- 對話內容、模型輸入、原始錯誤細節、姓名、路徑、OBS 已配置的來源或場景名稱和歷史紀錄可能保留中文。範圍以以上四組 Mac 呈現案例為準，未宣稱整套產品的每段內容已逐字翻譯。
- 自審追到茶歇室與直播間直接顯示已保存的系統列。050d8f4 只呈現符合固定來源、角色、格式的開場、結束、摘要和壓縮消息。成員佔位文字只在進行中顯示翻譯。用相同的開場文字測使用者、助手、系統三種角色，另測有標點的主題、完結訊息、錯誤輪數，確認內容不變。自 7e2e91d 以來只改 Mac 介面與測試，兩台實機的 356 個輸入檔重新比對最終提交均相同。
- 1068 實機發現人物卡的話量、時段和範例仍有中文。[78e6b74](https://github.com/GangeWang/AI-Room-Native/commit/78e6b74f65540b29af2cf20e1f2d3ad77db9401f) 補這三處及記憶來源標籤。1069 英文場次發現觀眾暱稱框預填中文。51485a7 改成未填時跟隨語言，輸入後保留原值。以模擬直播測預設與自訂姓名、語言切換以及原始存檔。畫面只處理直播的使用者角色標籤，助理同名時保留原文。原先 `觀眾 · 觀眾` 與刻意取名「觀眾」的舊紀錄無法區分，英文畫面將此標籤簡寫成 Viewer，存檔不動。

## 三平台結果

以 [1061 基準](../LiveOpening420/cases1061.tsv)逐名對照[全量與定向清單](cases1070.tsv)。1,562 個不同名稱，各欄的橫線表示該目標沒有這項。全量、定向、無畫面及[補充檢查](additional1070.tsv)分開記錄。所有既有案例都保留相同結果，Mac 新增 19 項、共用測試新增 8 項、無畫面新增 2 項，皆通過。

| 目標 | 通過 | 失敗 | 跳過 | 定向通過 | 定向失敗 |
|---|---:|---:|---:|---:|---:|
| macOS 27.3 arm64、Xcode 27.0、Apple Swift 6.4 | 1,541 | 0 | 17 | 472 | 0 |
| Mac 獨立無畫面 | 378 | 0 | 0 | — | — |
| Nyarch Linux x86_64、Swift 6.4.3 | 1,065 | 0 | 9 | 145 | 0 |
| Windows 11 專業版 x64、NTFS、Swift 6.4.3 | 908 | 75 | 76 | 137 | 8 |

- Mac 全量 Native 412、Execution 8、Core 1,121 項通過。另跑 AIROOMCrypto 3、AIROOMFiles 36、material 15、workspace 23、media 7、execution 8，合計 92 項通過。雙程序鎖、airoom-command 和 airoom-body 獨立建置通過。套件與獨立模組最後執行時是 7e2e91d 的共用程式，後續僅改 Native 和其測試。最終版 SwiftPM Debug、Release 兩語言各 129 鍵與外部引用通過。Mac 和 Linux 的相依圖與重播清單、Linux Release Core 通過，套件鎖檔未變。
- Windows 全量和定向的退出碼都是 1。全量既有 75 項歸 #386（66）、#387（1）、#388（6）、#389（2）。定向的 8 項均為 #386 的既有 CLI 路由案例，包含在 75 項內。每案只算一次，不累加單一案例的多個斷言。沒有把 Windows 說成全過。
- 三端共用的 9 項跳過需啟用 CLI 或連外。Mac 另跳過指揮與工作室 3、ZCode 4、雙 VTS 1。Windows 另跳過 67 個依賴 Unix Git 固定路徑的案例。未對外推流、未用真實模型對談，未驗雙 VTS、Windows UI 或 ReFS。模型和錄影使用本機合成資料。沒有執行 B 段最終的全場景簽核。
- 隔離副本另跑前輪 OBS 六項探針，涵蓋原開場期限、停止、延後回覆、音源補刷、重連及下場停用，皆通過。此六項是本機額外案例，不計入正式全量。

## Mac 安裝版與 OBS 33.0.3

以專案腳本 `./Scripts/package-app.sh` 包裝，核對 Git 提交、版號、簽章團隊、三個 arm64 執行檔與安裝前後 41 份檔案。只在沒有其他 App 實例和 OBS 輸出時暫裝，採獨立家目錄、空白排程、無真實對話的合成測資及兩個本機 CLI 替身。下面列的是透過 Computer Use 實際看到的結果，沒有把單元測試當成畫面驗收。

1. 在 1068、1069、1070 依序使用新的測試資料，建立預設成員，將 Claude Code 那張合成人物卡的名字改為 `QA224`、執行器改為 `FutureCLI-224`、啟用設為 true，工位草稿 `seed307`。從沒有既有加密主檔的獨立目錄開啟。首頁顯示 Disabled，人物卡選中 Unavailable，顯示原執行器名稱、暫停和處理方法。Enable Member 關閉且不可操作。工位的 Send 與外部程式按鈕停用。聚焦草稿按 ⌘Return 後仍有原文，未冒出新訊息。退出後核對加密存檔，再次開啟讀回相同原名與停用狀態。手動改選測試用 Codex，開關恢復可操作但仍關閉。
2. 1069 重開測試期間替身記過一行 114 位元組資料。1070 的替身另記請求類型、長度及是否含草稿，不記內容。兩次啟動分別收到 114 位元組的 `control_request / initialize`，未帶 `--restricted`，都沒有草稿標記。第一次在操作工位前已收到，按鍵退出後沒有新增送出。與查詢模型清單的初始化一致。1069 的原始內容沒有保存，因此對那一筆的來源是比對推論。
3. 1068 原先顯示中文話量和時段。1069、1070 在英文人物卡可讀到 Quiet、Normal、Chatty、Evening 與英文範例。1070 另在直播間驗證預設姓名，繁中顯示「觀眾」，英文顯示 Viewer。英文場的開始及結束文字為 Show started、Show ended，實際按鈕為 Build or repair the scene。繁中場的錄影狀態及按鈕為「錄影中」、「建立／更新直播場景」。實機沒有逐一製造每種故障，拒絕與錯誤分支見具名測試。
4. 兩版各兩場都先啟動專用測試 OBS，輸出限制為本機錄影。核對測試集合、空白 Scene、應用程式專用音源、隔離輸出目錄及推流關閉。每次開場前讓測試轉接器模擬切場逾時，真實讀到空白場景後不得發出新增輸出要求，四次均為零。未凍結 OBS。安裝版切至 QA236 直播頁，兩名本機替身、三輪、語音開啟，按「開始直播」或 Go Live，核對字幕、結束訊息及錄影狀態。

| 版本 | 場次 | 片長 | 非零 PCM 取樣 | 實機結果 |
|---|---|---:|---:|---|
| 1069 | 繁中 | 22.741 秒 | 857,844 / 2,178,944 | 安裝版開停錄影 |
| 1069 | 英文 | 56.234 秒 | 558,536 / 5,392,256 | 既有錄影保留，發現暱稱預設為中文 |
| 1070 | 繁中 | 22.717 秒 | 856,864 / 2,174,848 | 安裝版開停，OBS 寫檔時短暫提示確認停止，完成後自行解除 |
| 1070 | 英文 | 54.272 秒 | 558,774 / 5,205,888 | 確認 Viewer 與英文開收播。安裝版退出後 OBS 計時仍達 42 秒，由原測試程式確認並停止 |

[1069 軌道與雜湊](obs1069.tsv)及 [1070 軌道與雜湊](obs1070.tsv)均為每段啟停各一次、零推流、字幕事件和完整解碼通過。最終版兩段均為 H.264 1920×1080、AAC 48 kHz 雙聲道，依靜音區間各有三段發聲。1069 和 1070 兩輪均先退出測試 App 和 OBS，再還原原本的 1024（eae06e0）。核對簽章、41/41 份檔案、正式加密主檔摘要，OBS 各場分別有 9/12、11/12 份檔案與該場開始前相同，差異限視窗佈局及預覽縮放，還原後與最初 12/12 份逐位元組一致。沒有發布原始影片、設定或憑證。

```sh
ffprobe -v error -show_streams -show_format -of json "$file"
ffmpeg -nostdin -v error -xerror -i "$file" -map 0 -f null -
ffmpeg -nostdin -i "$file" -map 0:a:0 -af silencedetect=n=-45dB:d=1.2 -f null -
ffmpeg -nostdin -v error -xerror -i "$file" -map 0:a:0 -f s16le - | python3 -c 'import array,sys; a=array.array("h",sys.stdin.buffer.read()); print(max(map(abs,a)), len(a)-a.count(0), len(a))'
```

## 在獨立副本重跑

以下均從受測版 `macos/` 執行。將各次輸出分成不同日誌，分開記退出碼。Mac 的主要指令如下。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'UnknownExecutorTests|MemberRoster|MemberCard|WorkbenchModelTests|LoginScript|ArchitectureBudgetTests|LocalStateStoreTests|CLIPlatformTests|CLIExecutorRoutingTests|HeadlessDeskHostTests|WorkstationUsageTests|WorkstationHostTests|Workbench|HeadlessDeskHostTests|CallLedger|ModelCatalogLoaderTests|ArchitectureBudgetTests|Presentation|LiveOutputCompatibility|RecoveryTests|ProjectFlow|Member|LoungeStore|RoomStore|ArchitectureBudget|LocalizedUI|Backup|Workbench|OBS|ProjectOutputCompatibilityTests|BilingualPresentationTests|ModelCatalogLoaderTests'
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
```

Linux 及 Windows 皆經 SSH 到各自的測試目錄。以套件資訊、共用來源、測試、Packages 及 Scripts 建立快照，排除快取及 Apple 專用目標。比對兩份傳輸檔與來源清單雜湊。Windows 既有測試有失敗，需分開執行定向測試及列名步驟。

```sh
# Linux
swift package clean
swift test -j 5
swift test --skip-build --filter 'UnknownExecutorTests|ModelCatalogLoaderTests|MemberRoster|CLIExecutorRoutingTests|WorkstationUsageTests|WorkstationHostTests|HeadlessDeskHostTests|OBS|LiveShowEngineTests'
swift test list --skip-build > list.log
python3 Scripts/check-core-graph.py
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift build -j 5 -c release --target AIROOMCore
```

```powershell
# Windows，NTFS
$env:AIROOM_TEST_FILESYSTEM = "NTFS"
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test --skip-build --filter "UnknownExecutorTests|ModelCatalogLoaderTests|MemberRoster|CLIExecutorRoutingTests|WorkstationUsageTests|WorkstationHostTests|HeadlessDeskHostTests|OBS|LiveShowEngineTests"
swift test list --skip-build
```

## 反向驗證

[26 組逐案清單](reverse1070.tsv)提供實際程式檔、原文、替換文字、測試篩選、失敗斷言數、原因及復原結果。每次只改一處，每組先確認單一目標案例因預期斷言失敗，再恢復並確認同一個測試通過。編譯錯誤和沒有選到測試都不算。結束比對副本與正式樹的 Sources、Tests 相同。

| 組別 | 刻意改壞後要捕捉的行為 | 覆蓋 |
|---|---|---|
| A1–A3 | 解碼回退、可啟用未知程式、重設後原名遺失 | #224 存檔與人物卡 |
| A4–A7 | 直接送出消耗草稿、工作覆寫觸發查找、舊檔預設錯誤、查到別家的模型 | #224 呼叫與相容性 |
| B1 | 引擎改用 services.runner，兩個計數由 1 變 0 | #340 |
| C1–C5 | 中文進度、通知語言錯置、備份與記憶未翻譯、套用檔案數量錯誤 | #342 房間、工位、備份、成員 |
| C6–C7 | 直接顯示額度存檔文字、繼續按鈕名稱不一致 | #342 專案 |
| C8–C10 | 直播備註遺漏、OBS 按鈕名稱錯誤、VTS 遺失連接埠 | #342 直播與舞台 |
| C11–C12 | 進度未反映語言切換、未知程式被說成可用 | #342 及 #224 整合 |
| C13–C14 | 人員發言被誤翻、完成的對話被當成暫存文字 | #342 系統提示與原文 |
| C15 | 英文時段和範例回到中文 | #342 人物卡 |
| C16–C18 | 預設暱稱固定中文、介面預設值寫入模型原文、誤改同名助理 | #342 觀眾與主持人 |

重跑一組可從倉庫根目錄執行以下指令。此處示範 B1，改第一個引數可選其他組。執行時請確認日誌中的案例及失敗原因，不能只比較結束碼。

```sh
scratch="$(mktemp -d)"
git archive 51485a7 macos | tar -xf - -C "$scratch"
python3 - B1 "$scratch" <<'PY'
import csv, json, pathlib, subprocess, sys
key, folder = sys.argv[1:]
root = pathlib.Path(folder)
table = 'docs/verification/BPreflight224/reverse1070.tsv'
with open(table, encoding='utf-8') as f:
    row = next(x for x in csv.DictReader(f, delimiter='\t') if x['id'] == key)
path = root / row['source']
source = path.read_text()
original = json.loads(row['original_json'])
assert source.count(original) == 1
command = ['swift', 'test', '-j', '3', '--filter', row['filter']]
try:
    path.write_text(source.replace(original, json.loads(row['mutation_json'])))
    result = subprocess.run(command, cwd=root / 'macos')
finally:
    path.write_text(source)
subprocess.run(command, cwd=root / 'macos', check=True)
assert result.returncode == 1
PY
```

## 靜態複查與界線

- 檢查自 ef86440 起的 41 個產品來源與 16 個測試檔，檔案長度符合專案上限。WorkbenchModel 沒有增加方法或屬性。Core 與 Identity 無新增 UI 框架相依。
- 成員資料保存原值，執行端拒絕不可用狀態。觀察器與工作實例由同一來源提供。呈現邏輯由 Native 依事件和語言處理。除了上面已修的目錄查找與系統列，另核對工作覆寫、回寫、舊存檔、通知目的地、進度清除及外部錯誤資訊。
- 這些檢查沒有覆蓋所有可能的第三方後端和歷史版程式。GitHub Actions 的結果及其他人的複驗不計入我的本機統計。
