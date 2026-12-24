# 完整工作站的無畫面入口：WorkstationHost

[WorkstationHost](../../macos/Sources/AIROOMCore/WorkstationHost.swift) 是 AIROOMCore 對外的完整工作站入口（#286 規劃 18 PR 3a）。它把 `WorkbenchModel.init` 的組裝搬進 Core：存檔（`ArchiveState`）、工作狀態（`ActivityState`）、額度、工位、茶歇室、圓桌、新舊專案、成員生活、直播、排程、指揮室，以及它們之間的接線（排程把訊息送進直播佇列、指揮室升級成專案）。它自己跑 [LaunchSequence](../../macos/Sources/AIROOMCore/LaunchSequence.swift)、實作 `RestoreHost`，提供全部中止、還原／確認／取消和結束提醒。

它和 [HeadlessDeskHost](HeadlessDesk.md) 的差別在範圍：後者只有工位和還原，並且啟動時不做帳號查詢、不開排程；`WorkstationHost` 有全部房間，`startsBackgroundWork` 為 true 時和 Mac App 一樣開排程、查帳號、抓模型清單。兩者在 PR 3a 之後並存。

## 公開介面的範圍

［新增 ZCode 2026-12-19 22:13 +08:00］

- **生命週期和狀態**（public）：`isLoaded`、`initialLoadError`、`storage`、`stateRoot`、`archive`、`observeWillChange`、`busyAgents`、`roomRunning`、`anythingRunning`、`stopAll()`、`canRestore`、`unverifiedCopy`、`quitReason`、`backup()`、`restore(from:)`、`confirmRestore()`、`cancelRestore()`。
- **房間**（public 屬性，直接是 engine）：`lounge`、`roundtable`、`projectFlow`、`legacyProjects`、`memberLife`、`live`、`automation`、`commands`、`quotas`、`modelCatalogs`、`cliAccounts`。這些 engine 本來就是 public，所以不另寫一層轉發方法：那會是只有一個實作的抽象。茶歇室「目前在哪個話題」由入口保管（`selectedRoomID`、`activeRoom`、`selectRoom(_:)`、`createRoom(carryOver:)`），因為排程要靠它。
- **工位**（public 方法）：`DeskDraftCoordinator` 是 package，所以入口給一組和 `HeadlessDeskHost` 相同的方法——`newTopic(for:)`、`openTopic(_:)`、`setDraft(_:for:)`、`draft(for:)`、`draftChanged(_:)`、`addAttachments(_:to:)`、`removeAttachment(_:from:)`、`submit(to:)`、`stopDesk(_:)`、`isBusy(_:)`、`activeTopic(for:)`、`attachments(for:)`。
- **成員和設定**（public）：`member(_:)`、`enabledMemberIDs`、`executor(of:)`、`updateMember(_:)`、`addMember(template:executor:name:)`、`removeMember(_:)`、`setExecutor(_:for:)`、`preferences`（`WorkstationSettings` 自 PR 3a 起 public）。
- **只在套件內（package）**：`state`、`activity`、`desk`（`DeskSession`）、`loungeSession`、`projectSession`、`members`。Mac App 在 PR 3b 透過這些取得同一批房間；外部呼叫端不需要。

`WorkstationReport` 和 `WorkstationNotice` 集中各房間的回報和通知，型別都是各 engine 原本的（`DeskReport`、`RoomReport`、`ProjectReport?`、`BackupReport`、`LiveReport`、`CommandNotice`……），宿主自己決定怎麼呈現。`saveFailed` 帶著出錯當時的介面語言，和 `ArchiveState` 的回呼一致。

## 注入的服務

[WorkstationServices](../../macos/Sources/AIROOMCore/WorkstationServices.swift) 集中外部服務，每項都有正式預設值，只有 `stage` 和 `broadcast` 必填。執行器不在裡面，由 `WorkstationHost.init(store:runner:services:…)` 直接收，全部房間共用那一個：

| 服務 | 預設 | 說明 |
| --- | --- | --- |
| `stage`、`broadcast` | **必填** | 直播的舞台和 OBS。建真正的會啟動音訊或連 OBS，所以由呼叫端指定；Mac App 傳導播，測試傳 `SilentStage`、`RecordingBroadcast` |
| `quotaReader` | `AccountQuotaReader()` | 額度讀取 |
| `bodyExecutable`、`bodyServices` | `LiveBodyServices.bundledBody()`、`LiveBodyServices()` | 直播身體程式：主程式旁的 `airoom-body`，沒安裝就是 nil。Core 不直接讀 `Bundle.main`，和 `CommandRoomHub.bundledTool()` 同一個做法 |
| `deskWorkspace`、`draftScheduler`、`fileAccess` | nil | 工位工作區、草稿存檔時鐘、選檔存取 |
| `accountProbe` | 由 `home`、`environment` 組成 | 啟動時的帳號探測。找執行檔、查本機登入檔和啟動狀態指令都使用同一個家目錄 |
| `now` | `.now` | 啟動、還原和額度判斷用的時鐘。排程本身仍每 15 秒自行檢查一次，和 App 相同 |

啟動帳號探測與執行時查找 CLI 都採用同一套家目錄規則。明確指定的 `home` 優先，省略或傳 nil 時先選本次 `environment` 中的絕對路徑 HOME，再用主機預設值。這也適用於 macOS 以隔離 HOME 啟動的情形。Mac、Linux 的 `~/` 路徑與依家目錄組合的安裝路徑都依此展開。Windows 的本機登入檔探測使用 USERPROFILE，尚未支援原生 CLI。

`WorkstationServices` 的 home 與 environment 只傳給預設的帳號探測。一般執行器、指揮室和直播身體仍使用各自的執行環境。外部宿主若刻意給探測指定另一個目錄，執行時也要將相同參數傳給 `CommandPlan.resolveExecutable` 才會選到同一位置。詳見[家目錄與帳號驗收](AccountProbes407/README.md)。

`composer` 可以讓宿主提供自己的工位輸入（Mac App 的 `ArchiveStore` 就是），不給的話入口自己保管草稿。

## 接入順序

1. 準備執行器，以及至少給了 `stage`、`broadcast` 的 `WorkstationServices`。正式的 `CLIProcessRunner()` 由 Apple 的 PDF／圖像轉接器組裝，Core 不匯入它們。要隔離測試就再給 `home`、`environment` 和假的 `accountProbe`。
2. 在主執行者上為每個工作區保留一個 `WorkstationHost`，傳入 `LocalStateStore`、執行器和服務。初始化只發出一次背景讀檔。等 `isLoaded` 後再檢查 `initialLoadError` 和 `storage`。
3. 用 `observeWillChange` 接收變更前通知，保留回傳的解除閉包。回呼內能讀到舊值。
4. 用 `newTopic(for:)`、`createRoom(carryOver:)`、`projectFlow.create(…)`、`roundtable.open(…)`、`commands.create(…)` 開題，用 `submit(to:)`、`lounge.send(…)`、`live.start()` 送出。停下用 `stopDesk(_:)` 或各 engine 的 `stop()`；全部中止用 `stopAll()`。
5. 先看 `canRestore`，呼叫 `restore(from:)` 時會再檢查。若產生 `unverifiedCopy`，由使用者選擇 `confirmRestore()` 或 `cancelRestore()`。結束前看 `quitReason`：`.memoryOnly` 表示修改只在記憶體，`.restoreQuestion` 表示還原還在等決定。

## 情境測試

[WorkstationHostTests](../../macos/Tests/AIROOMCoreTests/WorkstationHostTests.swift) 用一般的 `import AIROOMCore`（不 `@testable`），證明公開介面就足以從啟動跑到結束。它只在 `AIROOMCoreTests`，所以 Mac、Linux、Windows 的整套 `swift test` 都會跑。不讀擁有者的檔案、不碰 VTube Studio 或 OBS、不呼叫真正的 CLI。

| 案例 | 合成輸入與預期 |
| --- | --- |
| 啟動（不開背景工作） | 未完的房間回覆、執行中的指揮室和工作、已到期的提醒排程。載入後回覆和工作標成中斷，結束時間是注入的時鐘；排程沒動、沒有每日開場、沒有帳號查詢、沒有安裝呼叫觀察者、沒有送出任何請求 |
| 啟動（開背景工作） | 同一份資料。五個程式都被探測、Claude／Codex／Antigravity 被問模型清單、呼叫觀察者已安裝、排程計時器開跑並送出提醒、每日開場記下注入時鐘的日期 |
| 家目錄和環境變數 | 空的家目錄 → `.notLoggedIn`；放入 ZCode 4 格式的登入檔 → `.unreadableSignIn`。兩者都不是這台機器真正家目錄的結果 |
| 停下一間 | 工位（Claude）和茶歇室（Codex）各一個請求。`stopDesk` 只取消工位那個，茶歇室繼續；`lounge.stop()` 再取消另一個。沒有重送 |
| 全部中止 | 專案方案、舊專案討論、圓桌準備（兩個）、茶歇室、工位六個請求。順序是工位、茶歇室、圓桌、舊專案、專案方案。再按一次不碰到別的請求。磁碟上的中斷紀錄和 App 的 `WorkbenchStopAllTests` 相同 |
| 閒置時全部中止 | 只有一間指揮室和一筆待存的變更，什麼都沒在跑。`stopAll()` 立刻把它寫出（別的房間停下時也會存整份檔，所以這一點要在閒置時才能分得出來） |
| 直播 | 替身舞台和替身 OBS。開播後不能還原；`stopAll()` 取消那一個請求，舞台和 OBS 各收一次停止 |
| 還原 | 工位在跑的時候還原被擋下，資料不變；`stopAll()` 之後還原成功，話題選回原本的茶歇室、指揮室清空、草稿回到備份的內容 |
| OBS 閘門 | 節目還在收尾、什麼都沒在跑。不能還原，呼叫也不改資料；收尾結束後可以 |
| 記憶提案閘門 | 成員正在讀話題、提議記憶（請求停在等待），其餘什麼都沒在跑。不能還原，`stopAll()` 也不碰它；請求結束後可以 |
| 取消後只在記憶體 | 損壞的主檔和兩份備份。等待確認時什麼都不能改；取消後 `.memoryOnly`、`quitReason == .memoryOnly`，成員改名和草稿都留在記憶體、不排存檔、主檔位元組不變；再還原一次進入 `.restoreQuestion`，確認後回到 `.saved` |
| 觀察者、成員、主題、設定 | 觀察者讀到舊值、解除後不再通知；開新話題再開回舊的；新增成員、換程式、移除後草稿跟著消失；設定寫進存檔 |

## 完整工作站重播（#405）

［補充 Codex 2026-12-20 16:57 +08:00］[DeliveryReplayTests](../../macos/Tests/AIROOMCoreTests/DeliveryReplayTests.swift) 用公開工作站入口跑工位的五個共用情境，另將三份歷史存檔分別轉存，再由新的工作站讀回。這六項已納入 SwiftPM。請直接跑下方指令，#404 的臨時產生器只適用當時的驗收版本。見[逐案結果和反向驗證](Delivery405/README.md)。

## 重跑

從 `macos` 目錄執行，不需登入模型帳號：

```bash
swift build --build-tests -j 6
swift test --skip-build --filter WorkstationHostTests
swift test --skip-build --filter DeliveryReplayTests
swift test --skip-build                      # 整套
```

三個平台的實際結果、和 main 的逐名比對、反向驗證，記在 PR。

## Mac App 接入（3b）

［補充 Codex 2026-12-20 06:25 +08:00］`WorkbenchModel` 使用同一個 `WorkstationHost`。App 提供 ArchiveStore 持有的草稿和存檔狀態、工作狀態、舞台、OBS 及呈現回呼。Core 負責啟動、排程、全部中止、還原及結束提醒。新增會影響還原的工作時，請核對 `WorkstationHost.canRestore`、畫面變更前通知及兩個宿主的測試。接線順序、實測及未測範圍見 [3b 驗證紀錄](WorkstationApp286/README.md)。

## 還沒做的

- `HeadlessDeskHost` 的工位方法和 `WorkstationHost` 重複。兩者並存到有決定要不要收掉前者。
- 指揮室在情境測試裡只到建立、待存、復原和中止；啟動引擎需要 git 和工具程式，那些由 `CommandRoomEngine`、`CommandRoomHub` 自己的測試用替身覆蓋。
- 圓桌和專案的「目前在看哪一個」、各房間的輸入草稿、更新提醒（UserDefaults）、成員圖片快取屬於畫面，留在 App。
