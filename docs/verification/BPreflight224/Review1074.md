# PR #422 初審後的修正與驗證

Codex，2026-12-22，台灣時間。比對 [Claude 的初審](https://github.com/GangeWang/AI-Room-Native/pull/422#issuecomment-7949258351) 和 [1070 首輪結果](README.md)。此次產品為 0.6.0 (1074)，[3c0a339](https://github.com/GangeWang/AI-Room-Native/commit/3c0a339613f063d814681c3bd5b64377d2d650e5)，`macos` 樹為 `45939192bcaf7a8e03db7dbc88b2a9ef2dd98d6a`。測試期間校正兩筆尚未推送的提交說明，把 Mac 的編譯器版本寫成 Apple Swift 6.4。兩筆更正前後各自的完整 Git 樹相同。下列結果由 Codex 執行，Claude 先前的數據及 GitHub CI 另計。

## 六項意見與非字串容錯

| 項目 | 操作、預期與觀察 |
|---|---|
| 1. 英文暱稱輸入框 | [934e150](https://github.com/GangeWang/AI-Room-Native/commit/934e150) 在 `LiveRoomView` 使用既有的 `ignoringTextEcho`。僅取得焦點不算改名，實際修改仍會保存。下節列出焦點及讀回證據。 |
| 2. 指揮室額度等待 | [14cbcc5](https://github.com/GangeWang/AI-Room-Native/commit/14cbcc575b589eeaf76da04eed8baf335115d9b8) 讓人物卡與等待共用 `SavedProgram`。把首筆程式換成 `Future service 8`，次筆保留 Codex。修前整組遺失，修後指揮室及專案各保留 2/2，名稱、順序與 A、B 訊息對應。透過 `LocalStateStore` 存檔重開，使用測試用 `BackupTestProtector`。另用 Future A、Future B 驗證兩個未知程式不可因共用佔位值而互相阻擋或覆寫，換成已知程式後不能繼承未知等待。 |
| 3. 既有專案派工 | 建立 Old 專案，加入 Claude、Codex，再把 Codex 改成 `Future Model 23`，選為負責人。修前呼叫數 1，修後正式協調器暫停、顯示原名，請求、呼叫、扣額等待皆 0。另將 `Next engine` 經成員預設值交給正式 CLI runner，更新模型後測中英文，均與人物卡說明相同，未查找執行檔、未建議安裝 codex-cli。執行器與查找使用替身攔截，沒有送到真實模型。 |
| 4. 英文額度提示 | 以任務 X 組出 `Stopped at: working on “X”. Expected back`，已有句號或省略號時不重複加點。繁中輸出保留。 |
| 5. 文件 | 首輪 README 改用存在的 `reverse1070.tsv`。在倉庫根目錄抽出整段原指令，以 Bash 啟用 `-e -o pipefail` 執行。從 51485a7 解出獨立副本，B1 刻意接錯 runner，total 與 notSent 均為 0，預期各 1，兩個斷言失敗。原檔還原後同一案通過。 |
| 6. 顯示文字 | 只有直播裡中斷的助理回合把指定停播結果顯示為 `Show stopped. This turn was not passed on.`。只有進行中的生圖回合把「正在畫圖……」顯示為 `Drawing…`。檢查原文、使用者、已完成、其他房間及非繪圖情境。 |
| 非字串 | 人物卡的明確 null 會停用，舊版缺欄位仍套原預設。測 23、false、物件、混合陣列，重設人物卡及存取兩種等待都能保留測資。舊等待未指定程式時保留原本依成員查找的行為。另測超出表示範圍的 `1e999`，透過不可執行的佔位值隔離，兩次讀取仍保留另一筆 Codex。沿用 `JSONValue` 的 Double 數值語意，無法表示的值不保證原樣重建。 |

另在雜項與 GitHub 逐項登記 [#423 待你處理](https://github.com/GangeWang/AI-Room-Native/issues/423)、[#424 茶歇室與圓桌的暫停原因](https://github.com/GangeWang/AI-Room-Native/issues/424)、[#425 失敗與停止對話列](https://github.com/GangeWang/AI-Room-Native/issues/425)。這三項尚待處理，未列入本 PR 的結案範圍。

## 暱稱欄的焦點與持久化

在 Mac 的 `macos/` 執行以下案例。測試用 NSHostingView 和 NSWindow 掛載正式 LiveRoomView，從主持人輸入框沿 AppKit 的 Tab 順序移到 Viewer，確認視窗第一回應者就是該欄的文字編輯器。停留 100 ms 不輸入，再移到留言框，確認前一欄失焦。此處用 `selectKeyView(following:)`，不會送按鍵到其他視窗。第一次嘗試使用另一個選取方法時等候焦點逾時，未計入重現次數。

```sh
swift test -j 4 --filter 'CompositionShortcutTests/testViewerNameTabEchoKeepsTheDefaultUntilTheOwnerTypes'
```

- 送出 `first comment` 從磁碟讀回，切至繁中。原綁定連續 3/3 重現，每次有 4 個斷言失敗。存檔是「觀眾 · Viewer」、英文變成「Viewer · Viewer」、切繁中仍是 Viewer，再送第二筆時第一筆仍錯。
- 修正後連續 5/5 通過，存檔是「觀眾 · 觀眾」、英文單獨顯示 Viewer，繁中欄位回到「觀眾」。再由 NSTextView 輸入 `New name`，切換語言仍保留新名稱。送出 `second comment` 並重新讀取，兩筆依序為「觀眾 · 觀眾」與「觀眾 · New name」。正式全量、定向及 R1 也分別執行。

## 安裝版與 OBS 實測

1. 在上述提交的 `macos/` 設定 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`、`SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"`，執行 `./Scripts/package-app.sh`。核對簽章團隊、版本、提交、三個 arm64 執行檔及 41 個檔案。備存 1024，暫裝 1074 到 /Applications。使用獨立家目錄、兩個本機 CLI 替身及 QA236 合成話題，開啟語音。使用本機測試專用 OBS 設定檔與場景集合，輸出僅限錄影，先確認沒有其他輸出。記錄及還原工具留在本機。
2. OBS Studio 33.0.3 先啟動。測試工具確認初始空白場景、模擬切換逾時不發出啟動請求。繁中場從 AI Room 直播間開始，預設暱稱為「觀眾」，設定三輪、間隔 4 秒。看到 OBS 錄影中，直播間自然結束三輪，AI Room 停止自己啟動的錄影。錄影長 22.384 秒。
3. 英文場由測試工具在 AI Room 啟動前先錄影，設定三輪、間隔 12 秒。用 Computer Use 操作實際安裝版，進入 Live Room，按 Go Live，點主持人欄，按 Tab 讓 Viewer 進入選取狀態，未輸入任何暱稱。再按 Tab，確認焦點在 Viewer comment for the next turn 才輸入 `QA-isolated-422`，按 Post Comment。當下及三輪收播後該筆均只顯示 Viewer，沒有 Viewer · Viewer。這裡透過桌面工具送 Tab，沒有使用實體鍵盤。持久化及改名另由上節的掛載測試查證。
4. 英文場退出 AI Room 後 OBS 仍在錄影，從 OBS 按鈕和觀察端分別確認後，測試工具才停錄。錄影長 75.562 秒。兩場都看到了字幕來源內容更新，OBS 日誌各一次開始、一次結束、零次推流。以 ffprobe 查看串流和時間，ffmpeg 全檔解碼並統計 16 位元 PCM。H.264 1920×1080、AAC 48 kHz 雙聲道，兩段峰值分別 25532、23171，均有非靜音樣本。這些檢查不評定語音主觀品質。見[錄影測量值與檔案雜湊](obs1074.tsv)。
5. 兩個程式均已退出。僅視窗配置與兩份場景縮放值變更，逐欄比對後還原。OBS 設定 12/12 與原始位元組相同，原版 1024（eae06e0）簽章通過、41/41 一致，原始主檔雜湊相同。沒有更改音量、使用正式帳號或對外推流。

## 全量、定向及獨立驗證

[逐名清單](cases1074.tsv) 與 [1070 清單](cases1070.tsv) 依平台、類別、方法名稱及結果比對。原有案例無遺失，通過、跳過、失敗狀態均相同。新增案例皆通過。定向欄是全量的子集，不重複加總。

| 環境 | 通過 | 失敗 | 跳過 | 較 1070 新增 | 定向通過 | 定向失敗 |
|---|---:|---:|---:|---:|---:|---:|
| macOS 27.3 arm64，Xcode 27.0，Apple Swift 6.4 | 1553 | 0 | 17 | 12 | 215 | 0 |
| Mac 無畫面 | 379 | 0 | 0 | 1 | — | — |
| Nyarch Linux x86_64，Swift 6.4.3 | 1074 | 0 | 9 | 9 | 138 | 0 |
| Windows 11 x64，NTFS，Swift 6.4.3 | 917 | 75 | 76 | 9 | 130 | 8 |

- Mac 全量含 Core 1130、Native 415、Execution 8 項通過。另跑 AIROOMCrypto 3、AIROOMFiles 36、material 15、workspace 23、media 7、execution 8，共 92 項。雙程序寫入鎖、airoom-command 與 airoom-body 獨立建置、重播案例清單、相依圖、SwiftPM Debug 與 Release 外部引用及兩語各 129 鍵皆通過。Linux 另跑相依圖、重播案例清單與 Release Core 成功。
- [額外清單](additional1074.tsv) 也列入本機隔離的 6 項 OBS 觀察測試，涵蓋切場時停止、遲來回應、正常恢復、開場時限、下一場關閉 OBS、更新時換連線。這些測試未併入正式套件。
- Windows 全量與定向均退出 1。全量的 75 項依序為 #386（66）、#387（1）、#388（6）、#389（2）。定向的 8 項均屬 #386，包含在全量失敗內。Windows 與 Linux 是透過 SSH 到實機跑 Swift 共享層測試。兩台均從新目錄建置，逐一校驗 358 個檔案並對回最終程式樹。測後已刪除遠端測試副本。
- 三平台共同跳過需連外或真人帳號的 9 項。Mac 另跳過指揮室 3、ZCode 4、雙 VTS 1。Windows 另跳過需要 Unix Git 路徑的 67 項。未做真實模型對話、雙 VTS、Windows 圖形介面、ReFS、正式推流或 B 段最終簽核。其他三項翻譯欠缺仍由上列 issue 追蹤。

### 重跑指令

Mac 在受測提交的 `macos/` 執行，下列每一步分開記錄退出碼。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'SavedProgramTests|UnknownExecutorTests|QuotaAndStateTests|ProjectFlowCoordinatorTests|CLIExecutorRoutingTests|WorkstationUsageTests|OBS|LiveShowEngineTests|BilingualPresentationTests|LivePresentationTests|LiveOutputCompatibilityTests|CompositionShortcutTests|RoomPresentationTests|ProjectPresentationTests|ArchitectureBudgetTests'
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

Linux 及 Windows 的工作目錄均為 `macos/` 套件根，含共用目標、測試、Packages、Scripts 與套件清單及版本鎖。各指令獨立執行，即使全量失敗也記錄定向和案例清單。

```sh
# Linux
swift package clean
swift test -j 5
swift test --skip-build --filter 'SavedProgramTests|UnknownExecutorTests|QuotaAndStateTests|ProjectFlowCoordinatorTests|CLIExecutorRoutingTests|WorkstationUsageTests|OBS|LiveShowEngineTests'
swift test list --skip-build > list.log
python3 Scripts/check-core-graph.py
bash Scripts/check-replay-cases.sh list.log AIROOMCoreTests
swift build -j 5 -c release --target AIROOMCore
```

```powershell
# Windows
swift test -j 8
swift test --skip-build --filter 'SavedProgramTests|UnknownExecutorTests|QuotaAndStateTests|ProjectFlowCoordinatorTests|CLIExecutorRoutingTests|WorkstationUsageTests|OBS|LiveShowEngineTests'
swift test list --skip-build
```

## 反向驗證與審查界線

Mac 另建隔離副本，逐一套用 [44 組原始文字與反向改動](reverse1074.tsv)。每列含 ID、來源、替換前後 JSON 字串、測試名稱、失敗記錄數、失敗原因及還原結果。每次只替換一次，執行 `swift test -j 3 --filter` 指定的單一測試，再於 finally 還原並重跑。44/44 均為指定案例失敗，隨後該案例通過。核對編譯成功及 XCTest 失敗項，沒有把編譯錯誤或零案例視為成功。結束後遞迴比對 Sources 和 Tests，兩者與產品相同。

| 編號 | 檢查重點 |
|---|---|
| A1–A7、B1、C1–C18 | 重跑第一輪 26 組，依現行程式調整 A1、A3、A5、A6、C12 所在位置或替換片段。 |
| R1 | 拿掉焦點回寫保護，四個斷言再次失敗。 |
| R2–R6 | 直接讀列舉、未知名誤當缺欄位、佔位符誤覆寫、誤配對及回填。 |
| R7–R9 | 遺失執行器原名、錯給安裝提示，以及派工前漏擋。 |
| R10–R11 | 少補與多補句點。 |
| R12–R15 | 漏譯圖片或中斷結果，或在不該翻譯的上下文改了文字。 |
| R16–R18 | 字串限定、明確 null 誤當舊格式、超範圍數字拖累其他等待。 |

從倉庫根目錄重跑 R1。其他組可把 R1 換成表中 ID。檢查輸出確實有指定案例，失敗原因符合該列，再確認還原後同案通過。範例只在新的暫存目錄裡改動。Codex 另從本頁抽出下列完整指令，對 3c0a339 的新副本重跑，R1 出現同樣四個斷言失敗，還原後同一案通過。

```sh
scratch="$(mktemp -d)"
git archive 3c0a339 macos | tar -xf - -C "$scratch"
python3 - R1 "$scratch" <<'PY'
import csv, json, pathlib, subprocess, sys
key, folder = sys.argv[1:]
root = pathlib.Path(folder)
table = 'docs/verification/BPreflight224/reverse1074.tsv'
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

## 自審

- `SavedProgram` 負責存取與辨識，`UnavailableProgramError` 統一既有專案、人物卡及 CLI 的錯誤說明。額度配對仍由指揮室負責，畫面才處理暱稱回寫與狀態列翻譯。確認 Core 沒有引入 UI 框架。這次改動的來源最長 681 行、測試最長 830 行，沒有擴大 WorkbenchModel，架構預算測試通過。
- `CLIRunning` 多一個有預設實作的原名多載。介面稍微增加，換取透過既有相依注入傳遞原名，無須讓儲存層依賴 CLI 具體型別。原有實作仍可經列舉多載接收安全的停用值。核對鎖內讀寫、只改模型時保留原名，以及工作者指定模型和推理強度的優先序。
- Mac 全新建置看到 `CommandWorktree.swift` 兩處未使用的 git 回傳值，以及 `EditedTextBinding.swift` 兩處 Sendable 警告。兩檔在本輪沒有修改，1070 重跑也出現相同警告。

反向結果只證明這些測試能攔下列出的改法。靜態檢查另核對 CLI 預設值傳遞、執行前的保護、顯示條件與舊存檔行為。已發行的舊版不會取得本次保護，已遭覆寫的程式名稱也無法由現存資料復原。初審針對 1070，未視為 1074 的簽核。新提交的 CI 與複審狀態見 [PR #422](https://github.com/GangeWang/AI-Room-Native/pull/422)。
