# 審查待辦

從 be706a6 起逐個 PR 審查時累積的待辦。長期的已知問題在 [docs/PENDING.md](docs/PENDING.md)。
做完就從這裡刪掉，並在對應的 PR 或 commit 裡註明。

最後整理：2026-12-12（main = 81e9030，#162、#163 尚未合併）。

## 等決定

- **agy「會話不存在」的判斷搬到 `Antigravity`**（來源：#163）
  - 現在寫在共用的 `CLIEventAccumulator.rejectedSession`（`CLIEvents.swift`）。
  - DeepSeek 的同類判斷在 `DeepSeekHarness.isUnknownSession`，agy 換掉會話的判斷在 `Antigravity.lostConversation`，這條不一致。
  - 做法：搬成 `Antigravity.isMissingConversation(...)`，約 5 行，不影響正確性。
  - 狀態：還沒決定要不要現在做。

## 重構（和修 bug 分開，各自一個 PR）

- **每個執行器的輸出解析和會話拒絕判斷做成各自型別**（來源：#163 的 SOLID 檢查）
  - 現在 `CLIEventAccumulator.consume` 用 `switch agent` 分執行器，`CLIProcessRunner` 另有 9 處 `agent == .xxx`，加新執行器要改好幾個地方。be706a6 之前就是這樣，不是 #163 引入的。
  - 狀態：排在 App→core 搬移完成之後。
- **App→core 搬移 1–5 項和 7b BackupCenter**（來源：交接文件 HANDOFF_MAC.md）
  - 7b 要收攏散在 `ArchiveState`、`WorkbenchModel`、`ArchiveStore`、各畫面的 storageAvailable／memoryOnly 規則。
  - 狀態：未開工。

## 舊問題（審查時發現，不是這幾個 PR 引入的）

- **a. 丟棄記憶提議沒有檢查能不能改**（來源：#160 累積檢查）
  - `MemberLifeEngine.resolveProposal` 的 keep:false 直接改 `memoryProposals`，沒有 `canEdit` guard。keep:true 走 `editMemories` 會被擋。
  - 目前碰不到，因為確認框是整個視窗的 modal（推論）。
- **b. 開 App 解密失敗後，工作資料夾可能沒建**（來源：#160 累積檢查）
  - 這時 `prepareWorkspace` 沒跑；取消還原進入「只在記憶體」後，「提議記憶」會跑 CLI。資料夾不在應該只會報錯（推論，沒測）。
- **d. 有些寫檔功能只靠畫面擋**（來源：#160，PR 說明也有列）
  - `WorkbenchModel` 的 `storeMemberImage`、`backup`、`exportPortable`、`deleteBackup` 本身沒有 storage guard。
  - 「刪除備份」任何狀態都能按。
- **#160 說明列出的其他未處理項**
  - 「修改會直接儲存」的說明在只在記憶體時不準確。
  - 黃色鎖頭在淺色模式對比不夠（沒實機看過）。
  - `docs/HANDOFF_MAC.md` 還寫 N1 未修（#159 已修）。
- **設定頁在畫面裡直接讀檔判斷 ZCode 登入**（來源：#162）
  - `SettingsView` 在 body 裡呼叫 `ZCode.hasUnreadableSignIn()`，只有 ZCode「需要登入」時才讀，每次重繪讀約 4 KB；沒經過 model，路徑也不能注入。
  - 帳號檢查用 `NSHomeDirectory()`，說明文字用 `homeDirectoryForCurrentUser`，一般相同。

## 還沒做的功能

- **第 3 題：只在記憶體時結束 App 要先確認**（交接文件 5.1b，用 `applicationShouldTerminate`）
  - 狀態：還沒開 PR。
- **支援 ZCode 4 的 `enc:v2:os:` 憑證**（來源：#162）
  - 要讀 ZCode 放在鑰匙圈的金鑰，macOS 會跳授權視窗。格式判斷和解密要一起改（不變量 I16）。
  - 狀態：等 #162 合併後再開。

## 沒測到的路徑

- 開 App 時解密失敗 → 還原 → 確認（#161）。
- 還原成功一次後，又遇到第二個無法驗證的檔案（#161）。
- 第二次跳確認框後按「確認」，成功和失敗兩條路（#159）。
- 只在記憶體時，用真的 CLI 跑「提議記憶」（#160）。
- 真的 Gemini 帳號，以及新版 agy 的錯誤格式（#163）。agy 改了「會話不存在」的錯誤文字時，遺失的會話會每次報錯、不會自動重建。
- 從畫面讓 ZCode 成員實際跑一輪，看執行時的錯誤訊息（#162）。

## 整串結束後

- 用最新 commit 對 be706a6 做一次完整審查。
- 在 Mac 實機走完整流程：還原、取消、只在記憶體編輯、重試還原、確認、結束 App、直播、各執行器跑一輪。
- 狀態不變量清單（I1–I17）目前放在審查用的共用資料夾，總驗收時一起對照。
