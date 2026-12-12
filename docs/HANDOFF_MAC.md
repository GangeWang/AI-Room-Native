# AI-Room-Native 交接：給 Mac 端的 Claude Code

寫於 2026-12-11（台北時間），同日更新擁有者的決定。這份交接可以單獨閱讀。之前的審查都在雲端做，雲端沒有 Swift，所以沒在本機編譯，全靠 GitHub Actions 的 macOS CI 驗證。

**最重要的一點：方案裡的 7 個問題，擁有者都已決定，記在第 6 節。照決定做；遇到這份文件沒寫到的選擇，先問他，不要自己選。**

---

## 1. Repo 與目前狀態

- Repo：`GangeWang/AI-Room-Native`，Swift 程式在 `macos/`（SwiftPM，swift-tools 5.10，macOS 14）。
- Target：`AIROOMCore`（core，平台無關的邏輯）、`AIROOMNative`（App，SwiftUI）、`AIROOMBody`、`AIROOMCommand`。
- 測試：`AIROOMCoreTests`、`AIROOMNativeTests`。
- CI：`.github/workflows/macos.yml`，跑在 macos-26，指令是 `swift build --build-tests` 然後 `swift test --skip-build`。
- **main 目前是 `c9c99ef`（#157 合併），CI 綠。** 已在 GitHub 確認。最近一次改程式的是 #156（`360ab2c`），770 個測試全過（17 個略過），之後只改文件。
- 最近合進 main 的 PR，都已合併：
  - #154：重構堆疊、CI、編譯修正、P1、P2 第一輪，一次帶進 main。
  - #155：審查報告加上「合併後再審核」一節（`docs/REVIEW_2026-12-11.md`）。
  - #156：core 為雜湊、語音、檔案存取留平台協定（見第 2 節）。
  - #157：這份交接文件。
- 除了帶進這次決定的文件 PR，目前沒有等合併的 PR。

開工時先跑一次確認基準：

```bash
cd macos
swift build --build-tests && swift test --skip-build
```

## 2. 背景與已經做完的事

- **審查**：審了 #135–#147 那串 PR 的錯誤和 SOLID，報告在 `docs/REVIEW_2026-12-11.md`。
- **P1（已修）**：`MemberRoster.updateMember` 沒檢查能不能編輯，現在檢查 `canEdit`（`MemberRoster.swift:19`）。
- **P2 第一輪（已修）**：取消未驗證的還原之後，App 原本幾乎什麼都不能改。現在進入「只在記憶體」狀態：
  - core `ArchiveState` 有 `memoryOnly`，以及 `canEdit = storageAvailable || memoryOnly`。
  - 只有 `updateMember`、`editMemories`、`updateLife` 三個入口看 `canEdit`，其他入口和所有畫面按鈕還看 `storageAvailable`。**這就是 P2 剩下的部分。**
- **N1（已修，#159）**：在「只在記憶體」狀態下再做一次還原，又遇到需要確認時，`.needsConfirmation` 分支原本只設 `storageAvailable = false`，`memoryOnly` 還是 true，確認框出現期間 `canEdit` 是 true。#159 在 `WorkbenchModel` 的這個分支加上 `archiveStore.memoryOnly = false`；#161 再把它搬進 `ArchiveStore.suspendSavingForRestore`，現在 `WorkbenchModel.replaceState` 的這個分支呼叫它。測試：`RecoveryTests.testASecondUnverifiedRestoreQuestionEndsMemoryOnlyEditsUntilAnswered`。
- **#156 平台協定**：`PlatformServices.swift` 定義三個協定，Apple 的實作包住原本的程式，macOS 行為不變：
  - `SHA256Hashing`：實作是 `CryptoKitSHA256`。core 裡的雜湊都改走 `ContentHash`。
  - `SpeechPlaying`：實作是原本的 `SpeechPlayer`。`LiveStageDirector(speech:)` 改成注入。
  - `ScopedFileAccess`：實作是 `SecurityScopedFileAccess`。`StateRestorer`、`AttachmentImporter` 改成注入。
  - 非 Apple 平台原本有三個雜湊替代版本會回傳假值（字數、空字串），已拿掉。改成用 `#error` 擋下編譯。
- **擁有者的決定**：core 目前只支援 Apple 平台。Linux 和其他平台之後另開分支，各自寫加密、安全的實作，不在這次範圍。

## 3. 規矩

- commit 訊息、PR 標題和描述都用**中文**。
- 一個 bug 一個 PR；重構和修 bug 分開，不要混在同一個 PR。
- 每個 PR 都從 main 開，**不要用堆疊（stack）PR**。之前堆疊的合併只進了中間分支，沒進 main。
- **合併由擁有者決定**，不要自己合，也不要推到 main。
- 架構預算測試 `ArchitectureBudgetTests` 的規則：
  - WorkbenchModel 的函式、var、@Published 數量必須**剛好等於**基準。目前是 48、29、3，全部剛好卡住。
  - 多一個會紅，少一個也會紅。
  - 基準**只能往下調**。數量減少時，同一個 PR 裡把基準調低。
  - 原始檔不超過 800 行，測試檔不超過 1200 行。
  - core 不能 import SwiftUI、AppKit、Combine。
- 不要為了變綠而略過或停用測試。
- 新程式碰到平台相依（雜湊、語音、選檔存取），一律走 #156 的協定。

## 4. 方案總表

照這個順序，**一次只做一個改動、開一個 PR，前一個合併後再開下一個**，不同時開多個（問題 7）。每個 PR 都從 main 開。

| 順序 | 項目 | 做法摘要 | 規模與預算 | 風險 | 依賴 |
|---|---|---|---|---|---|
| 1 | N1 修正（已完成，#159） | `.needsConfirmation` 分支加 `archiveStore.memoryOnly = false`，加測試 | 小；預算不變 | 低 | 無 |
| 2 | P2 剩下的按鈕 | core 加 `StorageStatus` 三態；WorkbenchModel 的 `storageAvailable` 換成 `storage`；只改記憶體的按鈕和「提議記憶」開放；鎖頭三態（含黃色鎖） | 中；預算不變 | 低 | 無 |
| 3 | 結束前確認 | 只在記憶體時結束 App，先跳確認框 | 小；預算不變 | 低 | 2 |
| 4 | 零碎規則 | core 加 `Workstation`（提醒過濾、能否還原）和 `StoppableWork`（全部中止的順序） | 小；var 29 → 28 | 低 | 無 |
| 5 | OBS 包裝 | 保留 `OBSController`，改成一份 `Snapshot`（問題 6，見 5.3） | 小；預算不變 | 低 | 無 |
| 6 | 聊天草稿 | core 加 `ChatDraftBook`，存檔時機用注入的排程器 | 中；預算不變 | 低到中 | 無 |
| 7 | 備份與匯出（7a） | core 加 `BackupCenter`：備份、預覽、刪除、匯出、開匯出檔；預覽和開檔改走 `ScopedFileAccess` | 小；預算不變 | 低 | 6 |
| 8 | 還原（7b） | 還原、確認、取消、adopt 搬進 `BackupCenter`，App 做的事收進 `RestoreHost` | 大；函式 48 → 46 | 中 | 7、6、1 |
| 9 | 啟動流程 | core 加 `LaunchSequence` 和 `LaunchSteps`，`finishLoading` 變一行 | 中；預算不變 | 中 | 8 |

WorkbenchModel 的轉送一律留一行（問題 5），畫面不用改，預算只靠搬走的函式和 var 慢慢降。

## 5. 每項做法

### 5.1 P2 剩下的按鈕

**現況**：
- core 入口還看 `storageAvailable` 的有：
  - `MemberRoster.swift:27`（恢復預設）、`:39`（新增）、`:52`（刪除）、`:66`（換程式）
  - `MemberLifeEngine.swift:75`（匯入記憶）、`:89`（提議記憶）
  - `WorkbenchModel.swift:289`（忽略提醒）
- 畫面讀 `model.storageAvailable` 的有：
  - `MembersView.swift:74,93,155,160,400,455`
  - `SettingsView.swift:312,444`
  - `StudioDashboard.swift:367`
  - `AvatarCropEditor.swift:148`
  - 鎖頭在 `ContentView.swift:261-266`

**按鈕分法**（擁有者已決定：「提議記憶」給按鈕；其他照下面的分法，他沒要求改）：
- **開放**，只改記憶體：新增成員、調整頭像與裁切儲存、恢復預設、刪除成員、換使用的程式、忽略提醒、匯入記憶、提議記憶。
- **維持灰色**，會寫檔：立繪與頭像圖片（加密寫附件檔）、立即備份（複製的是磁碟上的舊檔，不含記憶體裡的修改）、匯出加密檔。
- **提議記憶**（已決定開放）：它會叫 CLI 跑一輪，結果只留在記憶體，重開 App 就沒了。

**做法，不增加 WorkbenchModel 的數量**：
1. core `ArchiveState` 加 `StorageStatus`：`.saved`、`.memoryOnly`、`.unavailable`，由兩個旗標算出來。
2. WorkbenchModel 把 `var storageAvailable` 轉送換成 `var storage: StorageStatus`，var 數量不變。
3. WorkbenchModel 內部原本讀 `storageAvailable` 的地方（約 `:179,181,183,289`）改讀 `archiveStore.storageAvailable`。`ignoreAttention` 改看 `archiveStore.canEdit`。
4. 要開放的 core 入口，guard 換成 `state.canEdit`。
5. 畫面：
   - 開放的按鈕：`.disabled(model.storage == .unavailable)`
   - 維持灰色的按鈕：`.disabled(model.storage != .saved)`
6. 鎖頭三態：
   - 鎖盾：已加密
   - 黃色鎖：只在記憶體，結束 App 後會遺失（已決定要做）
   - 紅色鎖：不能寫入

**已確認**：`SavedState.removeMember` 和 `setExecutor`（`TeamRoster.swift:29,51`）只改記憶體裡的資料，不碰檔案。刪成員會一起拿掉他的話題、房間席位和直播角色。在「只在記憶體」狀態下重開 App，這些都會回來，這是預期行為。

**測試**：
- core：`StorageStatus` 三種組合。每個開放的入口在 `memoryOnly` 時能改，而且磁碟上的位元組不變。兩個旗標都是 false 時全部擋下。
- App `RecoveryTests`：取消後 `storage == .memoryOnly`；新增、刪除成員後，正式存檔不變。

### 5.1a N1 修正（單獨一個 PR）

擁有者決定 N1 單獨開一個 PR，不放進 P2，也不等 7b。

**狀態**：已完成（#159）。下面是當時的做法，留作紀錄；之後 #161 把這行搬進 `ArchiveStore.suspendSavingForRestore`。

**做法**：`WorkbenchModel.swift` 約 378–381 行的 `.needsConfirmation` 分支，在 `storageAvailable = false` 旁邊加 `archiveStore.memoryOnly = false`。`ArchiveState` 的 `storageAvailable` didSet 只在設成 true 時清掉 `memoryOnly`，所以要自己清。

**測試**（App `RecoveryTests`）：先取消一次未驗證的還原，進入只在記憶體；再還原一份需要確認的備份；確認框出現期間 `canEdit == false`、`memoryOnly == false`。

這是修 bug，不要混進 P2 的重構。

### 5.1b 結束前確認（單獨一個 PR）

擁有者決定：只在記憶體的狀態下結束 App，先跳確認框。

**現況**：關掉視窗 App 不會結束，選單列圖示還在（`AIROOMNativeApp.swift` 的 `AppDelegate`），所以關視窗不會丟資料。會丟資料的是結束 App（⌘Q、選單列的結束）。

**做法**：
- `AppDelegate` 加 `applicationShouldTerminate`。`storage == .memoryOnly` 時跳確認框，說明「目前的修改只在記憶體，結束後會遺失」，給「結束」和「取消」。
- `AppDelegate` 沒有 SwiftUI 環境，用跟 `openWorkbench` 一樣的方式，從畫面把「現在是不是只在記憶體」交給它。
- 其他狀態照舊直接結束。

**測試**：判斷要不要問的那段寫成純函式（三種 `StorageStatus` 各一個測試）。確認框本身在 Mac 上手動驗。

### 5.2 零碎規則

位置都在 `WorkbenchModel.swift`：
- `stopAll`（約 296–304 行）
- `allAttentionItems`（約 277–281 行）：裁決中的爭議不顯示，靠 `ProjectFlowStore.leadRulings`
- `canRestore`（約 339–341 行）
- `callUsage`、`setReleased`

`stopAll` 目前只有休息室、專案、圓桌各有一個測試會呼叫。直播、桌面、舊專案、指揮室合起來停沒有測。

**做法**：
- core 加 `Workstation`，都是純函式：
  - `visibleAttention(items:dismissed:ruling:)`
  - `canRestore(loaded:hasStore:activity:obsShowInProgress:proposingMemory:)`
- core 加 `protocol StoppableWork { var isRunning: Bool { get }; func stop() }` 和 `Workstation.stopAll(_:)`，順序寫在一個陣列。各 Store 用 extension 符合這個協定。
- `allAttentionItems` 搬走後 var 少一個，基準 29 → 28。

**測試**：
- 用假的工作測中止順序，以及沒在跑的不會被停。
- 裁決中的爭議被過濾掉。
- `canRestore` 每個條件各一個反例。

### 5.3 OBS 包裝（擁有者選選項 A）

**現況**：
- `OBSController.swift`（49 行）把 director 的六個狀態逐一複製成六個 `@Published`：connection、sceneStatus、lastWarning、outputStatus、showInProgress、stopActions。
- 畫面讀的地方：`LiveStageView` 直接讀這些值；`LiveRoomView.swift:36-37` 用 `.onReceive(store.obs.$showInProgress)`、`.onReceive(store.obs.$stopActions)` 訂閱。（之前說「沒有地方用 `$` 訂閱」是錯的，這裡更正。）
- `LiveStore.swift:155` 讓 `OBSController` 符合 `LiveBroadcasting`；`WorkbenchModel.canRestore` 讀 `live.obs.showInProgress`。
- director 只有一個 `onChange`，目前只有 `OBSController` 用。

**選項 A：保留 `OBSController`，改成一份 snapshot（擁有者選這個，照這個做）**
- 效果：畫面行為不變。六個值一起更新；director 以後加欄位，App 不用跟著改。
- 改哪裡：core `OBSShowDirector` 加 `public struct Snapshot: Equatable` 和 `snapshot`；`OBSController` 只留一個 `@Published private(set) var snapshot`；`LiveStageView` 改讀 `obs.snapshot.xxx`；`LiveRoomView` 兩個 `onReceive` 改訂 `$snapshot`。
- 風險：低。`LiveRoomView` 的 `onReceive` 會在任何 OBS 欄位變動時觸發，但寫入的值一樣，不影響畫面。WorkbenchModel 預算不動。

**選項 B：整個拿掉 `OBSController`（沒選，留著說明為什麼不這樣做）**
- 效果：畫面行為不變。App 少一個類別，OBS 狀態只在 core 一份。
- 改哪裡：core 不能用 Combine，director 要改成 Swift 的 `@Observable`（Observation，macOS 14 可用），會是 repo 第一個用 Observation 的地方，其他 Store 都是 `ObservableObject`；`LiveStageView` 直接觀察 director；`LiveRoomView` 兩個 `onReceive` 改成 `.onChange(of:)`；建 director 時注入 `OBSBackground` 的那段、`LiveBroadcasting` 的符合，搬到 `LiveStore`。
- 風險：中。兩種觀察方式混用；`@Observable`、`@MainActor` 和現有 `didSet { onChange?() }` 要一起測；畫面刷新時機和現在不同，要在 Mac 上實測收播流程（重試停止、我已在 OBS 確認）。

兩個選項都可以把 `OBSBackground.swift`（CoreGraphics 畫背景）順便改成協定，跟 #156 的寫法一致。

### 5.4 聊天草稿

**現況**：`ArchiveStore.swift:54-101` 處理這些事：
- 打字停 0.8 秒後存檔（用 `DispatchWorkItem`）
- 3 萬字上限
- `flushDraft`、`pendingBackupDrafts`、`loadDraft`、`cancelDraftSave`、`discardPendingDrafts`

**做法**：
- core 加 `ChatDraftBook`，存檔時機透過 `DraftSaveScheduling` 協定注入。
- `ArchiveStore` 保留 `chatDrafts`、`chatAttachments` 兩個 `@Published` 給畫面綁定。它們不在 WorkbenchModel，不影響預算。

**測試**：用手動時鐘測連續打字只存一次、取消後不存、超過 3 萬字會截斷、`pendingBackupDrafts` 只帶有改過的話題。

**要在 Mac 上實測**：打字會不會變慢。

### 5.5 備份、匯出、還原（7a、7b）

**現況**：
- `WorkbenchModel.swift:324-427`：backup、previewBackup、deleteBackup、canRestore、restore、confirm、cancel、replaceState、adopt、export、open、import。
- `previewBackup`（約 333–336 行）和 `openPortable`（約 418–420 行）還在 App 直接呼叫 security scope。
- App `RecoveryTests` 有 21 個測試。

**做法**：
- core 加 `BackupCenter`（@MainActor），持有 `StateRestorer` 和 `ScopedFileAccess`。
- `memoryOnly` 何時設成 true 或 false，全部由它決定。
- App 要做的事收在一個協定：

```swift
@MainActor protocol RestoreHost: AnyObject {
    func pendingBackupDrafts() -> BackupDrafts?
    func cancelDraftSave()
    func discardPendingDrafts()
    func reloadAfterRestore()      // 指揮室、休息室、圓桌、專案、桌面、成員圖片快取
    func startBackgroundWorkIfAllowed()
    func report(_ message: String)
}
```

- 7a 只搬備份、預覽、刪除、匯出、開匯出檔。7b 搬還原、確認、取消、adopt。N1 已單獨先修（5.1a，#159；#161 搬進 `suspendSavingForRestore`），7b 搬的時候保留那裡清掉 `memoryOnly` 的那行。
- `replaceState`、`adopt` 搬走後函式少兩個，基準 48 → 46。

**測試重點**：
- `adopt` 必須先丟棄草稿再換 archive。`storageAvailable = true` 必須在 persist 之前。
- 取消、確認後失敗、再次需要確認（N1）三種情況下 `memoryOnly` 的值。
- App 的 21 個 `RecoveryTests` 保留，當整合測試。

### 5.6 啟動流程

**現況**：`WorkbenchModel.swift:163-193` `finishLoading`。
- 解密失敗時設 `storageAvailable = false`。
- 之後準備工作區、persist、自動排程都看這個旗標。
- 沒有專門的測試。

**做法**：
- core 加 `LaunchSequence`，加 `LaunchSteps` 協定，涵蓋這些步驟：
  - 選初始房間
  - 中斷未完成的工作
  - 指揮室恢復
  - 準備工作區
  - 桌面載入
  - persist
  - 開始背景工作
  - 更新模型清單
  - CLI 帳號檢查
- `runner.observer` 和開 Terminal 之類的留在 App。

**測試**：用假的 `LaunchSteps` 記錄順序，測三種情況：
- 成功：每一步都有。
- 解密失敗：沒有準備工作區、沒有 persist、沒有開始排程，但有中斷未完成的工作。
- `startsBackgroundWork == false`：停在 persist 之後。

## 6. 擁有者的決定（2026-12-11）

1. **P2 按鈕**：「提議記憶」給按鈕（開放）。其他按鈕照 5.1 的分法。
2. **鎖頭**：要做黃色鎖，提示「只在記憶體，結束後會遺失」。
3. **結束提醒**：要。只在記憶體的狀態下結束 App，先跳確認框（5.1b）。
4. **N1**：單獨開一個新的 PR（5.1a）。已完成（#159）。
5. **轉送方式**：WorkbenchModel 保留一行轉送，畫面不用改，預算慢慢降。
6. **OBS**：保留 `OBSController`，改成一份 snapshot（5.3 選項 A）。
7. **節奏**：一次只做一個改動、開一個 PR。前一個合併後再開下一個，不同時開多個。

## 7. 需要在 Mac 上手動驗證

雲端沒辦法驗證這些，需要在 Mac 上手動跑一遍：

- **語音**（#156 後）：直播舞台開語音，台詞會念出來，嘴型跟著動；按全部中止會停。
- **Finder 選檔**（#156 後）：
  - 聊天加附件
  - 匯入資料
  - 選立繪和頭像
  - 從其他檔案恢復備份
  - 開匯出檔
  - 這些都要讀得到檔案，不能出現權限錯誤。
- **P2 按鈕實際效果**：做出「只在記憶體」狀態，然後看按鈕：
  - 做法：從一份未驗證的備份還原，在確認框按取消。
  - 開放與灰色是否照決定的分法。
  - 改了之後重開 App，改動要消失，原本的資料要還在。
- **鎖頭**：三種狀態的圖示、顏色、提示文字、VoiceOver 標籤。
- **結束前確認**：只在記憶體時按 ⌘Q 和選單列的結束，都要跳確認框；按取消不結束；正常狀態直接結束。
- **打字**：聊天草稿搬進 core 之後，長段落打字不卡。
