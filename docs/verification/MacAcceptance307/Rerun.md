# 同版重跑方式（#307）

使用繁體中文介面，測試目標為 [eae06e0](https://github.com/GangeWang/AI-Room-Native/commit/eae06e0af607225c64ec36f539264ab5722acfe6) 的 **0.6.0（1024）**。從包含本文的提交取得 [範本](fixtures)，用原提交建置 App。文件提交也會改變版號計數。先看[複審與初驗結果](README.md)，避免把自動化未見警告當成產品定論。

## 重建與離線檢查

在有完整 Git 歷史的 Mac 使用兩份獨立副本。第一份只用來建置原版並跑全量。第二份才加入測試範本。下列命令從包含本文的儲存庫根目錄開始，使用同一個 shell。

```bash
set -eu
umask 077
base=eae06e0af607225c64ec36f539264ab5722acfe6
repo="$PWD"
evidence="$repo/docs/verification/MacAcceptance307"
f="$evidence/fixtures"
tmp="$(mktemp -d /private/tmp/airoom-307.XXXXXXXX)"
git worktree add --detach "$tmp/clean" "$base"
test "$(git -C "$tmp/clean" rev-list --count HEAD)" = 1024
git -C "$tmp/clean" rev-parse HEAD:macos
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
# 讓封裝與測試使用同一個 Xcode 的 SDK，不更動系統設定
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
cd "$tmp/clean/macos"
python3 Scripts/check-core-graph.py
swift test -j 5 > "$tmp/mac.log" 2>&1
bash Scripts/test-headless.sh > "$tmp/headless.log" 2>&1
./Scripts/package-app.sh
```

核對 [Mac 全量與無畫面案例](../AccountProbes407/cases.tsv) 中的 `verified/mac`、`verified/headless` 欄，排除值為 `-` 的列。比對每行 XCTest 的完整類別、測試名稱和 passed、skipped 或 failed。兩組與定向測試有交集。

使用正式安裝版前，先核對原版本、正式加密存檔的 SHA-256，確保原 App 已正常退出。已有相同版本直接驗證。需要換版時先取得同意，在第一份的 macos 執行 `./Scripts/install-app.sh`，保留舊版供回復。用 `plutil -extract` 讀 Info.plist 中的 `AIROOMGitCommit`、`CFBundleShortVersionString`、`CFBundleVersion`，驗證 `eae06e0`、`0.6.0`、`1024`。用 `lipo -archs` 檢查三個執行檔、`codesign --verify --deep --strict` 檢查簽章，逐檔比對封裝與安裝目錄。

```bash
cd "$repo"
mkdir "$tmp/tests"
git archive "$base" macos AGENTS.md .github/workflows | tar -xf - -C "$tmp/tests"
cd "$tmp/tests/macos"
cp "$f/BuildSyntheticInputsTests.swift" "$f/Acceptance307ExecutorTests.swift" Tests/AIROOMCoreTests/
cp "$f/InstalledRecording236.swift" Tests/AIROOMNativeTests/
swift build --build-tests -j 4
q="$(mktemp -d /private/tmp/airoom-acceptance-ui.XXXXXXXX)"
QA279_UI="$q" QA307_CASE=qa-models swift test --skip-build --filter BuildSyntheticInputsTests
swift test -j 4 --filter "$(cat "$evidence/test-filter.txt")"
swift test --skip-build --filter 'ZCodeTests|ZCodeResumeTests'
install -m 700 "$f/fixture.py" "$q/fixture-claude"
install -m 700 "$f/fixture.py" "$q/fixture-codex"
touch "$q/events.tsv"
QA279_UI="$q" QA307_CASE=qa-recovery swift test --skip-build --filter BuildSyntheticInputsTests
```

檢查 [148 筆定向紀錄](cases.tsv)。其中 4 筆真實 CLI 需另跑。兩個替身共用一份程式，依檔名回覆。固定 session ID 為合成值。保留舊測試名稱 236、279、313、355 便於對照本機證據。

## 隔離輸入與 UI 自動化

參照 [A 段流程](../MacASignoff/Rerun.md)。每個測試家目錄都放在新建的 `$q` 下。`BuildSyntheticInputsTests` 只建立本輪資料，不啟動任何 App。每個目錄只能建立一次。再測時另外建立新的 `$q` 並重新放入兩個替身。不要沿用上次的加密資料、連線密碼或 PID。

- `qa-models` 的工作區只有合成 sample.txt。四個工位已按 [工位表](executors.tsv) 的 installed_token 填好指定草稿。先核對沒有訊息、附件、排程和自動閒聊。只有取得帳號與額度授權後才啟動工位送出測試。
- `qa-recovery` 含兩個替身、空白工作區、使用者 QARecovery307 及第一工位草稿 `seed307`。
- `qa-live` 含兩個替身、使用者 QA236、空白草稿與本機錄影設定。只在錄影前準備，將下節同一組一次性密碼透過環境變數傳入。以下命令假設目前 shell 的 `obs_password` 已有非空的一次性值，勿列印或寫入版本庫。

```bash
QA279_UI="$q" QA307_CASE=qa-live AIROOM_OBS_QA_PASSWORD="${obs_password:?}" \
  swift test --skip-build --filter BuildSyntheticInputsTests
```

這三種資料都關閉更新檢查、VTS、語音及成員身體工具。原始 1024 初驗由母本延伸三個家目錄，公開範本現在能分別產生同等輸入。備份位元組數會受目錄長度及當次資料影響，依同一輪的摘要與內容判定。

只在測試程序設定 `CFFIXED_USER_HOME` 指向該輪新家目錄，保留原 HOME。先用相同環境的 Foundation 讀 `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)`，確認解析後僅指向測試家目錄的 Library/Application Support。這個設定不會隔離所有家目錄存取或鑰匙圈。遇到非預期路徑、符號連結、正在執行的實例或正式存檔摘要變動就停下。

從對應家目錄啟動 `/Applications/AI Room Native.app/Contents/MacOS/AIROOMNative` 並傳入 `-ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO`。核對唯一程序 PID、執行檔、合成身分、視窗焦點及測試主檔。每次重開都要重新核對。授權提示由操作者在 Mac 上完成。AttachUI 遇到意外系統視窗時會中止，避免由預設處理器決定權限。

用 XcodeGen 與 XCUITest 逐步附加該 PID。每一步先設定 `pid`（當下驗過的數字）、`step`（下表或下節中的 .inc 檔名，含副檔名）。以下命令為每一步建立新測試專案。測試目錄與結果只留本機。

```bash
xc="$(mktemp -d "$tmp/ui.XXXXXXXX")"
mkdir "$xc/UITests"
cp "$f/project.yml" "$xc/"
python3 - "$f" "$pid" "$step" "$xc" <<'PY'
from pathlib import Path
import sys
f, pid, step, xc = sys.argv[1:]
folder, target = Path(f), Path(xc)
assert pid.isdigit() and int(pid)>0
assert step in {p.name for p in folder.glob("*.inc")} - {"UICommon.inc"}
body = "" if step == "live.inc" else (folder/"UICommon.inc").read_text()
body += (folder/step).read_text()
src = (folder/"AttachUI.swift").read_text().replace("__PID__",pid)
src = src.replace("__BODY__",body.replace("__LABEL__",target.name))
(target/"UITests"/"Acceptance313UI.swift").write_text(src)
PY
(cd "$xc" && xcodegen generate && xcodebuild -project Acceptance313.xcodeproj \
  -scheme Acceptance313 -destination 'platform=macOS,arch=arm64' \
  -parallel-testing-enabled NO -derivedDataPath "$tmp/DerivedData" \
  -resultBundlePath "$xc/check.xcresult" test)
```

## 還原與退出警告

| 步驟 | 操作及預期 |
| --- | --- |
| `backup.inc` | 啟動後確認主檔以 AIROOM1 開頭，手動備份，正常退出。保留唯一手動備份的 SHA-256。 |
| 僅在 App 已退出後 | 核對測試主檔與手動備份都已加密。將隔離目錄中原主檔另存，在原位置新建 `state.aesgcm`，內容為 `SYNTHETIC-UNREADABLE-279`，無換行，24 bytes。 |
| `cancel-step.inc` | 重啟後核對停止寫入、手動備份停用、選取唯一的手動備份、預覽、先備份再恢復、取消覆蓋。填 `draft307`，確認只在記憶體、磁碟仍是原 24 bytes。 |
| `edit-confirmed-checkdraft.inc` | B、C 輪若顯示「先完成選字」，以 ⌘Return 確認。切換頁面後草稿仍在，沒有組字提示。A 輪只觀察到組字中文字。 |
| `edit-confirmed-quitcheck.inc` | B 輪首次快捷鍵約一秒未見警告，斷言失敗。此檔為後續選單對照。從 App 選單退出，核對警告，按 Escape，草稿保留。 |
| `edit-shortcut-quitcheck.inc` | C 輪先以注音派送一次 ⌘Q，每次等 0.25 秒再取樣，最多 20 次。未見警告才切 ASCII 再送一次。檢查警告、取消後草稿和原輸入來源。 |
| `again.inc`、正常退出、重開後 `reopen.inc` | 再次選擇、確認覆蓋，應見 `seed307`，解除只在記憶體限制，手動備份 SHA-256 相同且保留兩份不可讀資料。 |

[退出觀察](quit.tsv) 的 C 輪只要求其中一次出現警告才會通過整個測試。複審要看 `QUIT307` 各筆輸出，不能只看綠燈。建議再用兩個獨立的同狀態樣本，各自先測一種輸入來源，記錄焦點、組字提示、警告時間、取消後草稿。另用實體鍵盤交叉確認。1024 已有實體鍵盤和鍵碼對照，見[複審結論](README.md#412-複審結論)。

## 四個真實執行器

取得授權後才在第二份副本的 macos 目錄執行 `AIROOM_LIVE_VTS=0 AIROOM_LIVE_CLI=1 swift test --skip-build --filter Acceptance307ExecutorTests`。對照 core_token，去除頭尾空白後應完全一致。正式版另在 qa-models 上跑 `send-models.inc`，重開後跑 `models.inc`。每位成員僅一筆回覆，允許單一尾端 LF，草稿應空白。ZCode 只跑離線案例。

## OBS 本機錄影與設定追查

1. 參照 [OBS 本機操作](../Delivery286/Rerun.md#obs)。只在既有 QA 環境與授權下進行。檢查 OBS 未執行、4455 與 4467 未被使用、已啟用 WebSocket 驗證、沒有錄影或推流，確認 QA 輸出目錄。原設定檔及場景集合均為 `Untitled`，測試用 `AI Room QA 65` 和 `AI Room QA Voice 65`。不符合先停。
2. **這是首輪缺的證據**。每次啟動前和完全退出後，都將 OBS 設定目錄的 `user.ini`、`global.ini`、`plugin_config/obs-websocket/config.json` 及 `basic` 下所有 .ini、.json 的相對路徑與 SHA-256 分別存檔。比較新增、刪除及變更。若有差異，僅在本機檢查遮蔽後的欄位。首輪只有總數，Claude 後續以舊摘要定位了 JSON 排序差異。逐檔不同時另用 `jq -S` 排序比對內容。
3. 每輪使用新的一次性密碼。qa-live 的 liveStage.obs 設 enabled、notes 為 true、output 為 `record`、port 為 4467，password 使用該密碼。liveShow 設 topic 為 QA236、maxTurns 為 8、turnDelaySeconds 為 4。實測以 LaunchServices 啟動 OBS，傳入 `--disable-shutdown-check`、`--websocket_port 4467`、`--websocket_password` 與一次性值、`--websocket_ipv4_only`。參數可能出現在日誌，僅在可信網路下執行。
4. 在第二份副本的 macos 目錄執行 `swift test --skip-build --filter InstalledRecording236`。僅對該程序指定 `AIROOM_OBS_QA_PORT`、`AIROOM_OBS_QA_PASSWORD`、`AIROOM_OBS_QA_RECORDINGS`（專用錄影目錄）與 `AIROOM_OBS_QA_ARTIFACT`（新的輸出檔前綴）。等監看測試建立 `.ready` 檔後，在正式版 qa-live 視窗執行 `live.inc`。只從 AI Room 開始與停止本機錄影。核對節目場景、背景、字幕、OFF AIR、開始與停止各一次，推流零次。
5. 等監看測試完成，確認回復原場景及設定檔選取。正常退出測試 App 和 OBS，檢查連接埠已關閉、正式存檔摘要與輸入來源未變。核對 [兩段錄影](recordings.tsv) 的格式和時長。新錄影內容會變，SHA-256 僅供驗證原檔。用 `ffprobe -v error -show_streams -show_format FILE.mkv` 和 `ffmpeg -v error -xerror -nostdin -i FILE.mkv -map 0 -f null -` 完整檢查。勿公布錄影、原始日誌、設定或密碼。

完成後回儲存庫根目錄，確認驗證副本中沒有需要保留的變更，再以 `git worktree remove "$tmp/clean"` 移除乾淨副本。保護本機證據，避免將含憑證或測試狀態的資料帶進 PR。
