# 無畫面工位的啟動、還原與跨呼叫端驗證

[HeadlessDeskHost](../../macos/Sources/AIROOMCore/HeadlessDeskHost.swift) 是 AIROOMCore 對外的工位入口。Mac App 與無畫面端共用 [LaunchSequence](../../macos/Sources/AIROOMCore/LaunchSequence.swift) 的載入與復原順序、[StateRecovery](../../macos/Sources/AIROOMCore/StateRecovery.swift) 的指揮室中斷規則，以及 [DeskSession](DeskSession.md) 內的草稿和還原前備份。測試只提供[單一成員的轉接器](../../macos/Tests/AIROOMCoreTests/CoreReplayHost.swift)、執行器替身、合成存檔及時鐘。

## 接入順序

1. 在主執行者上為每個開啟的工作區保留一個宿主。傳入 `LocalStateStore` 和 `CLIRunning`。若同一工作區還有其他工作、OBS 或記憶提案，傳入共用的 `ActivityState` 及即時讀取 `obsShowInProgress` 和 `proposingMemory` 的閉包。不可把建立時的值當成永久狀態。
2. 初始化只發出一次背景讀檔。等 `isLoaded` 後再檢查 `initialLoadError` 與 `storage`。完成讀取嘗試仍可能無法寫入。無畫面端不自動啟動視窗、帳號查詢、排程或指揮室工作。
3. 用 `observeWillChange` 接收變更前通知，保留回傳的解除閉包。回呼內能讀到舊值，操作完成後重新讀取目前狀態。每個訂閱者可單獨解除。
4. 按成員呼叫 `setDraft(_:for:)` 更新完整輸入，使用者編輯時另呼叫 `draftChanged(_:)` 排入 800 毫秒儲存。送出、停下、加入與移除附件、封存與重開話題都走同一份工作階段。切換畫面時保留宿主。
5. 先看 `canRestore`，呼叫 `restore(from:)` 時會再檢查工作狀態。若產生 `unverifiedCopy`，先由使用者選擇 `confirmRestore()` 或 `cancelRestore()`。等待期間的另一個還原來源不能覆蓋原問題。確認時若忙碌，保留待確認副本。取消後僅能在記憶體編輯，允許重試。

| 狀態 | 呼叫端可觀察的結果 |
| --- | --- |
| `.saved` | 可以寫入。完成工作後可還原，還原前的安全副本含待存草稿 |
| `.unavailable` | 尚未完成載入、讀檔失敗或正等待還原確認。損壞檔案保持原始位元組。沒有儲存位置時也無法還原 |
| `.memoryOnly` | 取消未驗證還原後，修改留在本次工作階段。不能對損壞檔寫入或送出工位請求 |

Windows 貢獻者可先用[固定 16 點資料](../../macos/Tests/Fixtures/desk-replay.json)和[共用案例](../../macos/Tests/AIROOMCoreTests/DeskReplayTests.swift)比對狀態、送出、重複拒絕、停止及還原。不要以錯誤訊息文字判斷是否可操作。後續 #282、#283 接上跨房間及直播流程，#235、#236、#237 做同版 Mac 全量驗收，再由 #279 規劃 12 驗收所有主要流程。共用 Core 的非 Apple 平台建置與 Windows 換核另行處理。

［調整 ZCode 2026-12-19 21:12 +08:00：#286 規劃 18 PR 2 起，共用案例和 `FakeCLIRunner` 在 `AIROOMCoreTests` 也有一份逐位元組相同的檔案，`CoreReplayHost` 搬進 `AIROOMCoreTests`。Core 宿主的 16 點重播因此是 `AIROOMCoreTests.DeskReplayTests` 的正式測試，Linux 的整套 `swift test` 和 Linux CI 都會跑；Mac 的 `AIROOMNativeTests.DeskReplayTests` 照舊走 `MacReplayHost`，名稱不變。兩份檔案由 `ArchitectureBudgetTests` 比對，不同就失敗。`test-headless.sh` 改從 `AIROOMCoreTests` 複製，用途剩 Mac 的連結檢查。］

［補充 ZCode 2026-12-19 22:14 +08:00：需要全部房間的無畫面呼叫端改用 [`WorkstationHost`](WorkstationHost.md)（#286 規劃 18 PR 3a）。它有茶歇室、圓桌、專案、指揮室、直播、排程和全部中止，`canRestore` 直接讀自己的直播和記憶提案，所以不需要這裡的 `obsShowInProgress`、`proposingMemory` 閉包。只要工位的呼叫端和 `CoreReplayHost` 繼續用 `HeadlessDeskHost`。］

## 重跑與實測

Codex 於 2026-12-15 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4 測試 [d55bc12](https://github.com/GangeWang/AI-Room-Native/commit/d55bc12b7d95f34fc9f6a969ea0b4f6af3cadf7e)。基底為 [76bfd6a](https://github.com/GangeWang/AI-Room-Native/commit/76bfd6aa48ca414ce9126de356b504ca60fc5a80)。以下從專案根目錄執行，未設定外部實機選項。

```bash
cd macos
swift build --build-tests -j 5
swift test --skip-build --filter 'HeadlessDeskHostTests|DeskReplayTests|LaunchSequenceTests|CommandRoomHubTests|CommandRoomStoreTests|DeskDraftCoordinatorTests|DeskEngineTests|DeskStoreTests|ChatDraftBookTests|BackupCenterTests|RecoveryTests|ArchitectureBudgetTests|WorkbenchSharedStateTests|WorkbenchCLIInjectionTests|CodexPDFTests|StateObservationTests|SharedStateBridgeTests|WorkstationRuleTests'
swift test --skip-build
bash Scripts/test-headless.sh
```

| 套件 | 結果 |
| --- | --- |
| Mac 全量 | 1,006 項，989 通過、17 既有跳過、0 失敗。原 1,000 項逐名維持原結果。新增五個宿主測試和一個共用重播 |
| 專項 | 145 項全過，含在全量內。確認檔案行數、WorkbenchModel 成員預算、Core UI 匯入限制及四個共用啟動案例 |
| 獨立重播 | 5 項全過。乾淨的臨時 SwiftPM 套件只含 Core 和測試資料，不建置桌面 App 或 Apple PDF 目標 |
| 外部 Release 呼叫端 | 另一個 SwiftPM 套件以本機套件相依只連結 AIROOMCore，未使用 `@testable`。建立合成 Codex 話題，送一次工作，執行時還原被拒、取消次數為零，成功完成後解除訂閱並還原到原草稿 |
| 連結檢查 | `otool -L` 未直接連結 SwiftUI、AppKit、Combine 或 PDFKit。仍見 Foundation、CoreFoundation、AVFAudio、CoreGraphics、CryptoKit、ImageIO 和 Security，#286 繼續追蹤 |

### 新增案例

[Core 測試](../../macos/Tests/AIROOMCoreTests/HeadlessDeskHostTests.swift)的實際結果如下。

| 案例 | 合成輸入與預期，均通過 |
| --- | --- |
| A　訂閱 | 載入前輸入不生效。兩個訂閱者在變更前讀取舊草稿和工作狀態。第一個解除兩次，第二個仍能收到事件，第二個解除後不再通知 |
| B　缺少儲存位置 | 注入 nil。收到一次錯誤、原錯誤可查，不能還原、不查帳號或安裝呼叫觀察者 |
| C　指揮室 | 空房間清單、執行中指揮室及一筆工作。啟動和還原各自補一間茶歇室，保留指揮室與工作 ID，狀態分別轉為暫停與中斷，記下結束時間 |
| D　待確認 | 損壞主檔和兩份不同備份。第一次要求還原後，換來源與編輯被擋下。分別開啟指揮室、OBS 與記憶提案時，確認不消耗副本、不改主檔，解除後回到原題 |
| E　多成員 | Codex 話題有訊息及一份文字附件。待存期間封存、再開啟，重讀正確 ID 與草稿，移除附件後磁碟清空該選取，Claude 的草稿未改 |
| F　[兩端共用工作中還原](../../macos/Tests/AIROOMNativeTests/DeskReplayTests.swift#L281) | 讓合成請求停在等待結果的階段，直接呼叫還原，確認存檔不變、沒有取消或重送。回覆完成後再還原，回到 initial，訊息清空 |

原本四項重播仍逐欄核對 [16 個固定檢查點、799／800 毫秒儲存、設定及初始房間](DeskReplay.md)。第 5 個檢查點是固定 JSON 的第 5 筆，與新增的第 5 個 XCTest 案例不同。

## 隔離副本的反向驗證

從 Git 根目錄執行，故意改錯工作副本的預期值。這段使用一次性目錄，兩個測試命令預期各有一項失敗。請保留日誌，確認指定欄位不符，勿把編譯或環境錯誤當作驗證成功。

```bash
stage=$(mktemp -d)
git archive d55bc12b7d95f34fc9f6a969ea0b4f6af3cadf7e macos | tar -xf - -C "$stage"
cd "$stage/macos"
cp Tests/Fixtures/desk-replay.json "$stage/original.json"
python3 - <<'PY'
from pathlib import Path
p = Path("Tests/Fixtures/desk-replay.json")
s = p.read_text()
i = s.index('"action" : "busy-reject"')
p.write_text(s[:i] + s[i:].replace('"calls" : "1"', '"calls" : "2"', 1))
PY
swift test -j 4 --filter DeskReplayTests > "$stage/wrong-mac.log" 2>&1
bash Scripts/test-headless.sh > "$stage/wrong-headless.log" 2>&1
cp "$stage/original.json" Tests/Fixtures/desk-replay.json
grep -F 'Checkpoint 5 normal / busy-reject, calls' "$stage"/wrong-*.log
swift test -j 4 --filter DeskReplayTests
bash Scripts/test-headless.sh
```

兩端的 `testRecordedDeskAndRecovery` 都在第 5 點回報 calls 實際為 1、預期為 2，其餘四案通過。還原後各 5 項通過。原始 JSON 的 SHA-256 仍為 `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8`。

再從同一版本的乾淨副本一次修改 [HeadlessDeskHost.swift](../../macos/Sources/AIROOMCore/HeadlessDeskHost.swift) 一處。A 至 E 用 `swift test -j 4 --filter HeadlessDeskHostTests` 或單一測試名稱。F 用 `bash Scripts/test-headless.sh`。每次還原來源後才進行下一項。

| 刻意改動 | 命中的失敗斷言 |
| --- | --- |
| 不再轉送活動事件 | A 第 42 行。第二個訂閱者只收到一次舊值 |
| 不保留載入錯誤 | B 第 51 行。初始錯誤是 nil |
| 略過啟動時的指揮室復原 | C 第 80、82、83 行。房間與工作仍在執行，沒有結束時間 |
| 略過還原後的指揮室復原 | C 同三行，原來的備份內容沒有被標記為中斷 |
| 確認前不重查忙碌條件 | D 第 131、146、148、149 行。待確認副本已消耗，無法確認原來的備份 |
| 還原判斷固定回報 OBS 閒置 | D 第 129、131–133 行。允許提前還原，原始損壞檔被取代 |
| 還原判斷固定回報沒有記憶提案 | D 同四行。提案進行時仍允許還原 |
| 省略移除附件的實際操作 | E 第 180 行。已取消的附件留在磁碟清單 |
| 還原判斷固定回報沒有工作 | F 第 290、292、298 行。還原誤放行、存檔更動、答案消失。原 16 點的第 4、5、14、15 點也抓到 canRestore 不符 |

首次檢查工具只預期最後一列有 F 失敗，因此中止。核對原始日誌後，改為同時要求 F 與四個基準點都命中，再重跑九種故障。修復方式是還原被改動的檔案。最後比對全部 312 個 Swift 原始檔和測試檔，與送測版本相同，Core 宿主五項及無畫面重播五項都通過。

## 其餘驗證與限制

另用[上輪的九項額外情境](DeskSession.md#額外本機實測)和 92 項既有案例做隔離驗證，101 項全過。兩位成員與封存草稿都保留，30,001 字拒送、輸入保留全文，磁碟 30,000 字。兩頁 PDF 產生兩張頁圖，33 頁在回呼前拒絕。三次重建視窗僅送一次工作，停止兩次僅取消一次。正常完成保留續談，停止後的遲到結果不寫入。

AI Room 控制 OBS 33.0.3 本機錄影 5.269 秒。核對測試場景、收到字幕、工位取消、全部停止、一次停止確認、ffmpeg 全片解碼、原設定檔與場景集合復原及關閉，均通過。未公開推流。

17 項跳過與 #304 逐名相同。16 項有外部執行器或網路需求，未開啟 AIROOM_LIVE_CLI。雙 VTS 啟動 1 項未開啟 AIROOM_LIVE_VTS。OBS 及記憶提案的還原阻擋在 D 案以狀態替身控制。未把此結果當成正式安裝版全功能驗收。外部 Release 驗證使用合成存檔與 FakeCLIRunner，不呼叫付費模型。Windows 與 Linux 的完整編譯仍待平台服務隔離。CI 和其他審查者結果另見 PR。
