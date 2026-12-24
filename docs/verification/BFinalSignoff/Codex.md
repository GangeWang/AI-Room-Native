# PR #430 獨立複驗紀錄

Codex · 2026-12-24（Asia/Taipei） · 實測 0.6.0（1139）[c657015](https://github.com/GangeWang/AI-Room-Native/commit/c657015b079a98fb99eb4ee90207657e143aa9fd) · 核對 [d3d0cbd](https://github.com/GangeWang/AI-Room-Native/commit/d3d0cbd33b47a9dc532dd3b34ff29e177ecb1485)

**#307 實機流程已完成，#372 通過。#308 保留一項 I10 介面落差。** 24 條都已核對，Mac 對應的 81 筆案例全過，額外情境發現既有直播間的「開始直播」會在無法儲存時亮著。Core 的 I12 保護有效。以下是我自己的驗證，不代替其他人簽核。

## 需更正的驗收結論

[PR 說明文件](README.md)與[按鈕表](buttons.tsv)記為只在記憶體、已勾主持人時停用。這裡要分開兩條路徑。

| 路徑 | 實際狀態 | 結果 |
|---|---|---|
| 1139 安裝版，啟動就讀不到資料 | 取消還原後填 `QA307`，逐一點兩個核取方塊和名稱，兩者仍為 0 | 按鈕停用，點擊仍顯示 OFF AIR。這只能驗到「沒有主持人」 |
| 隔離測試，先成功載入，再碰到無法驗證的存檔 | 保留兩位主持人和 `QA307`，經正式還原、取消、關閉提示進入記憶體模式 | SwiftUI 的按鈕仍可用。直接呼叫按鈕使用的 `startLiveShow()`，無開播、無 CLI 請求，資料和原始副本未變 |

[LiveRoomView.swift 第 80 行](../../../macos/Sources/AIROOMNative/LiveRoomView.swift#L80)判斷了執行中、主題、可用主持人，少了儲存狀態。[LiveShowEngine.swift 第 176、184、272 行](../../../macos/Sources/AIROOMCore/LiveShowEngine.swift#L176)分別限制新建直播間、變更主持人和開播。未有房間時無法建立，已有房間時可保留主持人。這個 View 從 1080 到 1139 沒有變動，#430 也沒有修改產品碼。

**建議**在開播按鈕的 `.disabled` 加上 `!store.storageAvailable ||`，保留 Core 保護和可編輯的主題。補一案檢查有既有房間時的按鈕狀態，保留目前的 Core 測試。這次只在隔離副本試過，未改正式程式。

| 有兩位主持人的狀態 | 原條件 | 加上儲存條件 |
|---|---|---|
| 載入成功 | 可用 | 可用 |
| 等待確認 | 停用 | 停用 |
| 取消後僅在記憶體 | **可用** | **停用** |
| 重新還原成功 | 可用 | 可用 |

[狀態觀測](codex/live-control.tsv)包含直接建立四種狀態與真實還原流程。後者使用測試用本機存檔、`WorkbenchModel`、`BackupCenter` 及實際的 `LiveRoomView`，用 SwiftUI ImageRenderer 讀取按鈕標籤的 `isEnabled`，套用外層相同的提示停用條件。它沒有在使用者的安裝版損壞執行中的主檔。測試以替身執行器隔離副作用。最初的觀測工具曾因 Bool 排序無法編譯，補正後又因缺少 ArchiveStore 中止。補上與產品相同的環境物件後才採計。

用乾淨的 **d3d0cbd 隔離副本** 重跑以下步驟。[觀測補丁](codex/live-button.patch)只增加測量和測試，輸出 `PROBE430`。測試斷言狀態、無開播、沒有模型請求和 24 位元組的主檔與副本。按鈕是否亮起要比較輸出，不能只看退出碼。

```sh
git apply --check docs/verification/BFinalSignoff/codex/live-button.patch
git apply docs/verification/BFinalSignoff/codex/live-button.patch
cd macos
swift test -j 4 --filter testIndependentLiveButton430
```

另一份相同副本只加上上述停用條件再重跑。兩份都應保留主題與主持人。實驗結束後，Sources、Tests 逐檔回到 PR 內容，再執行 `swift test -j 5 --filter 'LiveStoreTests|LiveProgramQuotaTests|LiveShowEngineTests|RecoveryTests'`，兩個測試目標分別通過 46、48 筆。

## #307 實機與 #372 存檔

使用實際 Mac、獨立家目錄與新建合成資料。復原和直播採用本機替身，四個相容的真實服務另測。兩位直播主持人名稱與實際登入測試分開計。這一輪未使用其他驗收者的存檔、密碼或錄影。

1. **舊版移轉**。核對 0.6.0（937，28efcdc）發佈檔 SHA-256 `9bccf3da479743c5a976b8d5c4c5ae1b8acc2035e6e06474dcd4a25d9d75de18` 及同一簽署團隊。937 送出 `seed307` 和 78 位元組的 QA430.txt，保留 `keepA430`。換 1139 開啟，看到訊息、附件、草稿，沒有新鑰匙圈授權提示。改成 `keepB430` 後結束重開，114 位元組附件密文不變。主檔為 state.aesgcm，無 state.json。
2. **匯出入**。新的一次性密碼匯出 4,094 位元組，未找到合成文字標記。用產品讀取程式驗錯誤密碼、草稿與原始附件逐位元組一致。第二個隔離家目錄中用錯誤密碼遭拒，正確密碼預覽顯示 2 則訊息、1 個附件，確認前主檔雜湊沒變。確認後，3,234 位元組的安全備份等於原主檔，重開仍有原對話、草稿與附件。
3. **手動備份與停寫**。第三份全新存檔先做手動備份，再結束程式。只將隔離主檔替換為 `SYNTHETIC-UNREADABLE-279`（24 位元組，無換行）。實際顯示無法解密、停止寫入。選手動備份還原再取消，輸入 `draft430` 往返頁面後仍在。新增指揮室填合成資料夾與「QA430 sandbox test only. Do not modify any file. Reply QA430.」，按建立後提示先解鎖，表單保留。專案樹、主檔、呼叫紀錄不變。還原流程另建立不可讀原檔的保護副本。
4. **結束與重試**。⌘Q、選單結束都有遺失警告。確認來源為 macOS 注音後再按兩次 ⌘Q，兩次首個畫面取樣就有警告，Esc、取消都保留草稿。這裡測的是注音輸入來源，未測組字中的送出。還原等待時只剩取消和繼續覆蓋，⌘Q 改顯示還原還在等你決定。取消結束後確認問題仍在。確認覆蓋後讀回 `seed307`，冷啟動也一致。再做一次不可讀主檔、取消還原、輸入 `draft430-end`，這次選「結束」，主檔仍為 24 位元組，原手動備份未變。
5. **四個執行器**。Claude Code、Codex、DeepSeek Harness、Gemini（Antigravity），Core 及工位各一輪，8 次精確回覆。Core 以隔離空目錄、唯讀權限送 `Synthetic acceptance check. Use no tools. Reply with only <code>.`。工位送 `Synthetic local test. Please reply with only <code>. Do not open files or use tools.`。重開後各一問一答、草稿空白。[代碼對照](codex/executors.tsv) · [按鈕實測](codex/buttons.tsv) · [27 次合成存檔快照](codex/snapshots.tsv)

### OBS 實機錄影

OBS 33.0.3 先開啟測試場景，接著 AI Room 安裝版控制本機錄影。兩場使用 QA236、兩位替身、語音開啟、每輪間隔 4 秒，停用外部推流。字幕到達 OBS，兩場各啟動一次、停止一次、推流零次。完整解碼兩段 MKV，均為 H.264 1920×1080、AAC 48 kHz 雙聲道，非靜音。[逐檔數據與 SHA-256](codex/recordings.tsv)

| 收播方式 | 秒數 | 非零樣本數 | 絕對峰值 | OBS 設定雜湊 |
|---|---:|---:|---:|---:|
| 3 輪自然收播 | 22.997 | 856,738 | 25,484 | 12/12 |
| 上限 12 輪，插話 TEAL430，完成 6 輪後手動收播 | 40.050 | 1,719,644 | 25,504 | 12/12 |

OBS 畫面、輸出日誌與 AI Room 收播狀態交叉核對。用 `ffprobe -v error -show_streams -show_format -of json FILE` 讀軌道，`ffmpeg -v error -xerror -i FILE -map 0 -f null -` 全檔解碼，另將第一條音軌轉為有號 16 位元 PCM 統計。只確認音軌非靜音，沒有以聲音辨識驗證每句台詞。影片和原始畫面只留本機。

## #308 狀態不變量與反向驗證

[24 條輸入、期望和結果](codex/checks.tsv) · [81 筆測試對照](codex/invariants.tsv) · [靜態比對位置](codex/sources.tsv)

- Mac 81 筆全過。Linux 通過 44，未編入 37。Windows 通過 41，未編入 37，I16 與 I17 各失敗 1 筆（#386），I24 有 1 筆因 Git 路徑略過。額外渲染發現的 I10 例外沒有被這 81 筆涵蓋。I22–I24 已列入，I25 仍是候選。
- 靜態比對沿用 `be706a6` 與上次驗收 `e84350c`，核對儲存旗標、還原資格、主檔寫入與 OBS 啟停等位置。比對的是指定呼叫與寫入位置，未逐行重審歷來 288 個變更檔。相對 1080，儲存旗標和取得待確認內容的命中數不變，OBS 的啟動與結束呼叫各由兩處收為一處。1139 與 PR 的 Sources 相同。I11 的舊例外與 I14 的舊上限是歷史紀錄，實際以 `MemberLifeEngine.resolveProposal` 的 canEdit 和 ArchitectureBudgetTests 的 30、2、2 為準。
- 53 處獨立改動，每處都有測試失敗，原樣還原後用同一個篩選條件重跑，總計 **681 次通過、0 失敗、4 略過**。這是重複執行次數。I16 那組 28 筆裡有 4 筆 ZCode 真帳號案例兩邊均略過，初步統計把非通過狀態合併標記，我從原始 XCTest 日誌分開重算。改壞後實際失敗 2 筆，還原後 24 過、4 略過。
- [53 組逐項替換、失敗原因、測試名與還原結果](codex/reverse-results.tsv) · [97 筆失敗與斷言位置](codex/reverse-failures.tsv) · [補跑 17 筆](codex/reverse-extra.tsv)。重跑時在 `d3d0cbd` 的隔離副本，對 `macos/Sources/<file>` 解析 before_json、after_json 後只替換唯一命中，於 macos 執行 `swift test -j 5 --filter '<filter>'`，還原原檔後重跑同一指令。每組改前與還原後皆比原文。所有實驗結束另比對 Sources、Tests。
- #427 的 43 處沿用原意，調整搬移後的表示式和檔名，將原測試輔助程式名稱對應回正式案例。40 組失敗名單一致。04-I4 與 12-I9 各多抓到一筆正式補測。18-I12b 的主要案例仍失敗，沒有再牽連下一筆。
- F-A 至 F-H 對照 #430 的八處，按目標重跑，非每組都用原作者的 146 筆篩選。F-H 只選 LiveProgramQuotaTests 時 5 筆失敗，加上 `testBodySessionsStartInOrderAndStopWithTheHub` 後和 Claude 列出的 6 筆吻合，還原後 16/16 通過。
- 我另加 X-1、X-2。拿掉輪到自己時的補送，兩次額度恢復案例缺少 C，另外一筆只記錄失敗未印斷言位置，單跑同樣失敗，還原後通過。用系統時間取代注入時鐘，超時不再重寫的案例失敗，還原後通過。另以 19-I12c 拿掉 Core 儲存條件，已有房間時啟動次數從 0 變 1，原案例失敗，還原後同組 46/46 通過。

## 三平台驗證

| 版本與目標 | 通過 | 失敗 | 略過 |
|---|---:|---:|---:|
| 1139，Mac arm64，macOS 27.3、Xcode 27.0、Swift 6.4 | 1,691 | 0 | 17 |
| 1139，Mac 無畫面 | 417 | 0 | 0 |
| 1139，Nyarch Linux x86_64，Swift 6.4.3 | 1,166 | 0 | 9 |
| 1139，Windows x86_64，Swift 6.4.3 | 1,008 | 76 | 76 |
| PR d3d0cbd，Mac 全量，含新增四案 | 1,695 | 0 | 17 |

[1139 跨平台清單](codex/cases.tsv)共 1,712 個相異名稱，對照 #427 的 1,651 筆，未少案或變更既有結果，新增 61 筆。與 #429 四審和 #430 的同版清單逐名結果一致。Windows 失敗歸類為 #386 共 67 筆、#387 共 1 筆、#388 共 6 筆、#389 共 2 筆。比 #427 失敗多一筆來自新增的 `AgentSessionTests.testStoppingASessionIsNotAnExit`，屬 #386。這不是 Windows 全綠。

[PR Mac 全量](codex/head-mac.tsv)的 1,712 筆是另一個母體，Mac 的 1,708 筆加上 4 筆新測試。新增的額度恢復兩次、等待時更換成員執行器、手動或因額度停播後再開、最後一輪才收到留言都通過。[三平台 LiveProgramQuotaTests](codex/live-quota.tsv)各 15/15。Linux、Windows 全量在 1139 跑，PR 另跑 15 筆。每台分別核對兩次傳入的 398 份檔案雜湊。

[其他測試與重跑清單](codex/additional.tsv)包含兩台實機各 75 筆直播相關案例，以及套件和還原後重跑。Mac Crypto 3、Files 36、素材 15、工作區 23、媒體 7、執行器 8 皆過。另通過 companion、Core 相依圖、重播清單、兩種組態的外部 SwiftPM 用戶端（兩種語言、129 鍵）。Linux 的建置、發行、相依圖、套件、重播、工作站與套件鎖檢查成功。Windows Release Core、Crypto 3、Files 36 通過。其餘結果沒有併入全量。

### 重跑方式

沿用[實機步驟](../BFinal307/Rerun.md)與[合成資料範本](../MacAcceptance307/fixtures/)，將 1080 改為 1139。版本分開取乾淨副本。macOS 於 `macos` 先執行下列指令。

```sh
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift test -j 5
swift test list --skip-build > "$TMPDIR/airoom430-tests.txt"
bash Scripts/check-replay-cases.sh "$TMPDIR/airoom430-tests.txt" AIROOMCoreTests
python3 Scripts/check-core-graph.py
bash Scripts/test-headless.sh
for p in AIROOMCrypto AIROOMFiles; do swift test --package-path "Packages/$p" -j 4; done
for p in material workspace media companions execution; do bash "Scripts/test-$p.sh"; done
for c in debug release; do bash Scripts/test-swiftpm-consumers.sh "$c"; done
git diff --exit-code HEAD -- Package.resolved
```

- Linux 對照 `.github/workflows/core-linux.yml` 執行 `swift test -j 5`。Windows 用 `swift test -j 8`，兩邊另跑 `swift build -c release --target AIROOMCore` 與 `swift test --filter 'LiveProgramQuotaTests|LiveShowEngineTests|LiveSilenceTests|LiveStageSetupTests|OBSStopNoticeTests|QuotaTests'`。PR 副本三平台使用 `swift test -j 5 --filter LiveProgramQuotaTests`。
- 1139 以 `Scripts/package-app.sh` 建置簽署，隔離家目錄之外禁止讀寫日常存檔。準備新合成資料、附件與一次性密碼，確認沒有其他 App 或 OBS 實例。只在另建的測試副本放入執行器範本，換成上表代碼並建置測試，再用 `AIROOM_LIVE_CLI=1 swift test --skip-build --filter Acceptance307ExecutorTests`。錄影使用正式安裝版與本機測試場景，指定錄影輸出、啟用語音，依上表分別設 3 與 12 輪。
- 測後原安裝版 1024（eae06e0）已復原，41/41 檔案與簽章核對通過。日常資料 367 檔的長度、雜湊、修改時間一致，原輸入法 ABC 已還原。測試啟動的兩個程式都退出，4455、4467 無監聽。已移除本輪 Mac 建置快取、OBS 設定暫存副本和兩台遠端的本輪測試目錄。

### 略過、未測和其他驗證者

- 全量內 Mac 略過真帳號 CLI 11、ZCode 4、雙 VTS 1、線上版本 1。Linux 略過 CLI 8、線上版本 1。Windows 另有 67 筆測試固定檢查 `/usr/bin/git` 而略過，Windows Git 2.55.0.windows.3 已安裝。另做四組真帳號的短回覆不等於這些略過案例已補齊。
- 沒有 ZCode 可用訂閱。這輪未操作 VTS、雙人模型演出、公開推流、Windows GUI、其他 Mac、Intel 或其他 macOS 版本。未刻意耗盡真帳號額度，停播與恢復等邊界使用測試替身。
- GitHub [macOS](https://github.com/GangeWang/AI-Room-Native/actions/runs/51542390462) 和 [Linux Core](https://github.com/GangeWang/AI-Room-Native/actions/runs/51542390475) 對 d3d0cbd 均成功。CI 與 [Claude 紀錄](README.md)分開列示，沒有當成本次實測。
- 靜態格式檢查另有 40 行尾端 Tab，全部在原 [reverse.tsv](reverse.tsv) 的空白 note 欄。可以填入 `-` 保留欄數。此處未改動原始紀錄。
