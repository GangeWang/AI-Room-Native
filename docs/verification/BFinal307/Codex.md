# #427　Codex 獨立複驗與 I4、I9 正式補測

［驗證 Codex 2026-12-24 00:19 +08:00］依 [#307](https://github.com/GangeWang/AI-Room-Native/issues/307)、[#308](https://github.com/GangeWang/AI-Room-Native/issues/308)、[#372](https://github.com/GangeWang/AI-Room-Native/issues/372) 執行。Mac 實機是簽章版 0.6.0（1080，[e84350c](https://github.com/GangeWang/AI-Room-Native/commit/e84350ceff257a93d7d61411d5d7c2b27b356dc9)）。六項測試在 [138ed49](https://github.com/GangeWang/AI-Room-Native/commit/138ed49b30226a8d131d8f17d5174d3396514578) 納入，與 1080 比對 `macos/Sources`、`macos/Packages`、套件清單和版本鎖均無差異。文件及 TODO 署名另提交。

**結論**　六個正式案例、十組反向和兩場追加錄影都通過。兩道原先靠其他檢查掩蓋的退步，現在能直接測到。未發現產品新增錯誤。Windows 既有失敗、實機操作例外與未測項目列在下方。這份署名記錄 Codex 做過的驗證，保留原有的 [Claude 首輪紀錄](README.md)，由 Claude 另行複審本次新增內容。GitHub CI 以 PR 最新提交的檢查為準。

## 新增的六項

前兩項放進既有 Core 測試類別，Mac 無畫面套件也會執行。後四項在 [DraftPersistenceTests.swift](../../../macos/Tests/AIROOMNativeTests/DraftPersistenceTests.swift)。以下是每案的輸入、預期與實際通過的條件。

| 條目 | 測試 | 實測 |
|---|---|---|
| I9 | [ChatDraftBookTests](../../../macos/Tests/AIROOMCoreTests/ChatDraftBookTests.swift) / testFirstRecoveryPauseCancelsAnAlreadyScheduledSave | 用 DraftTestClock 確認 800 ms 工作先存在。第一次暫停時應立即移除，強制觸發舊時鐘後仍為 saved。 |
| I4 | [QuotaAndStateTests](../../../macos/Tests/AIROOMCoreTests/QuotaAndStateTests.swift) / testSuspendedBestEffortSaveDoesNotRaiseAnErrorOrTouchTheFile | 不可編輯、只能在記憶體編輯兩種狀態下，persist 保持安靜、明確 saveArchive 拋錯。檔案位元組不變。 |
| I9 | testRestoreQuestionCancelsTheLiveEditorsPendingSave | 掛載正式 ChatView，NSTextView 輸入 pending，確認已有真實排程。進入不可讀確認時原 DispatchWorkItem 已取消，排程器清空。等待 1.3 秒仍未動主檔、原始副本和備份。取消後只留記憶體，重試還原後再等 1.05 秒，磁碟草稿為 baseline。 |
| I9 | testLiveEditorPersistsTheDraftAfterTheDelay | 同一套編輯器輸入 save this，排程未執行時主檔不變，工作正常完成後可讀到新文字，沒有呼叫模型。 |
| I4 | testWritesStayBlockedThroughTheRestoreQuestionAndCancellation | 實際從還原問題進入停寫及取消兩階段，核對寫入、附件、成員圖片、備份、匯出和刪除均受阻。完成還原後再驗相同入口可用。 |
| I4 | testSuspensionBlocksWritesEvenWhenTheFileIsReadable | 以可正常讀取的合成檔分別重做兩種停寫狀態。確認入口本身就會拒絕，排除因下游解碼失敗造成的假通過。 |

Mac 原生案例的預設計時器用唯讀 Mirror 觀測，限單一測試輔助函式。這保留產品封裝及既有依賴注入，沒有增加 Core 公開介面。若私有的 scheduler 或 next 改名或改型，需同步調整該輔助函式。正式版本直接檢查取消，避免把測試機排程壓力當作產品錯誤。I4 共用同一組斷言，另用成功寫入作正向對照。靜態核對本次只新增測試及文件，沒有引入 Core 的 UI 相依，沒有擴大 WorkbenchModel。測試檔均在專案預算內。

## 逐案比對

以下是正式整合後由 Codex 執行的結果。[1651 筆逐名資料](codex/cases.tsv)分開記錄全量、定向及反向前後正向結果。以 [首輪清單](cases.tsv)為基準，每個既有案例在同一平台都還在，結果相同。定向是全量子集，未重複計入。

| 平台 | 通過 | 失敗 | 跳過 | 新增通過 |
|---|---:|---:|---:|---:|
| macOS 27.3 arm64、Xcode 27.0、Apple Swift 6.4 | 1630 | 0 | 17 | 6 |
| Mac 無畫面 | 389 | 0 | 0 | 2 |
| Nyarch Linux x86_64、Swift 6.4.3 | 1108 | 0 | 9 | 2 |
| Windows 11 x64 NTFS、Swift 6.4.3 | 951 | 75 | 76 | 2 |

- Mac 補測六項全過，另有[六個套件與模組的 92 項](codex/additional.tsv)、雙程序鎖、兩個獨立 CLI、重播清單、依賴圖、SwiftPM Debug 與 Release 兩語各 129 鍵、版本鎖檢查。兩台遠端各 375 個檔案與本地雜湊核對，定向各 20 項通過。
- Windows 全量退出 1。失敗分布為 #386（66）、#387（1）、#388（6）、#389（2）。首次日誌傳輸中斷，捨棄部分檔案，重新取回並核對遠端 SHA-256。再以同版程式執行 `swift test --skip-build`，兩次逐案結果相同。
- 共用跳過 9 項連外或需明確啟用的案例。Mac 額外跳過指揮相關 3、ZCode 4、雙 VTS 1。Windows 另有 67 個需 Unix Git 固定路徑的案例。四個真實執行器的短碼另列，沒有把全量跳過改為通過。
- 對照 [I1–I21 與候選 I22–I24](../../../invariants.md) 的[81 筆對照](codex/invariants.tsv)。正式版原有 75 筆加 6 筆本輪案例。Mac 81 過，Linux 44 過、37 不適用，Windows 41 過、2 敗、1 跳、37 不適用。Windows 的 I16 和 I17 在 #386 各有一筆失敗，I24 另跳過一筆指揮室取消案例。

## 反向驗證

先核對六個案例全部有執行，逐次只改隔離副本的一處，要求指定測試實際失敗，還原後重跑相同篩選，最後比對來源目錄。準備副本時有一次測試檔未複製完成，零案例被預檢拒絕，未計入。重新比對來源與測試後，十組全都抓到，37 筆 XCTest 失敗紀錄。逐組還原後共 13 次測試執行通過，最後再一起跑六項也全過。

[十組正反向清單](codex/reverse.tsv)列出原文、替換片段、篩選、失敗原因、失敗方法和還原結果。這裡的數字為斷言失敗筆數，不是獨立缺陷數。

| 組別 | 反向改動與實際失敗原因 | 失敗 | 還原通過 |
|---|---|---:|---:|
| I9timer | 拿掉取消，時鐘和主畫面都還留著待存工作 | 3 | 2 |
| I9call | 還原入口略過 suspend，實際計時器未取消 | 2 | 1 |
| I9flush | 移除回呼的停寫檢查，離開時仍處理草稿 | 2 | 1 |
| I4silent | 拿掉 persist 外層檢查，底層擋住寫入卻多出錯誤提示 | 6 | 3 |
| I4save | 兩種顯式儲存沒有拋錯，檔案改變 | 6 | 1 |
| I4image | 不該寫入的人物圖片成功匯入 | 4 | 1 |
| I4file | 工位附件誤入磁碟 | 4 | 1 |
| I4backup | 多出備份 | 2 | 1 |
| I4delete | 測試備份遭刪除 | 4 | 1 |
| I4export | 不應產生的匯出檔出現 | 4 | 1 |

初次核對 1080 另有 [33 組獨立改動](codex/initial-reverse.tsv)。32 組造成測試失敗，I9 第一層漏取消時，回呼還能攔下寫檔，原本九個相關測試都過。額外只移除 I4 外層檢查時，49 個相關測試也過。這兩項正是本次補測動機。對照 #426 的舊測試，移除舞台啟動、已有直播間的開播檢查仍各過 7、17 項。換回 #427 的兩個 I12 案例後，兩處分別有 1、3 筆斷言失敗，還原後再過。初次的測試名稱與斷言數未混入本次統計。

## 1080 安裝版驗收

以下為 Codex 在同一台 Mac 獨立操作的結果。依 [重跑方式](Rerun.md) 另建合成資料、一次性密碼和錄影。使用 Computer Use 操作安裝版，桌面工具派送按鍵，沒有聲稱真人實體按鍵。

### #307 與 #308

1. QARecovery307 的工位先保留 seed307，建立手動備份再正常退出。隔離主檔改成無換行的 `SYNTHETIC-UNREADABLE-279`（24 位元組）。重開出現停寫提示，備份與匯出停用。預覽手動備份後嘗試還原，出現目前存檔無法驗證。取消後進入只在記憶體。
2. 工位輸入 draft307，往返圓桌，內容保留。⌘Q 與選單結束都提示遺失，分別用 Esc、取消返回。確認輸入法為注音後再送兩次 ⌘Q，各在首次取樣時看見警告，取消仍保留草稿。這裡驗證注音輸入來源，沒有要求文字正在組字。恢復 ABC。
3. [22 列控制項](codex/buttons.tsv)逐頁核對。在直播間填 QA308，停寫時嘗試開始仍未開播，可儲存後同一主題能開播。指揮室使用獨立空白 Git 專案，填目標後按建立，提示無法儲存。專案內 25 個檔案及替身請求紀錄都沒有變化。
4. 第二次還原等待確認時 ⌘Q 另提醒還在等決定，取消退出後原問題仍在。上述停寫步驟逐次核對主檔雜湊和 24 位元組長度。確認覆蓋後讀到 seed307，重開相同。原手動備份與兩份不可讀副本均比對一致。
5. 再以新家目錄讓已載入的 1080 保持開啟。工位輸入 I9Draft49Saved，自動存檔後才備份。還原第一層確認時換入測試用不可讀檔，取消後輸入 I4Draft49MemoryOnly。切頁、退出警告、試按附件、傳送、備份與匯出，均未改掉主檔。約每 20 ms 取樣，88.944 秒內主檔長度、修改時間和摘要都沒變。確認還原後得到 I9Draft49Saved，未混入只應留在記憶體的內容。改為 I9Draft49AfterRestore，重開讀回新草稿。內部計時器狀態另經上述原生測試觀察。
6. 用四個既有執行器，各執行一次 [Core 短碼案例](../MacAcceptance307/fixtures/Acceptance307ExecutorTests.swift) 和一次 [工位預填草稿](../MacAcceptance307/fixtures/BuildSyntheticInputsTests.swift)。Core 在測試副本執行 `AIROOM_LIVE_CLI=1 swift test --skip-build --filter Acceptance307ExecutorTests`。工位只按一次傳送，確認每位只回覆一次且重開草稿空白。下列兩欄均精確回覆相同短碼。

| 執行器 | Core | 安裝版工位 |
|---|---|---|
| Claude Code | QUARTZ-3071 | LIME3071 |
| Codex | MINT-3072 | MINT3072 |
| DeepSeek Harness | PEAR-3073 | PEAR3073 |
| Antigravity | CEDAR-3074 | PLUM3074 |

### #372

- 依發行頁摘要核對 [macos-v0.6.0 的 937](https://github.com/GangeWang/AI-Room-Native/releases/tag/macos-v0.6.0) 及簽章團隊。舊版在獨立位置執行，從開檔面板加入 67 位元組文字附件並送一則訊息到本機替身，留下 keep937。
- 1080 讀到原訊息、回覆、附件和草稿。未見新的鑰匙圈授權要求。改為 keep937b 後正常退出再開，草稿及加密主檔都在，沒有明文主檔。103 位元組的附件密文雜湊不變。沒有列出或讀取使用者金鑰。
- 用產品的 PortableExportCodec 與 AppleExportCryptography 開啟合成匯出檔，確認附件原文逐位元組相同，草稿為 keep937b。第二份新家目錄輸錯密碼遭拒，正確密碼先預覽兩則訊息。兩階段 3233 位元組的目的端主檔摘要均未變，確認後的自動備份等於匯入前主檔。重開仍有原對話、附件和草稿。兩個家目錄使用同一台 Mac 的裝置金鑰。

### OBS 與還原界線

- OBS Studio 33.0.3、合成話題 QA236、本機替身、語音開、VTS 關，均從 AI Room 控制本機錄影。共三批各兩場，[每段測量與雜湊](codex/recordings.tsv)中 initial 是首輪獨立複驗，focused 是 I4 與 I9 追加操作，formal 是六項正式納入後的重跑。
- formal 兩輪後手動收播 11.750 秒，三輪自然收播 22.656 秒。每場各一次開始和停止、零推流。停錄等待結束後開播鍵恢復，字幕來源更新。ffprobe 確認 H.264 1920×1080、AAC 48 kHz 雙聲道，ffmpeg 全檔解碼與非靜音 PCM 檢查通過。第 4 秒抽幀見主題、背景及聊天室。確認音軌有訊號，未評定語音品質。
- **首輪操作例外**　切換到舊版時，桌面自動化曾意外另啟使用日常目錄的安裝版，造成加密主檔重新寫入。發現後立即停止該實例，未向日常檔案送入合成訊息或附件。未取得雜湊符合該輪測前的副本，無法證明寫入前後內容相同。這是驗收隔離失誤，不能將該輪列為日常主檔無變更。
- 後兩批各自先備存、獨立試還原並限制測試實例存取日常資料。各批結束時核對所有受監測檔案的內容摘要、大小和修改時間，均與各自測前相符。原安裝版 1024 簽章及 41/41 檔案、OBS 設定 12/12、原輸入來源均還原，測試程序和連接埠已關閉。這兩批結果無法回推首輪的日常主檔內容。
- 沒有執行 ZCode 真實帳號、雙 VTS、公開推流、另一台 Mac 的匯入、Intel Mac、Windows 圖形介面、ReFS 或實際斷電測試。原始影片、實機私有設定與原始日誌不放入公開倉庫。

## 如何重跑

從獨立的 138ed49 副本進入 macos 目錄。每步記錄自己的退出碼。需要 XCTest 逐案名稱才能比對，本次遇到零個案例時直接拒絕計入。

```sh
# Mac
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5 --filter 'DraftPersistenceTests|ChatDraftBookTests/testFirstRecoveryPauseCancelsAnAlreadyScheduledSave|QuotaAndStateTests/testSuspendedBestEffortSaveDoesNotRaiseAnErrorOrTouchTheFile'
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

Linux 在獨立目錄用 `swift test -j 5`，Windows 在 NTFS 用 `swift test -j 8`，各自編譯共用目標。兩邊另外執行下列定向及清單。初次 Linux 複驗另依 core-linux.yml 執行 12 步，包含 Release Core、重播與版本鎖。

```sh
swift test --skip-build --filter 'MemoryOnlyEditingTests|ChatDraftBookTests|StorageStatusTests|QuotaAndStateTests'
swift test list --skip-build
```

如需重現反向結果，從包含本文件的倉庫根目錄執行下列指令。只在新建副本內變動。已從本頁直接抽取下列指令重跑 I9timer，兩案都先失敗、還原再通過。將 I9timer 換成表中的其他 ID 可單獨複驗。逐案看斷言與表中原因是否一致，不能只看回傳碼。

```sh
scratch="$(mktemp -d)"
git archive 138ed49 macos AGENTS.md .github/workflows | tar -xf - -C "$scratch"
python3 - I9timer "$scratch" <<'PY'
import csv, json, pathlib, re, subprocess, sys
key, root = sys.argv[1:]
package = pathlib.Path(root) / 'macos'
with open('docs/verification/BFinal307/codex/reverse.tsv', encoding='utf-8') as f:
    row = next(x for x in csv.DictReader(f, delimiter='\t') if x['id'] == key)
source = package / 'Sources' / (row['source'] + '.swift')
original = source.read_text()
before, after = (json.loads(row[k]) for k in ('from_json', 'to_json'))
assert original.count(before) == 1
expected = {item.replace('/', '.') for item in row['filter'].split('|')}
def run():
    p = subprocess.run(['swift', 'test', '-j', '5', '--filter', row['filter']],
                       cwd=package, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(p.stdout)
    hits = re.findall(r"Test Case '-\[[^.]+\.([^ ]+) ([^\]]+)\]' (passed|failed|skipped) [(]", p.stdout)
    return p.returncode, {a + '.' + b: v for a, b, v in hits}
try:
    source.write_text(original.replace(before, after))
    bad = run()
finally:
    source.write_text(original)
good = run()
assert bad == (1, dict.fromkeys(expected, 'failed'))
assert good == (0, dict.fromkeys(expected, 'passed'))
PY
```
