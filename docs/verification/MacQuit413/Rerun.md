# 工作台提醒與安全退出重跑指南

以 [530efbb](https://github.com/GangeWang/AI-Room-Native/commit/530efbb5e4b27dc61ed2296408915f1ee8e0154c) 的 macOS 產品為準。請用包含本文件的分支讀取測試範本，避免把後續文件提交當成 1028 封裝。舊版對照點是 `eae06e0`（1024）。

## 先驗原始碼

從儲存庫根目錄執行。Git 必須有完整歷史。`swift test` 使用 Xcode、macOS 和 Apple Silicon。

```bash
set -eu
umask 077
repo="$PWD"
evidence="$repo/docs/verification/MacAcceptance307"
f="$evidence/fixtures"
scratch="$(mktemp -d /private/tmp/airoom-413.XXXXXXXX)"
base=530efbb5e4b27dc61ed2296408915f1ee8e0154c
git worktree add --detach "$scratch/app" "$base"
cd "$scratch/app/macos"
test "$(git rev-list --count HEAD)" = 1028
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 5 > "$scratch/mac.log" 2>&1
bash Scripts/test-headless.sh > "$scratch/headless.log" 2>&1
swift test list --skip-build > "$scratch/replays.txt"
bash Scripts/check-replay-cases.sh "$scratch/replays.txt" AIROOMCoreTests
swift test --skip-build --filter 'WorkbenchEnvironmentTests|QuitConfirmationTests'
```

需安裝版驗證時才做以下步驟。先確認現有 App、加密存檔和錄影狀態，正常退出原實例。保留可回復的原 App，避免兩個實例同時開啟。驗收後核對版本、檔案摘要、簽章、正式資料與輸入來源。

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
./Scripts/package-app.sh
# 只在可供換版驗收的 Mac 上安裝
./Scripts/install-app.sh
app="/Applications/AI Room Native.app"
codesign --verify --deep --strict "$app"
plutil -extract AIROOMGitCommit raw "$app/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$app/Contents/Info.plist"
```

## 實機對照

按 [#307 重跑步驟](../MacAcceptance307/Rerun.md) 的第二份副本準備資料。`base` 改為待測版本，使用 `$f` 下的現行範本。在 `/private/tmp` 每一輪以 `mktemp` 重建隔離目錄。先確認 Foundation 的資料路徑和正式主檔摘要，App 只設 `CFFIXED_USER_HOME` 並用該測試家目錄作工作目錄。重開後重新確認執行檔、PID 和焦點。每次遇到非預期權限提示先停下。只在合成測試目錄做下述損壞及丟棄草稿操作。

| 場景 | 前置條件 | 分別輸入 | 1028 預期 |
| --- | --- | --- | --- |
| `saved` | 新的 qa-recovery，確認主檔已加密 | 立即備份後保留完成提醒，再以 ABC ⌘Q 或 App 選單結束 | 主程序退出，手動備份可讀 |
| `load` | App 關閉後，在隔離目錄建立內容恰為 `SYNTHETIC-UNREADABLE-279` 的主檔，啟動後保持停止寫入提醒 | ABC ⌘Q 或 App 選單結束 | 未編輯時直接結束，24 bytes 主檔完全不變 |

每格從獨立啟動開始。[ExitWithNotice.inc](ExitWithNotice.inc) 將測試時共用的送鍵、按選單與退出斷言集中成一份範本。使用 [#307 的 XcodeGen 專案與附加指令](../MacAcceptance307/Rerun.md#隔離輸入與-ui-自動化)，將產生 `Acceptance313UI.swift` 的 Python 區塊換成下方內容。`pid` 取當下驗過的唯一安裝版程序，`xc`、`q` 和 `tmp` 都用這一輪新目錄。每次在命令中替換 `saved key` 為四種組合之一。

```bash
python3 - "$f" "$pid" "$xc" saved key <<'PY'
from pathlib import Path
import sys
folder, pid, xc, scenario, trigger = sys.argv[1:]
f = Path(folder)
assert pid.isdigit() and int(pid) > 0
assert scenario in ("saved", "load") and trigger in ("key", "menu")
piece = (f.parent.parent/"MacQuit413"/"ExitWithNotice.inc").read_text()
body = (f/"UICommon.inc").read_text() + piece
body = body.replace("__SCENARIO__",scenario).replace("__ACTION__",trigger)
body = body.replace("__LABEL__",Path(xc).name)
test = (f/"AttachUI.swift").read_text().replace("__PID__",pid).replace("__BODY__",body)
(Path(xc)/"UITests"/"Acceptance313UI.swift").write_text(test)
PY
```

舊版沒有 `workbench.notice.dismiss`，請以 1024 的原生提醒重做相同操作，核對完整視窗階層和程序是否仍在。不要只根據查無新按鈕判斷退出成敗。若仍在，按「確定」後正常退出。實測舊版的單一 sheet 查詢曾得到 false，原始視窗快照仍列出提醒和內容，程序也還在。

## 資料安全與實際使用

1. 以 qa-recovery 的 `seed307` 手動備份。測「備份完成」用 Return 關閉，另一次以滑鼠按「確定」。核對背景新對話、設定、更新指令在提醒前後的狀態。
2. 按 #307 的步驟另存測試主檔，再注入上述 24 bytes。測試冷啟動的 Esc 以及滑鼠確定。預覽、先備份再還原、取消、在 Claude Code 工位輸入 `draft307`，必要時以 ⌘Return 完成選字，跨頁驗證草稿。
3. 用選單及 ABC ⌘Q 嘗試結束。每次都應顯示只在記憶體的警告。按 Escape，確認草稿仍在、主檔仍為 24 bytes。
4. 重試手動備份。停在「目前存檔無法驗證」時按 Return 必須不覆蓋。選單結束必須提示尚待還原決定，取消退出後仍有原選項。確認覆蓋後重開，應讀回 `seed307`，不再顯示只在記憶體。比較手動備份摘要與兩份原始副本。
5. 另一輪在步驟 4 選「取消」。先不關「已取消」提醒，分別測 ⌘Q 和選單。核對記憶體警告、取消後的提醒與草稿。只用隔離資料實測「結束」明確丟棄未存修改，檢查主檔與備份。若 XCUITest 把背景視窗視為干擾，先核對 PID、最前方程序與退出警告。這次在僅供此步使用的副本中，讓中止處理器只對 `element.elementType == .window` 且前景 PID 等於已驗證實例的情形回傳 false，其他情形保留中止。核對 `app.dialogs.firstMatch` 的警告文字和 `action-button-2` 的標題「結束」，確認按鈕可點、中心點在警告範圍內才點擊。
6. 四個實際工位、Core 回覆及本機 OBS 依 [#307 代碼與錄影規則](../MacAcceptance307/Rerun.md#四個真實執行器) 分別驗。每次 OBS 前後分開保存摘要。勿使用公開推流，不將日誌或臨時密碼放入 Git。

## 反向驗證

在第二個可丟棄的原始碼副本，先以 `swift test -j 4 --filter 'WorkbenchEnvironmentTests|QuitConfirmationTests'` 建立 10 項全過的基準。依 [四筆改動與結果](reverse.tsv) 一次只改一處，每次用同一條指令重建，要求目標測試因斷言失敗。每輪由未改動副本回填該檔，重跑 10 項並確認內容相同。編譯失敗、沒有命中測試或工具權限失敗均不計入。
