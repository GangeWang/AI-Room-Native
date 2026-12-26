# AI-Room-Native 狀態不變量清單

## 使用前先讀

Codex 於 2026-12-15 13:44 +08:00 收錄原有清單與截至 #304 的異動紀錄。下方原稿保留當時的版本、判斷與行號。請沿用 [be706a6](https://github.com/GangeWang/AI-Room-Native/commit/be706a6f25a0de86fd68589e3b4d41ec5d087e0b) 比對候選提交，對照異動紀錄與當前程式。清單用於審查，不能代替逐項實測。

- [#237](https://github.com/GangeWang/AI-Room-Native/issues/237) 在 A 段驗收 I1–I21。[#308](https://github.com/GangeWang/AI-Room-Native/issues/308) 在 B 段結束後驗收當時的完整清單。
- I5、I13 的 Mac 還原與匯入由 [SettingsView](macos/Sources/AIROOMNative/SettingsView.swift) 發起，確認與取消由 [ContentView](macos/Sources/AIROOMNative/ContentView.swift) 的覆蓋層處理。待確認期間背景停用。#305 的 [HeadlessDeskHost](core/Sources/AIROOMCore/HeadlessDeskHost.swift) 另提供不依賴畫面的還原入口。
- #286 規劃 18 PR 3a 的 [`WorkstationHost`](core/Sources/AIROOMCore/WorkstationHost.swift) 是完整工作站的無畫面入口，還原、確認、取消和全部中止都在 Core；它的 `canRestore` 直接讀直播（`LiveBroadcasting.showInProgress`）和 `memberLife.proposingMemory`。PR 3b 之前 `WorkbenchModel.canRestore` 和它並存，改其中一個要同時改另一個。［調整 ZCode 2026-12-19 22:14 +08:00］
- I14 的現行上限依 [AGENTS.md](AGENTS.md) 與 [ArchitectureBudgetTests](macos/Tests/AIROOMNativeTests/ArchitectureBudgetTests.swift) 核對。收錄時 WorkbenchModel 函式 42、實例屬性 28、@Published 3。
- #309 核對房間操作的目標。指定 ID 失效時不可改送目前選取的房間，只有省略 ID 才用目前選取。見[驗證紀錄](docs/verification/RoomTarget.md)。
- ［同步 Claude 2026-12-15 14:04 +08:00］依使用者決定，本檔和審查用清單一直保持同步，每次審查兩份一起更新。這次補上 #305、#310 的紀錄與兩條不變量候選（I22、I23，尚未正式加入）。
- ［調整 Claude 2026-12-18 00:25 +08:00］B 段起改以 [A 段基線](docs/verification/ABaseline/README.md)的 06b37de 比對累積差異，下方原稿的 be706a6 只留給 #306 的整串審查。I1–I21 和候選 I22–I24 已在 924（e5eda54）逐名核對；924 到 06b37de 只改了 #366 的三個 App 檔，清單沒有任何條目引用它們。
- ［調整 Claude 2026-12-24 19:54 +08:00］B 段結束後改以 [B 段基線](docs/verification/BBaseline/README.md)的 c055fb8 比對累積差異，測試程式和測資取自 c34ab3e，逐名結果看該頁的清單。I1–I24 已在 #430 由 Claude 和 Codex 各自核對；候選 I25 還沒加入（#436）。舊紀錄裡的 06b37de 保留原樣。
- ［調整 Claude 2026-12-24 23:44 +08:00］共用核心從 `macos/` 移到 `core/`，內容沒有改。舊紀錄寫的 `macos/Sources/AIROOMCore`、`macos/Tests/AIROOMCoreTests`、`macos/Packages` 對應 `core/` 底下的同名資料夾，行號以各紀錄當時的提交為準。

- ［補充 Codex 2026-12-21 10:42 +08:00］[#414 寫入失敗與提醒](docs/verification/MacSave415/README.md) 核對 I1–I5、I9、I10、I15 時，注意 `.saved` 表示可以嘗試寫入，最近一次主檔寫入失敗由 `ArchiveState.lastSaveFailed` 另記。退出前兩個宿主呼叫 `prepareToQuit()`，單讀 `quitReason` 不寫入。還原待決和只在記憶體仍沿用原限制。這是現行入口補充，#308 全清單另驗。

## 原始清單與沿革

基底：be706a6。目前 main = 302f29d（#159–#165 都已合）。最後對照：PR #166 head 2df8008。
用法：每個 PR 先看自己的差異，再拿這份清單對 be706a6..該 PR head 的累積差異。PR 動到某條的「在哪裡」或「誰會改」，就更新該條並在「異動紀錄」加一行。
行號除非另外註明，都是 85611ad 的行號；#161 動到的條目改用 05f8aea 的行號。

## 儲存狀態（storageAvailable / memoryOnly / storage）

**I1 可編輯 = 能存檔 或 只在記憶體**
- 在哪：`AIROOMCore/ArchiveState.swift` `canEdit = storageAvailable || memoryOnly`
- 讀的人：core 成員與記憶的 guard（見 I11）、`WorkbenchModel.ignoreAttention`（#160 起）
- 誰會改：沒有人直接寫，跟著兩個旗標走

**I2 只在記憶體 ⇒ 不能存檔（memoryOnly ⇒ !storageAvailable）**
- 在哪：`ArchiveState.swift:46` storageAvailable 的 didSet：變 true 就把 memoryOnly 清掉
- 寫 memoryOnly 的地方（全部在 `AIROOMNative/WorkbenchModel.swift`）：
  - :365 `cancelUnverifiedRestore` → true
  - `ArchiveStore.swift:102` `suspendSavingForRestore` → false（#159 加的，#161 從 WorkbenchModel 搬進 ArchiveStore；05f8aea 行號）
  - :383 `.failed` 且是確認後的替換 → true（05f8aea 行號）
  - `ArchiveState.swift:46` didSet → false
- 寫 storageAvailable 的地方：`ArchiveState.swift:87` acceptLoadedState → true；`WorkbenchModel.swift` :170 啟動解密失敗 → false、`ArchiveStore.swift:101` suspendSavingForRestore → false（#161 起）、`WorkbenchModel.swift:391` adopt → true（05f8aea 行號）
- 為什麼成立：寫 memoryOnly=true 的兩處都只在 storageAvailable 已經是 false 時才跑得到（推論，沒有 assert）
- 注意：這些規則散在 core didSet、WorkbenchModel、ArchiveStore、view 條件幾處。#161 把「暫停儲存」搬進 ArchiveStore，少了一處。之後的 7b BackupCenter 預計收攏。

**I3 三態對應（#160 起）**
- 在哪：`ArchiveState.swift` `StorageStatus` / `storage`：storageAvailable → .saved；否則 memoryOnly ? .memoryOnly : .unavailable
- 讀的人：`WorkbenchModel.storage`、`ContentView` 的鎖頭（.saved 灰色 lock.shield / .memoryOnly 黃色 lock.fill / .unavailable 紅色 exclamationmark.lock）、所有 view 的 `.disabled`

**I4 寫磁碟一定要 storageAvailable**
- 有 guard 的：`ArchiveState.persist()`（guard storageAvailable）、`saveArchive()`（不能存就 throw）、`DeskStore` addAttachments（:41、:122）、草稿存檔
- 只靠 UI 擋的例外（App 函式本身沒 guard）：`WorkbenchModel.storeMemberImage`、`backup()`、`exportPortable`、`deleteBackup`
  - 上傳頭像/立繪、備份、匯出：view 用 `.disabled(storage != .saved)` 擋
  - 刪除備份：任何狀態都能按（#160 PR 說明已列為未處理）

**I5 等待「無法驗證」確認時什麼都不能改**
- 在哪：`WorkbenchModel.swift:379` 呼叫 `ArchiveStore.suspendSavingForRestore`（`ArchiveStore.swift:98-103`）：取消排程中的草稿存檔、storageAvailable=false、memoryOnly=false → `.unavailable`（05f8aea 行號）
- 來源：#159；#161 改成每次重試都走同一個函式
- 依賴：確認框只在 `SettingsView`（:96 附近），按鈕以外關不掉（推論：視窗層級的 modal）

**I6 只有 canRestore 時才能還原或匯入**
- 在哪：`WorkbenchModel.swift:344`（85611ad 與 05f8aea 相同）`canRestore = stateLoaded && persistence != nil && !anythingRunning && !obs.showInProgress && memberLife.proposingMemory.isEmpty`
- 保護對象：所有非同步寫入者（CLI 回覆、直播、提議記憶）不會在換檔之後寫進新的 archive
- 誰會改：新增任何非同步、完成後會改 archive 的功能，都要加進這裡

**I7 adopt 的順序**
- 在哪：`WorkbenchModel.swift:392-406`：先丟掉草稿 → 換 archive → storageAvailable=true（連帶清 memoryOnly）→ 各 store reload → prepareWorkspace → persist → 排程
- 只在記憶體時改的東西，還原成功後會被丟掉，也不會進任何還原前備份（#161 起，見 I15）。#160 審查時寫「安全備份不含這些修改」是錯的：#161 之前，確認還原時會把整份記憶體 archive 寫成可讀備份。

**I8 啟動**
- 在哪：`WorkbenchModel.swift:163-185`：storageAvailable 只有在 acceptLoadedState 後才是 true；prepareWorkspace（:179）、persist（:181）、排程與 windowOpened（:183）都要 storageAvailable
- 後果：啟動解密失敗後取消還原進入 memoryOnly，工作資料夾可能沒建（只影響第一次啟動，推論）

**I9 needsConfirmation 會先取消排程中的草稿存檔**
- 在哪：`ArchiveStore.swift:100`，在 `suspendSavingForRestore` 裡（05f8aea 行號）；`cancelDraftSave` 從 #161 起是 private

**I15 還原前備份只含「第一次暫停儲存那一刻」的資料（#161 起）**
- 在哪：`ArchiveStore.swift`（05f8aea 行號）
  - :14 `draftsBeforeSuspension`
  - :79 `pendingBackupDrafts()`：不能存檔時一律回傳這份快照，可能是 nil
  - :98-99 `suspendSavingForRestore`：只有在 storageAvailable 還是 true 時記下快照，重試不覆蓋
  - :113 `discardPendingDrafts`：清掉快照，只在 adopt 時呼叫
- 為什麼：`BackupDrafts.state` 是整份 archive。確認未驗證的還原時（`LocalState.makeBackup` 的 currentAlreadyPreserved 分支），它會整份寫成一份可讀的還原前備份。所以暫停之後才出現的東西（只在記憶體的成員、草稿）都不能進這份快照。
- 誰會改：任何新的還原或匯入入口都要經過 `replaceState`，取得草稿都要經過 `pendingBackupDrafts()`
- 已知行為：啟動解密失敗時沒有快照（nil），之後打的草稿在確認還原時不會另存可讀備份（推論，跟「只在記憶體」一致）

## View 規則（#160 起）

**I10 按鈕分兩類**
- 只改記憶體的：`.disabled(storage == .unavailable)`
  - `MembersView` :91、:110、:172、:177、:421、:476（#174 後行號）；`AvatarCropEditor:148`；`StudioDashboard:367`
- 會寫檔的：`.disabled(storage != .saved)`
  - `SettingsView` :312（備份）、:444（匯出）；`MembersView` :389、:401（上傳立繪/頭像，#174 後行號）
- 立繪面板（MemberArtworkEditor）：整個面板跟著 `== .unavailable`，只有兩個上傳按鈕 `!= .saved`。柑橘 2026-12-12 決定保留這個拆法（#160 額外範圍）。
- 新增按鈕時要先判斷屬於哪一類

## Core guard

**I11 成員與記憶的修改用 canEdit 擋**
- `MemberRoster`：:19 updateMember、:27 resetMember、:39 addMember、:52 removeMember、:66 setExecutor
- `MemberLifeEngine`：:47 editMemories、:75 importMemories、:89 proposeMemories、:131 updateLife
- 已知例外：`resolveProposal`（約 :117）沒有 guard。keep:true 走 editMemories 會被擋；keep:false 直接改 memoryProposals（be706a6 就有）

**I12 寫檔或跑工作的功能用 storageAvailable 擋（只在記憶體時不開）**
- AutomationEngine 79/136、CommandRoomHub 194、DeskEngine 77/153、ImageGenerationEngine 41、LegacyProjectEngine 58/181、LiveShowEngine 158/198/225/249、LiveStageSetup 55/72、LoungeRoomEngine 68/100/116/365/414/493、ProjectFlowCoordinator 108、RoundtableEngine 72
- App 端：DeskStore 41/122、LiveStore 62、LoungeStore 46

## 結構

**I13 確認框與還原入口只在 SettingsView**
- restore / importPortable / confirm / cancel 只從 SettingsView 呼叫
- ［調整 ZCode 2026-12-19 22:14 +08:00］無畫面的還原入口有兩個，都在 Core、都經過 `BackupCenter`：`HeadlessDeskHost`（#305）和 `WorkstationHost`（#286 規劃 18 PR 3a）。

**I14 預算**
- `ArchitectureBudgetTests`：WorkbenchModel 函式 48、var 29、@Published 3，必須剛好等於；基準只能往下調
- 行數上限：原始碼 800、測試 1200；core 不能 import SwiftUI/AppKit/Combine

## 其他（不是存檔狀態）

**I16 ZCode 權杖只能是解得開的值（#162 起）**
- 在哪：`AIROOMCore/ZCode.swift`（1477814 行號）
  - :121 `isUnreadableFormat`：`enc:` 開頭但不是 `enc:v1:`
  - :303 `decrypt`：遇到這種值就丟錯
  - :125 `loadAuth`：解不開就回傳 nil，所以 `isSignedIn` 是 false，也不會啟動 app-server
- 規則：`enc:v1:` 解密後的值和明文可以當權杖，其他任何 `enc:` 格式都不能原樣送出
- 誰會讀：`CLIProcessRunner.swift:227`（執行 ZCode 成員）、`DesktopApps.swift:66`（帳號檢查、開工前檢查）
- 說明文字：`hasUnreadableSignIn`（:112）只看前綴不解密，由 `CLIProcessRunner:228` 和 `SettingsView:187` 用來挑說明
- 誰會改：之後支援 `enc:v2:os:` 的 PR。那個 PR 要讓 `isUnreadableFormat` 和 `decrypt` 一起改，不能只放寬其中一個

**I17 續接失敗時，只有「會話確定不存在」才用完整歷史重送一次（#163 起）**
- 在哪：`AIROOMCore/CLIEvents.swift`（a4793c9 行號）
  - :22 `rejectedSession`
  - :50 agy 的 `endedBeforeModel`：要同時符合狀態 `ERROR`、明確的 0 回合、明確的 0 總 token、沒有回覆
- agy（Antigravity，跑 Gemini）的條件：
  - `endedBeforeModel`、沒有串流文字
  - 回報的會話 ID 是空的或跟要求的一樣
  - 錯誤文字剛好是 `conversation "<id>" not found`
- 其他執行器：維持原規則
- 誰會用：`CLIProcessRunner.swift:321` 丟 `SessionUnavailable`，上層（:104-107）改用完整歷史重試一次
- 另一條路沒變：agy 成功但換了會話（`Antigravity.lostConversation`，:327-328）
- 已知風險：agy 改錯誤文字時，真的遺失的會話會變成每次都報錯，不會自動重建（推論）

**I18 刪除專案：先存好「已移除」的紀錄，才移副本；移不走就把紀錄寫回（#165 起）**
- 在哪裡：`ProjectRemoval.delete`，由 `ProjectFlowCoordinator.delete` 確認沒有專案在跑後呼叫（原稿是 557274a 的 `ProjectFlowCoordinator.delete` :515-550）
- 前提：`canDelete` = 沒在跑專案流程且 `storageAvailable`（只在記憶體、待確認時都不能刪）；畫面的選單和確認按鈕都用它，`delete` 內部再查一次
- 順序：查副本在不在（只有「確定不存在」才跳過移動，查不到就停）→ 存檔（移除專案和它的會議室）→ 移到垃圾桶 → 成功才改記憶體
- 移動失敗：把記憶體裡原本的紀錄寫回磁碟；寫回也失敗就保留記憶體、報副本位置並提醒不要結束 App
- 已知缺口（推論，PR 已記在 TODO.md）：存檔和移動之間斷電，副本會留在 `flows/<UUID>` 但紀錄已沒有；`protectedWrite` 換檔成功後設權限失敗，磁碟已是新紀錄但這裡當成失敗
- 沒變的：只擋 `flowRunning`，不擋會議室正在討論（be706a6 以前就這樣）

**I19 圓桌新議題：選檔只放記憶體，議題存檔成功時附件才進存檔目錄（#166 起）**
- 在哪裡：選檔 `AttachmentImporter.pickMaterial`（只讀不寫）；提交 `LocalStateStore.save(_:adding:)`（LocalState.swift :227 起）；呼叫端 `RoundtableEngine.open`
- 前提：`RoundtableStore.canOpenTopic` = `storageAvailable` 且有 persistence 且圓桌沒在跑；選檔回傳、「開新議題」、「開始準備」都看它，engine 內再擋 `storageAvailable`
- 提交順序：在 root 下的 `.material-<UUID>` 先寫好加密存檔和附件 → 附件 `moveItem` 進 attachments（不覆蓋同 ID）→ `rename` 換掉存檔（提交點）→ 成功才改記憶體、選取議題、開始準備
- 失敗：只撤回這次搬進去的附件；撤回失敗會報檔名。暫存目錄由 defer 移除
- 已知缺口（推論，PR 已記在 TODO.md）：強制結束在搬附件和換存檔之間，會留下沒被引用的加密附件或 `.material-*` 目錄；可攜式匯出會帶上沒被引用的附件

**I20 茶歇室訊息只有真的寫進房間才算送出（#171 起）**
- 在哪裡：`LoungeRoomEngine.dispatch`（dd0c4bd）回傳 Bool；擋下的條件：存檔不可用、直播中、找不到房間、沒有啟用成員、隱私檢查失敗
- 手動：`send` 回傳 `dispatch` 的結果，`LoungeStore.sendToRoom` 只在 true 時清草稿
- 排程：`AutomationServices.post` 回傳 Bool；`AutomationEngine.tick` 收到 false 就 `continue`，跟房間忙碌、`enqueueLive` 拒收一樣等；過寬限期（120 秒）由 `evaluate` 判 `.missed` 記跳過
- 不看結果的呼叫端：`ProjectFlowStore`、`RoundtableDeliberation.post`（被擋時跟以前一樣沒有後續）
- 已知缺口（PR 已記在 TODO.md）：拒收過寬限期的跳過原因寫成「App 關閉或 Mac 睡眠」；拒收期間每次 tick 重報狀態列；Windows 同樣問題未修
- 推論：存檔後隱私規則變嚴，排程每次 tick 都會被隱私檢查擋下、重報錯誤，到寬限期後記跳過（以前是記完成）

**I21 ZCode（GLM）附件（#176 起）**
- 送出前整批檢查：數量 ≤ 8、圖片 ≤ 10 MiB、PDF ≤ 20 MiB、敏感檔名、實際大小等於紀錄、圖片格式與副檔名一致、PDF 可開且未鎖。任一失敗整批不送。
- 送出後比對最後一則使用者訊息的附件紀錄；ZCode 回報讀取失敗或完成時缺檔，顯示錯誤，不自動重送。
- 工位對 ZCode 只送本輪選的檔，新工作階段不補送舊檔。
- 續談（#178 起）：送出前先讀一次歷史記下既有使用者訊息（優先用訊息 ID，否則用建立時間，時間要嚴格晚於歷史）；只有本輪使用者訊息之後的紀錄才拿來串流、判斷完成和核對附件，完成後直接用已核對的回覆。歷史認不出時送出前就報錯，不另開對話。
- 讀回傳時只略過 `"url":"data:image/<png|jpeg|gif|webp>;base64,` 的內容（#184 起斜線寫成 `\/` 也算）；一般 JSON 仍限 16 MiB，單張略過上限 20 MiB，超過就結束這一輪並報錯。

**I22 確認覆蓋前要重新確認可以還原；忙碌時不能用掉待確認的那一份（#305 起，2026-12-24 正式加入）**
- 在哪裡：`BackupCenter.confirm` 先看 `host.canRestore`，成立才 `takePendingConfirmation`；`replace` 開頭同樣檢查。Mac 和無畫面宿主都走 `BackupCenter`，`canRestore` 都由 `Workstation.canRestore` 判斷
- 忙碌包括工作進行中、OBS 收尾中、記憶提案中。這時按確認沒有作用，問題留著，安靜下來後可以再按
- 防重入：`isRestoring` 期間不接受第二次確認、取消或還原

**I23 指定了房間就只對那個房間動作；ID 失效時不可改送目前選取的房間（#310 起，2026-12-24 正式加入）**
- 在哪裡：`LoungeStore.roomID(_:)` 只在沒有指定 ID 時用目前選取；指定的 ID 交給 `LoungeRoomEngine`，找不到就不做事
- 誰會傳 ID：圓桌的續談、選人和會議記錄，圖片的 `submitImage`，排程的 `AutomationServices.post`

**I24 停止只重送給還沒接受取消的工作；開播和收播一對一（#312 起，2026-12-24 正式加入）**
- 取消：工位（`DeskEngine`）、直播（`LiveShowEngine.cancelRun`）和圖片（`ImageGenerationEngine`）在執行器接受取消後才算停止，沒接受的下次再送
- 開播：`showStarted` 返回後才設 `broadcastNeedsEnd`，`endBroadcastIfNeeded` 清掉它再呼叫一次 `showEnded`。開播前已停止就不開播，開播途中停止只收播一次
- 全部停止：`Workstation.stopAll` 依序停止六種工作，前一個停完才看下一個是否還在跑，指揮室另外收尾

## 異動紀錄
- #159（6318b6b）：I5 加上 memoryOnly=false
- #160（85611ad）：新增 I3、I10；I11 的 importMemories/proposeMemories 與 MemberRoster 四個函式改成 canEdit；ignoreAttention 改成 canEdit；立繪面板拆分經柑橘決定保留
- #161（05f8aea）：新增 I15；I2、I5、I9 的寫入點從 WorkbenchModel 搬到 `ArchiveStore.suspendSavingForRestore`；更正 I7 對 #160 的錯誤描述
- #162（1477814）：新增 I16；沒有動到 I1–I15
- #161 已合（81e9030）
- #163（a4793c9）：新增 I17；沒有動到 I1–I16
- #162、#163、#164 已合（main 04abb6d），之後兩個 TODO.md commit（857a7ea、437e7a7）
- #165（557274a）：新增 I18；I4、I12 多一個寫檔功能在 core 擋 storageAvailable；沒有動到 I1–I3、I5–I11、I13–I17
- #165 已合（302f29d）
- #166（2df8008）：新增 I19；I4、I12 多一個寫檔功能在 core 擋 storageAvailable（圓桌選檔不再寫檔）；沒有動到 I1–I3、I5–I11、I13–I18
- #170（e6a63c5，只改文件）：HANDOFF_MAC.md 把 N1 標已修，TODO 拆條移已完成。I1–I19 都不涉及，沒有新增不變量。注意：N1 是 #159 直接改在 WorkbenchModel，#161 才搬進 `ArchiveStore.suspendSavingForRestore`。
- #171（dd0c4bd）：新增 I20；I1–I19 都沒動到（tick 仍先擋 storageAvailable，dispatch 的存檔檢查沒變）
- #171 補驗收（be7e515）：只加 docs/verification 和 TODO 一行，程式沒變；I20 照舊
- #173（0bfdc33）：I4/I12 的 core guard 多一個入口：`MemberLifeEngine.resolveProposal` 開頭擋 `canEdit`（只在記憶體時照常）；已知缺口：`proposeMemories` CLI 回來後沒再檢查（TODO 已記）。I1–I3、I5–I11、I13–I20 沒動
- #172（9fbbc38，只改 TODO 規則段）：加「驗證」動作和 ZCode 署名。I1–I20 不涉及。已合（7685329）；#173 已合（a0b9805）
- #174（a62fdb1）：成員頁說明改成 `MembersView.saveHint(storage, language)` 依 `StorageStatus` 三種狀態回不同句子（switch 無 default）。只動顯示文字，所有 `.disabled(...)` 條件和 `canEdit` 沒變；I1–I20 不涉及，沒有新增不變量。說明文字現在跟 `model.storage` 一致（之前只在記憶體時寫「會直接儲存」是錯的）
- #174 已合（3739191）；之後 #175（Codex PDF，af8a161）由別人審、已合。#175 沒有碰存檔狀態、canEdit、persist 或 `.disabled`，I1–I20 不受影響
- #176（cee4d5b）：新增 I21；沒有碰存檔狀態，I1–I20 不受影響。`Executor.acceptsFiles` 加入 zcode，影響匯入、工位、圓桌和 ChatView 說明
- #176 已合（14a69d3，含 TODO 4813307）
- #178（4fa117e）：I21 加續談分界（`ZCodeResumeBoundary`）；新對話流程不變；I1–I20 不受影響
- #178 疊上 Claude 的 b911246（純重構：runTurn 續談/新對話差別移到 `ZCodeTurnScope`，行為不變）、7fa9984 與 ec3b7fb（只改 TODO）；I21 不變
- #178 已合（326ffad）。#179（3ec9c28）：只改附件提示文字（`ChatView.attachHelp`、`filesNotSupported` 名單），擋檔行為不變；I1–I21 不受影響
- 2026-12-13 11:58 #179 複審（head d9c26ad，四個新 commit 98a4629..d9c26ad）：新增 `AttachmentError.unsupportedTextOnly`，只在工位 `addToMessage` 對不收檔的成員（DeepSeek）改說明；圓桌 `pickMaterial`、ZCodeTurnInput 的 `.unsupported` 不變。只動說明文字，不碰存檔、草稿、附件儲存，I1–I21 不受影響。CI 842 tests、17 skipped、0 failed；反向 patch `git apply --check` 通過；mergeable clean。
- 2026-12-13 12:01 #179 已合（fc01fab）。
- 2026-12-13 12:18 #180（head 818236a，GangeWang/roundtable-withheld-files-note）：圓桌獨立準備時，不收檔的成員（DeepSeek）題目後面加一段列出它拿不到的圖片／PDF 檔名；檔名去換行和「」、截 120 字。只改題目文字，不碰存檔、附件儲存或 I19 的選檔／提交流程；RoundtableEngine 新增兩行在 144 行之後，I 清單引用的 RoundtableEngine 72 不變。I1–I21 不受影響。CI 844 tests、17 skipped、0 failed；反向 patch 可套用；mergeable clean。疊 b71571e（TODO 雜項：互評、匯總沒附件也沒提，推論）。
- 2026-12-13 13:06 #180 已合（c430fd5）。#181（head 20d6d37，roundtable-pick-problems）：只改 `NewRoundtableSheet` 顯示（選檔問題全部用換行接起來、拿掉 lineLimit(3)），新增 `static pickProblem`。不碰 core、存檔、I19 的選檔／提交流程；`RoundtableStore.pickMaterial` 不變。I1–I21 不受影響。CI 845 tests、17 skipped、0 failed；反向 patch 可套用；mergeable clean。疊 TODO 雜項一條（表單可能被長訊息撐高，推論）。
- 2026-12-13 13:45 #181 已合（20673d2，含 5bb2a82：錯誤說明上限 9 行＋滑鼠停看全文，解掉我記的表單撐高疑慮）。#182（head 48de68f，roundtable-pick-blocked-notice）：`RoundtableStore.pickMaterial` 在 `canOpenTopic` 為 false（存檔不能用／沒有 persistence／圓桌在跑）時，回傳的 problems 多一句說明；檔案照舊不加入、不寫檔。I19 選檔只讀、提交才寫的流程不變（guard 在任何讀寫之前就回傳）。I1–I21 不受影響。CI 845 tests、0 failed；反向 patch 可套用；mergeable clean。
- 2026-12-13 13:55 #182：擁有者決定 `pickBlocked` 維持 internal（只有 store 和測試用，不違反 I），不疊修正。
- 2026-12-13 14:55 #182 已合。#183（已合 63b53d1，head 17a2e0b）：移掉 core 的 `AttachmentImporter.importMaterial`（沒有正式呼叫者），兩個測試改用 `pickMaterial`。圓桌只剩 I19 的「選檔只讀、提交才寫」一條路，I19 更單純；I1–I21 不受影響。CI 845 tests、0 failed；反向 patch 可套用。
- #184（head c328f28，codex/fix-zcode-image-escape）：I21 讀回傳的略過規則加上 `\/` 寫法；16 MiB／20 MiB 上限不變。只動 `ZCodeReplyLine`，不碰存檔；I1–I20 不受影響。CI 849 tests、0 failed；反向 patch 可套用；mergeable clean。
- #184 疊 5f42202（TODO 雜項：url 冒號後空格或 / 斜線不會略過圖片，推論）。
- #184 疊 8c83f96（TODO 那條補程式位置、觸發寫法、建議修法、要加的測試；擁有者交給 GPT 修）。
- 2026-12-13 16:25 #184 複審（GPT 修復 9139643、a98d777）：`ZCodeReplyLine` 改成跨分段的狀態機，認 url 鍵（含跳脫鍵名）、冒號前後空白和換行、標頭裡的 \/ 與 Unicode 跳脫。I21 的略過規則改為「解碼後等於 data:image/<png|jpeg|gif|webp>;base64,」；單張 20 MiB 依傳輸位元組算、保留的 JSON 仍限 16 MiB（候選標頭暫不計）。新行為：url 鍵後、值前遇到行尾會把換行當空白，等下一行（推論疑慮已放 TODO）。不碰存檔；I1–I20 不受影響。疊 3f685a1（補測）、11adc5c（更正 TODO 誤轉字元＋推論）、驗證 commit；CI 858 tests、0 failed；mergeable clean。
- 2026-12-13 #185（head 28bec36，base 53829cf = #184 合併點）：`ZCodeReplyLine` 只在等 `url` 的冒號或值時遇到實際換行，才記下新行起點；新行以 `{` 開頭且能單獨解析成完整物件時捨棄殘缺前段，交出新回覆。兩段尚有歧義時各自限 16 MiB，交出時仍限 16 MiB；單張圖片 20 MiB 不變。呼叫端 readLoop 不變。I21 行為：url 冒號前後的合法換行、巢狀物件值仍照舊；新增「殘缺 url 行不吞掉下一筆回覆」。I1–I20 不受影響。CI 866 tests、17 skipped、0 failed；反向 patch `git apply --check` 通過；mergeable clean。沒有新增推論進 TODO。
- 2026-12-13 17:28 #185 疊上 Claude 的 32e1365（只改 TODO 雜項：多行排版 JSON 時 url 物件值可能被誤當成新回覆的推論）；程式碼和 I21 不變。
- 2026-12-13 #186（head 6138297，base f0d0863 = #185 合併點，含 32e1365）：`DeskEngine.submit` 在 storageAvailable 等既有 guard 之後、讀歷史和建立對話之前，依成員當下的程式檢查本輪圖片和 PDF；不收就提示並 return false，草稿和附件留著，不建對話、不呼叫 CLI。歷史附件不擋純文字續談。重送規則（ZCode 只送本輪、Codex 不重送 PDF）等價保留，I21 不變；I4/I12 的 guard 順序不變；I1–I21 不受影響。CI 869 tests、17 skipped、0 failed；反向 patch `git apply --check` 通過；mergeable clean。沒有新增推論進 TODO。
- 2026-12-13 19:40 `codex/fix-desk-missing-text`（d79a67b，疊在 #186 的 6138297 上，尚無 PR）：`DeskEngine.submit` 在執行器檢查後逐份讀本輪文字檔，讀不到就提示檔名、return false，草稿保留，不建對話、不呼叫 CLI。仍在 storageAvailable 等 guard 之後、任何寫入之前；I1–I21 不受影響。反向 patch `git apply --check` 通過。沒有 PR，所以 CI 沒跑（macos.yml 只跑 pull_request 和 push main）。
- 2026-12-13 19:40 `codex/fix-desk-text-budget`（8814397，疊在上一條上，尚無 PR）：新增 internal `AttachmentPolicy.inlineResult` 回傳內嵌文字和整份被略過的檔名，`inline` 介面和結果不變（圓桌、生圖不動）；工位有檔名被略過就提示、return false。I1–I21 不受影響。反向 patch 通過。CI 沒跑（同上）。疊上 Claude 的 2a1fecc（只改 TODO 雜項：點名的小檔縮短沒用的推論）。
- 2026-12-13 19:56 開 #187（missing-text，base #186 分支）、#188（text-budget，base #187 分支）。CI：#187 871 tests、#188 875 tests，各 17 skipped、0 failed；兩個都 mergeable clean。
- 2026-12-13 20:15 #187、#188 合進了堆疊分支而非 main；開 #189（codex/fix-desk-missing-text → main，head bb8e7cb）補進。對 main 差異只有兩個修正、驗證文件、TODO（含 Claude 2a1fecc），和審過的內容相同。CI 875 tests、17 skipped、0 failed；mergeable clean。
- 2026-12-13 20:17 #189 已合（50db7e3）；#187、#188 的修正和 2a1fecc 都已在 main。
- 2026-12-13 20:35 #190（head 4b5ec3c，base main 50db7e3）：`inlineResult` 加 internal 參數 `allowSmallRemainder`（預設 false），工位傳 true：剩 1–200 字時仍可附上整份放得下的小檔；提示改成請縮短前面的文字檔。`inline` 和圓桌、生圖行為不變。I1–I21 不受影響。CI 878 tests、17 skipped、0 failed；反向 patch 通過；mergeable clean。沒有新推論。
- 2026-12-14 09:45 #253（head c7a9d46→疊 Claude 59e5b1f，base main 15920dd）：ApplePDFRenderer 移到新模組 AIROOMApplePDF，核心經 package 的 PDFPageRendering 注入；CLIProcessRunner()/CodexAppServerRunner() 無參數 init 移到 AIROOMApplePDF（對外 API 破壞，README 有寫）；架構測試禁 core 匯入 PDFKit/AIROOMApplePDF，加 otool 檢查兩個 CLI。I1–I21 不受影響。注意：本帳本 #191–#252（13 個合併）沒經這個 thread 審，累積檢查只針對 #253 碰到的部分。CI 918 tests、17 skipped、0 failed；mergeable clean。推論（AIROOMApplePDF 在 baseTargets，非 macOS 建置會卡在 #error）記進 TODO 雜項 59e5b1f。
- 2026-12-14 09:50（Claude）#253 疊 c0f9c74：TODO #213 條目補［驗證 Claude 2026-12-14 09:44］。CI 918 tests、0 failed；mergeable clean。

- 2026-12-14 10:16（Claude）#257（head b7fd9da，base main df7d057，含 #253）審查，疊 cb512df（TODO）。
  - I18 更新：刪除改為「先寫加密回執 `.pending-project-<UUID>`（flow、room、`flows/<UUID>` 的 dev/inode/birthtime）→ 存檔移除 → 移入垃圾桶只用身分相符的目錄 → 清回執」。存檔失敗或移動失敗寫回後清回執。重開時專案清單列出未完成的刪除，身分相符才可復原（專案設暫停、房間加回，拒絕重複 ID/資料夾/房間）。原本「存檔與移動之間斷電留下孤兒副本」的缺口已補上。
  - I18 新缺口（推論，已記 TODO 雜項）：刪完才中斷或回執清不掉時，清單一直顯示「找不到原副本」，沒有忽略方法。
  - I19 更新：附件交易改為 `.material-<UUID>`＋標記檔（自身 inode、附件 ID），附件 `link()` 裝入，存檔 rename 提交；load／save(adding:)／exportPortable 都在 root 的 flock 內先 recover。未提交只撤回 inode 相同的連結，已提交只清暫存。無標記的舊暫存目錄保留不動（刻意，可能由備份引用）。原本「強制結束留下未引用附件或暫存目錄」的缺口已補上。
  - 新增限制：附件寫入需要同磁碟區硬連結與目錄鎖（root 在 Application Support，正常情況符合）。非 macOS（protector 為 nil）有副本時刪除會被拒，現在只支援 Apple 平台，不影響。
  - CI b7fd9da：943 項，926 通過、17 跳過、0 失敗。

- 2026-12-14 10:43（Claude）#264（#215 App→core 搬移，head d0bd77f，base main 78de38e）審查，疊 TODO commit。
  - 全部中止（Workstation.stopAll）：順序 desk→lounge→roundtable→legacy→project→live，每一項當下才檢查 isRunning，最後一定跑指揮室 stopAll，和原本相同。
  - 還原（BackupCenter，core）：canRestore 五個條件不變；採用存檔順序（丟草稿→替換→storageAvailable→重載指揮室→prepareWorkspace→重載畫面→persist→背景工作）不變；needsConfirmation 先凍結草稿再關寫入、memoryOnly=false；取消與確認後失敗都進只在記憶體。I1–I21 相關的儲存三態規則不變。
  - 草稿（ChatDraftBook，core）：800ms 延後、30,000 字、凍結快照規則不變。找開啟話題的規則和 ArchiveState.openTopicIndex 重複（推論，TODO #266）。
  - OBS：OBSController 改發布整份 snapshot，畫面讀 snapshot。
  - CI d0bd77f：951 項，934 通過、17 跳過、0 失敗（+8 新增，無消失）。整合後 Mac 複驗另開 #265。

- 2026-12-14 12:35（Claude）#268（#267 啟動順序移到 core，head db7919f，base main c3ea17e＝#264 合併）審查，疊 TODO commit。
  - LaunchSequence.run 和原 finishLoading 逐行相同：解密失敗先 storageAvailable=false 再報錯；可寫才 prepareWorkspace／persist／計時器／開窗；停用背景工作就結束；模型清單、用量觀察（弱持有）、帳號檢查在不可寫時仍跑；最後一定標記載入完成。I1–I21 中和啟動不寫壞存檔相關的條件不變。
  - CI db7919f：955 項，938 通過、17 跳過、0 失敗（+4 新增，無消失）。Mac 實機複驗另開 #269。
- 2026-12-14 16:19（Claude）#270（head 376edeb，base main 6df2748 = #268 合併點）＋疊 bb08fe8（只改 TODO）：
  - 找開啟話題收斂成 `SavedState.openTopicIndex(for:)`（存檔順序最後一個未封存），`ArchiveState`、`DeskEngine`、`ChatDraftBook`（含還原前備份對副本查詢）共用；規則本身沒變。
  - 工位草稿協調搬到 core `DeskDraftCoordinator`（載入、重載、切換、附件增刪、送出）。上面「有 guard 的」那行的 `DeskStore` addAttachments 改在 `DeskDraftCoordinator.addAttachments`，仍先 guard `storageAvailable` 和 `persistence`。
  - `ChatDraftBook` 改由協調器建立，`BackupCenter` 拿 `desk.drafts`，仍是工位用的同一個物件，所以 I9（暫停前取消延後存檔）和 I15（`pendingBackupDrafts()` 凍結）作用在同一份待存清單。`DeskEngine` 的 state 從 `ArchiveStore` 改成 `archiveStore.state`（`ArchiveState`），寫入和通知路徑相同。
  - I1–I21 不受影響。CI 961 tests、17 skipped、0 failed，和 main 955 項逐名比對只多 6 項新案例。mergeable clean。Mac 實機複驗 TODO＋issue #271。沒有新增推論。
- 2026-12-14 17:04（Claude）#272（head 7e8ae45，base main c6f2be3 = #270 合併點）＋疊 TODO commit：
  - I18 補充：`.pending-project-<UUID>` 回執多一條清除路徑 `ProjectDeletionJournal.dismiss`，只在使用者確認後走。條件：副本路徑 `lstat` ENOENT（讀不到、別的目錄、符號連結都不算）、沒有專案在執行、`writableStore` 存在、存檔沒有這個專案、回執密文 SHA-256 與列清單時相同，且確認當下副本仍不存在。只 `unlink` 該回執，不碰主檔、`flows`、垃圾桶、其他回執。
  - 正常刪除、復原流程和存檔格式沒變。清單在副本身分對不上時文字改成「無法確認原副本」，不給移除也不給復原。
  - I1–I21 不受影響。CI 965 tests、17 skipped、0 failed，和 main 961 項逐名比對只多 4 項新案例。mergeable clean。Mac 實機 TODO＋#273；提示文字推論 TODO 雜項＋#274。
- 2026-12-14 17:47（Claude）#272 新增 015ed84（修 #274）＋疊 2291756（只改 TODO）：
  - I18 補充：`dismiss` 讀回執得到「不存在」時，再用 `lstat` 確認路徑沒有檔案才當成已移除、直接返回（不寫任何東西）；回執存在但讀不了仍丟錯、不刪。
  - 確認時有專案執行改丟 `ProjectDismissalError.projectRunning`（package），不能寫入仍是 `fileWriteNoPermission`。畫面在 `canDeleteFlow` 變 false 時重新整理但保留提示。
  - I1–I21 不受影響。CI 968 tests、17 skipped、0 failed，和 main c6f2be3 的 961 項逐名比對只多 7 項（#272 全部新案例）。Mac 實機併入 #273。
- 2026-12-14 19:00（Claude）#275（head 345edd6，base main c635a35 = #272 合併點）＋疊 TODO commit：只改 TODO 和新增 `docs/verification/MacAcceptance272.md`，沒有程式差異，I1–I21 不受影響。CI 968 tests、17 skipped、0 failed，和 main c635a35 逐名相同。實機結果是 Codex 的紀錄，我沒重跑；對照原驗收步驟，缺口開 #276（Mac），OBS 第一次切場景逾時開 #277（雜項）。TODO 被移動的 37 行原文逐行保留，新增只有 Codex 的 12 條驗證、11 條解決。

- 2026-12-14 19:49 #278（codex/mac-qa-followup-276，Closes #276 #277）：只改 RecoveryTests（+59，1034 行）、docs/verification/MacAcceptance275.md、TODO（兩條 Claude 項目原文 8 行逐字移到已完成並加 Codex 驗證／解決）。沒有產品程式差異，be706a6..PR 累積的產品碼和 c635a35 相同，I1–I21 不受影響；新測試補強 I9/I15（換話題後還原前安全副本只存開啟話題的待存草稿）。CI 969（952/17/0），和 main 逐名只多新測試。疊 Claude 驗證署名一行。#277 底層開檔等待原因仍未定。
- 2026-12-14 19:57 #278 追加：擁有者決定 #277 改列雜項觀察，開 issue #287，TODO 雜項加 4 行＋空行（e7c2d40）。中途 ecc1d38 腳本出錯把 TODO.md 清空並推上 PR 分支，fe24de3 從 fb47c98 還原；fb47c98..e7c2d40 淨差異只有那 5 行。

- 2026-12-14 21:06 #289（codex/mac-pdf-targets-262，Closes #262）：Package.swift 把 AIROOMApplePDF 與 AIROOMCoreTests 對它的依賴移進 #if os(macOS)；AIROOMNative 照舊依賴它，CLI 不依賴。15 個測試改用 UnexpectedPDFRenderer（XCTFail＋throw），FixturePDF/chart 改成 Fixtures/ 下三份固定測資（產生程式移到 docs/verification，內容一致）。新增 core-linux.yml：目標圖＋測試匯入檢查必過，Core 編譯 continue-on-error（#286 追蹤）。沒有產品 Sources 差異，I1–I21 不受影響。macOS CI 969（952/17/0）和 main be186b1 逐名一致。疊 Claude 驗證署名＋雜項 #290（Linux 匯入檢查不掃子資料夾）。

## 2026-12-14 22:05 #291（codex/core-baseline-279，`b2aefcf`，Closes 無；#279 規劃 03）
- 自身差異：產品碼只在 `DeskStore`、`WorkbenchModel` init 加 `draftScheduler: (any DraftSaveScheduling)? = nil`，nil 仍落到 `MainDraftScheduler`；其餘是測試（DeskReplayTests、MacReplayHost、CoreReplayHost、desk-replay.json 16 檢查點）、`Scripts/test-headless.sh`、文件、README。
- 不變量 I1–I21：產品行為未變，全部不受影響。WorkbenchModel 379 行，函式／var／@Published 數沒增加。
- CI：macOS 971（954／17／0），和 main `86698bc` 逐名只多 2 項 Native DeskReplayTests；無畫面腳本另跑 2 項通過；Linux core 成功。
- 注意：CoreReplayHost 是測試裡另寫的組裝，和日後正式無畫面宿主可能分岔（#281、#286）；基準照實凍結了 #280 要改的三項現況，那些改的時候要同步更新 JSON。
- 疊了 9a6bfcb（TODO +1 行 Claude ［驗證］），numstat 1/0。

## 2026-12-14 23:10 #295（codex/core-settings-280，`22da94c`；#280 規劃 05、#293）
- 自身差異：`NativeSettings.userName` 加 `didSet` 截 40 個 Character（`init(from:)` 不觸發，舊長稱呼保留）；`WorkbenchModel.updateSettings`、`showIgnoredAttention` 加 `guard archiveStore.canEdit`；設定頁稱呼、語言、CLI 路徑、工作資料夾、自動更新開關、放行檔案勾選、「顯示已忽略」加 `.disabled(!canEdit)`；`StudioDashboard` 忽略鈕從 `== .unavailable` 改 `!canEdit`（等價）。
- I5 補強：原本設定與重新顯示提醒在 `.unavailable` 時仍可改記憶體（#291 觀察），現在 Model 層擋住。I1／I10／I11 一致：這些都屬「只改記憶體」那類，用 canEdit。其餘不變量不受影響。WorkbenchModel 函式數未增加。
- CI：macOS 977（960／17／0），和 main `959c642` 逐名只多 4 項 WorkbenchSettingsTests；Linux core 成功。
- 疊 1c37521（TODO +6／-0）：#280、#293 底下 Claude ［驗證］，Mac 沒測到的路徑新增 #296（完整 App 還原待確認停用＋稱呼 40 字、注音組字推論）。

## 2026-12-14 23:57 #295 再驗收（head ba8d188 → 疊 73154f9）
- 1c37521 之後只有 gange/Codex 的 ba8d188：TODO +7／-0，記 #296 完整 App 實測結果，新開 #297（點進稱呼欄就把舊長稱呼截到 40 並寫回，main 959c642 也重現，非 #295 引入）。產品碼與上次相同。
- I5 確認：等待確認時 ContentView `.disabled(unverifiedSafetyCopy != nil)` 停用整個背景，連還原、手動檢查都不能按；#296 驗收第一項是我寫錯。
- CI ba8d188：macOS 977（960／17／0），逐名同上次；無畫面 2 項、Linux core 成功。
- 疊 73154f9（TODO +2／-0）：#296 更正、#297 靜態推論（setter 不比對舊值；建議 `didSet` 只在 `!= oldValue` 時截斷）。

## 2026-12-15 09:45 #298（codex/settings-batch-297，`87f694c`；Closes #290 #293 #296 #297）
- 自身差異：`NativeSettings.userName` didSet 只在 `!= oldValue` 截斷；SettingsView 稱呼、CLI 路徑、工作資料夾用 `editedText`（utf8 相同就不呼叫 setter，不 persist）；AutomationStore／LiveStore 的配額判斷改用 Core `QuotaSignal.blocks`（已過 resetsAt 的視窗不擋，未知時間仍擋），LiveStore 加可注入 `quotaNow`；core-linux.yml 用 globstar+dotglob 遞迴列共用測試，空集合失敗。
- 不變量：I5／I10 不變（.disabled 與 updateSettings 守門仍在）；無存檔格式改動；I14 WorkbenchModel 未動。I1–I21 不受影響。
- CI：macOS 980（963／17／0），和 main `e922319` 977 項逐名只多 3 項新測試；Linux core 檢查通過，Core 編譯照預期失敗（continue-on-error，#286）。本機 bash 驗 glob：頂層、含空格、隱藏子目錄都列到，空集合 exit 1。
- 一個 PR 綁三個修正（#297、#293、#290），與「一次一個改動」規則不同，回報給使用者。未推 commit（使用者早上檢查指示）。
- 追加 09:45：使用者說不拆、TODO 照加。疊 2c63a13（+6：#297／#293／#290 Claude ［驗證］、Mac 沒測到的路徑新增 #299）、f416fc5（+1：#299 暫時沒辦法測，擁有者帳號額度太多）。#299 issue 內文同步註明。CI f416fc5：980（963／17／0），clean。

### 2026-12-15 10:10 #300（head 0d7d067 → 疊 d6794b6，base main 081e1bd，Closes #280）
- 內容：Core 新增 `WorkstationSettings`、`Workstation.Attention.ignore/showIgnored`；`StateRecovery.missingRoom`；`LaunchSequence` 在 `selectInitialRoom` 前補茶歇室；`LoungeStore.selectInitialRoom` 不再建房；`RoundtableEngine.canOpenStoredTopic`；WorkbenchModel 函式上限 46→42。
- 對 be706a6..PR：I5（覆蓋層）不變；I8 啟動順序多一步記憶體內補房，寫檔仍只在 storageAvailable；I10 `== .unavailable` → `!canEdit` 等價；I12 圓桌仍看 storageAvailable 和 running；I14 預算下修。其他不受影響。
- CI：987 項（970/17/0），對 main 980 只多 7 新測試；headless 4。
- 測試紕漏：Mac 測試沒專門測 persistence 為 nil 時 `canOpenStoredTopic`；改壞會不會失敗只做靜態推論。
- 疊：d6794b6 TODO +1（#280 驗證署名）。沒加新的實機項目（模型層變更，兩個 host 都有回放測試；啟動流程由最終實機驗收涵蓋）。

### 2026-12-15 10:35 #301（head 215e6f3 → 疊 97d0eee，base main 9dc5bd6，#281 不結案）
- 內容：`DeskEngine.activeRuns` 改成 running(UUID)/stopping；受理停止後不再重送取消，串流進度與遲到成功都丟掉（以 cancelled 走失敗分支、清 session）；`updateReply` 多比對 topicID；`AutomationEngine` deinit 取消 scheduleTimer。
- 對 be706a6..PR：I17 不受影響（停止後清 session 是既有「未確認就下次重開」的路徑，不是重送）；I4/I12 寫檔入口沒變；I14 沒加 WorkbenchModel 成員；其他不涉及。沒有新增不變量（候選：工位每次工作的回呼只在仍是 running(同一 runID) 時寫回）。
- CI：990 項（973/17/0），對 main 987 只多 3 新測試；headless 4。
- 測試紕漏：topicID 檢查是多一層保護，沒有測試會因它失敗（工作中 newTopic/openTopic 都擋 idle）。
- 疊：97d0eee TODO +1（#281 驗證署名）。沒加實機項目（#281 仍開著，驗收步驟已含反覆停止與遲到回覆）。

### 2026-12-15 11:05 #302（head 8eb422f → 疊 bba02a1，base main 9dcd7f6，#281 不結案）
- 內容：新增 `WillChangeObservers`／`WillChangeSubscription`（弱引用、取消即時、派送中新增下次生效）；`ArchiveState`、`ActivityState` 的 willSet 先呼叫舊 `onWillChange` 再分送訂閱；`ArchiveStore`、`AgentActivity` 改用訂閱；headless host 移除自管清單。補 #301 話題 ID 的回歸測試。
- 對 be706a6..PR：I5 依賴 objectWillChange 刷新畫面，轉接器仍會送；其他不變量不涉及，沒有新增不變量。正式 App 每個狀態只有一個轉接器，使用者行為不變。
- CI：997 項（980/17/0），對 main 990 只多 7 新測試；headless 4；相關檔案無新警告。
- 測試紕漏：派送中取消/新增只在 ActivityState 測（共用同一個 helper）；headless host 丟掉取消閉包就會解除訂閱，跟以前不同，只影響測試宿主。
- 疊：bba02a1 TODO +1（#281 驗證署名）。沒加實機項目。

### 2026-12-15 11:40 #303（head 144ca56 → 疊 ed19612，base main 5cae528）
- 內容：`DeskEngine.setReplyModel` 改用 `index(of:)`＋topicID 比對（同 updateReply）；補 Mac 圓桌 persistence=nil 拒開題測試（#300 缺口）、舊回呼→訂閱→onMembersChange 順序測試（#302）；DeskReplay.md 加反向檢查步驟。
- 對 be706a6..PR：I12 圓桌仍需 storageAvailable 且現在連 persistence 都有測試；I4 寫檔入口沒變；其他不涉及。正式使用中忙碌時不能換題，模型名寫入行為不變。
- CI：999 項（982/17/0），對 main 997 只多 2 新測試；headless 4。
- 疊：ed19612 TODO +2（#281、#280 各一條驗證署名）。沒加實機項目。

### 2026-12-15 12:16 #304（head 689dfd9 → 疊 f28c5a7，base main e7c7ad2，#281 不結案）
- 內容：新增 package `DeskSession`（engine＋editing＋backups，共用同一份 ChatDraftBook）；Mac `DeskStore.make` 回傳 (desk, backups)，`WorkbenchModel` 改用；`DeskStore.drafts` 拿掉；headless host 改用 DeskSession。fileAccess nil = 原本預設 PlatformDefaults，report 同原本。
- 對 be706a6..PR：I9（needsConfirmation 先取消排程中的草稿存檔）、I15（還原前備份內容）都靠同一份 ChatDraftBook，兩端原本就共用、現在由組裝保證；I7、I8 順序沒動；I14 WorkbenchModel 成員數不變。沒有新增不變量（候選：備份與輸入必須共用同一份 ChatDraftBook）。
- CI：1000 項（983/17/0），對 main 999 只多 1 新測試；headless 4。
- 疊：f28c5a7 TODO +1（#281 驗證署名）。沒加實機項目。

### 2026-12-15 13:10 #305（head fb3cfcc → 疊 1bc19ff，base main 76bfd6a，Closes #281 #292）
- 內容：Core 新增 public `HeadlessDeskHost`（載入、還原、工位操作、observeWillChange）；`LaunchSequence.prepare` 抽出（Mac `run` 呼叫它，順序不變）；`StateRecovery.recoverCommands` 抽出（CommandRoomHub 改呼叫，等價）；測試轉接器 CoreReplayHost 改走正式入口；共用重播新增工作中還原被擋。
- 對 be706a6..PR：I5（待確認時 `ready` 擋所有輸入，測試 D 覆蓋）、I6（restore 與 confirm 前都重查 canRestore，測試 D、F 覆蓋）、I8（prepare 順序和原 run 相同）、I4/I12（draftChanged、removeAttachment 擋 storageAvailable；addAttachments 由 coordinator 擋；submit 由 engine 擋）、I11（updateMember 走 roster）。I13 不適用：無畫面宿主沒有畫面，確認入口是 API，不是 View。I14：WorkbenchModel 沒動。
- 推論（未測）：`restoring` 防重入、draftChanged/removeAttachment 的 storageAvailable 守門在 HeadlessDeskHostTests 沒有專門測試；拿掉不一定有測試失敗。
- 新不變量候選：I22 無畫面宿主確認還原前要重查 canRestore（確認時忙碌不能消耗待確認副本）。尚未加進清單。
- TODO：Codex 把「整串結束後」標題改成「Mac 完整驗收（#283 之後、#279 規劃 12 簽核前）」，#237 原文 I1–I17 改寫成 I1–I21。commit 寫「依使用者決定」，GitHub 上查不到使用者留言，待使用者確認。（2026-12-15 13:17 使用者說明：core 搬完後 Windows 貢獻者才能進來，進來前要有基準，所以排程照 Codex 的改法；整串結束時要不要再做一次，待定。）
- CI：1006（989/17/0），對 main 1000 多 7 個新測試；headless 5；core-linux 錯誤和 main 相同（#286）。
- 疊：1bc19ff TODO +2（#281、#292 驗證署名）。沒加實機項目（#236 涵蓋）。
- 13:20 補疊 ffefad3 TODO +8：使用者說整串結束時「也要」再總驗收一次，新增「整串結束後（B 段做完）」三項，issue #306–#308（label 雜項）。#235–#237 維持 A 段基準。

### 2026-12-15 13:55 #310（head 85942b3 → 疊 823ab4b，base main 1e3865e，Closes #309）
- 內容：`LoungeStore.roomID` 只有 nil 才用 activeRoomID；明確 ID 交給 LoungeRoomEngine（resume/pickHand/writeMinutes 都 `index(of:)` 找不到就 return）。呼叫端：RoomView 不傳 ID（不變）；RoundtableView continue/pickHand 和 RoundtableEngine.conclude 傳議題房間 ID（房間不在時不再誤送到目前茶歇室）。另補 6 項 HeadlessDeskHostTests（重入、memoryOnly 守門，補上 #305 我指出的缺口）。
- 對 be706a6..PR：I4（writeMinutes 仍擋 storageAvailable）、I20（茶歇室訊息只在真的寫進房間才算）方向一致：失效房間不寫、不呼叫。其他不變量不受影響；I14 WorkbenchModel 沒動。
- 新不變量候選：I23 房間操作指定 ID 失效時不得改送目前選取房間（只有省略 ID 才用目前選取）。尚未加入清單。（I22 候選是 #305 那條。）
- repo 根目錄新增 invariants.md：Codex 收錄本檔截至 #304 的快照，加「使用前先讀」段。之後本檔與 repo 版本會分開更新，哪份為準待使用者決定。（2026-12-15 14:05 使用者決定：repo 版留著，一直和本檔保持同步；之後每次審查兩份一起更新。）
- CI：1015（998/17/0），對 main 1006 多 9 新測試；headless 5；core-linux 錯誤與 main 相同。
- 疊：823ab4b TODO +1（#309 驗證署名）。沒加實機項目。
- 14:04 同步：repo 根目錄 invariants.md 補到最新（#305、#310 紀錄、兩條不變量候選），疊在 #310。

### 2026-12-15 14:40 #312（head 8af7b96 → 疊下一個 commit，base main e4cad21，Closes #311）
- 內容：LiveShowEngine `cancelRun` 只在 runner.cancel 受理才從 runIDs 移除（拒絕可重試）；每筆台詞、摘要先 `runner.reserve`；新增 `broadcastNeedsEnd`，showStarted 前已停止就不開播、回呼中停止則返回後 finish 只 showEnded 一次。ImageGenerationEngine pending.id 先為 nil，Task 開頭查 cancelled，準備附件後 reserve 再設 id；取消受理才清 id。
- 對 be706a6..PR：存檔狀態類 I1–I15 不受影響（不碰 storage/還原）；I17、I20、I21 不相關；I14 WorkbenchModel 沒動。和 #301 DeskEngine「受理停止才標成停止中」同一套規則，延伸到直播與圖片。
- 查過的疑慮：圖片 Task 開頭的 `guard !cancelled` 讀引擎共用旗標，若上一個 Task 還沒跑就開始下一張圖會讀錯。實際不會發生：`generateImage` 經 `availableMember` 擋 `roomRunning`，而 roomRunning 要等上一個 Task 的 defer 才變 false。
- 新不變量候選：I24 停止只對尚未受理取消的工作重送；開播與收尾成對（showStarted 一次對 showEnded 一次）。尚未加入清單。
- CI：1021（1004/17/0），對 main 1015 多 6 新測試；headless 5；core-linux 根因錯誤相同（輸出批次不同）。
- 疊：TODO +1（#311 驗證署名）＋ repo invariants.md 同步本段。

### 2026-12-15 15:10 #313（head d11b314 → 疊下一個 commit，base main 0ec5f91，Closes #282 #283）
- 內容：Core 新增 package `LoungeSession`（茶歇室＋圖片共用停止、`post`/`writeMinutes` 實作 RoundtableDeliberation、`makeRoundtable`/`makeAutomation` 組裝）、`ProjectSession`（專案流程＋配額等待、`prepareUpgrade`）、`LiveSession`（直播引擎＋LiveStageSetup 共用 OBSShowDirector 和延遲建立的舞台）。DeskEngine、LegacyProjectEngine、LiveShowEngine、ProjectFlowCoordinator、RoundtableEngine 直接符合 StoppableWork，刪掉 App 端 StoppableStores.swift 和 `OBSController: LiveBroadcasting`。各 Store 改成拿 session，WorkbenchModel 的全部中止直接傳 Core 工作。
- 等價核對：每個轉接（排程 post 不報拒收、memberChat、enqueueLive、圓桌 post/resume/pickHand、專案會議 post、升級準備 reviewLevel .standard、圖片 onStart 後 clearStop、各工作的 isRunning 旗標、commandRoom.hub.stopAll）都對到原本同一個引擎方法。`archiveStore.state` 和 ArchiveStore 本身作 SavedStateHolding 等價（ArchiveStore 每個成員都轉給 state）。`OBSShowDirector.showInProgress` 的 didSet 同步更新 OBSController 快照，兩者讀到的值相同。
- 對 be706a6..PR：I6（canRestore 仍讀同一份 activity 和 `live.obs.showInProgress`）、I12（引擎內 storageAvailable 守門沒動）、I20（排程 post 仍回傳 dispatch 結果；圓桌 post 照舊不看結果）、I23 候選（圖片改用 activeRoomID 查房間，nil 就不做；writeMinutes 傳 nil 不再退回目前選取房間，但 RoundtableEngine.conclude 本來就先擋 roomID 為 nil，所以正式流程行為沒變）、I24 候選（#312 的取消受理規則沒動，LiveSessionTests 連按兩次停止只取消一次）。I14：WorkbenchModel 函式數沒變、架構預算測試通過；三個新 Core 檔只 import Foundation。I1–I5、I7–I11、I13、I15–I19、I21 不相關：沒碰存檔狀態、還原、畫面按鈕、ZCode、刪專案和圓桌附件。
- 清單修正：I12「App 端 LiveStore 62、LoungeStore 46」其實只是宣告、沒人用的 `storageAvailable` 計算屬性，不是守門；這次 LiveStore 的那行被刪，LoungeStore 那行還在。App 端真正的守門只剩 DeskStore。
- 測試紕漏：WorkbenchModel.stopAll 一路接到各工作的端到端測試只有茶歇室圖片（LoungeAutomationStoreTests）；書桌、圓桌、舊專案、專案流程、直播只在 Core 層（LiveSessionTests 的六旗標對應）測過。把 WorkbenchModel 傳錯其中一個，現有測試抓不到（原本就是這樣，不是這次造成）。
- 設計備註：`makeRoundtable`、`makeAutomation` 每呼叫一次就建一個新引擎，正式碼各只呼叫一次；之後若有人重複呼叫會出現兩個排程器。只是提醒，未列 TODO。
- CI：1029（1012/17/0），對 main 1021 多 8 新測試；headless 5；core-linux 根因錯誤相同（#286）。
- 疊：TODO +2（#282、#283 驗證署名）＋ repo invariants.md 同步本段。沒加實機項目（#236 涵蓋）。

### 2026-12-15 15:52 #313 二審（head bb2aeb7 → 疊下一個 commit，base main 0ec5f91）
- 新提交：bb2aeb7（gange／Codex）只改測試和文件，`macos/Sources` 和 d11b314 相同。新增 WorkbenchStopAllTests 4 項（從 WorkbenchModel.stopAll 實際停工位、茶歇室文字、圓桌兩份準備、舊專案、新版方案、直播，逐筆比對取消 ID 與順序；指揮室收尾在其他取消之後、閒置時也立即落盤）；RoundtableStoreTests、ProjectStoresTests 各補「停止當下核對」和重複取消檢查；FakeCLIRunner 加 `onCancel` 觀察者（在鎖外呼叫）。
- 更正上一段：我在 15:10 寫「WorkbenchModel.stopAll 的端到端測試只有茶歇室圖片」是錯的。當時 grep 結果被 CommandRoomEngineTests 的行數蓋掉，漏看 RoundtableStoreTests:395、ProjectStoresTests:240 也經過 model.stopAll。實際缺口是工位、舊專案、直播和指揮室收尾，bb2aeb7 已補上。TODO 那行照規則不改，在下方另加一行更正。
- 重看產品碼沒找到新問題：排程 notify 仍來自 WorkbenchModel 同一個 notify（經 LoungeStore 的 services），配額等待在流程和計時器用同一個實例，圖片 onStart 後才 clearStop，順序和原本相同。
- 對 be706a6..PR：和 15:10 段相同，測試補強讓「全部中止六種工作加指揮室收尾，各取消一次」從推論變成有測試保護（I24 候選相關）。I14：測試檔行數都在 1200 內（WorkbenchStopAllTests 191、RoundtableStoreTests 803）。
- CI：1033（1016/17/0），對 main 1021 多 12 新測試；headless 5；core-linux 根因錯誤相同（#286）。
- 疊：TODO +1（#283 二審署名與更正）＋ repo invariants.md 同步本段。

### 2026-12-15 17:22 #317（head fa1747d → 疊下一個 commit，base main 6187a5f，Closes #314 #315）
- 內容：ed110a3（#314）在 ProjectFlowCoordinator 14 個入口（say、chooseLead、requestPlanChange、confirmPlan、startRound、resume、ruleDisputes、handOverQuotaWork、acceptRound、returnRound、startNewSegment、addTask、supplementTask、ask）和 LegacyProjectEngine 9 個入口加 `state.storageAvailable` 檢查；`flowWorkspace` 不能存檔時回 nil（ProjectWorkspace／WorkspaceStaging 建立時會建目錄）。stop、pause、setParallel、updateProjectTask 不擋。App 端兩個 Store 加 `canRunProjects`（= storage.canPersist），專案頁對應按鈕停用。f262fe1（#315）BackupCenter 加 `isRestoring` 擋回呼重入；confirm 先查 `host.canRestore` 再 `takePendingConfirmation`；replace 在 `unverifiedCopy != nil` 時拒絕；HeadlessDeskHost 刪掉自己的 restoring 旗標改讀 BackupCenter。
- 對 be706a6..PR：I4、I12 延伸到新舊專案（只在記憶體時不送執行器、不寫回原資料夾、不建工作目錄），兩端點都能重現，是原有問題不是這串造成。I5、I6 的確認權限與來源檢查從各宿主集中到 BackupCenter，Mac 與無畫面同一套；I22 候選（確認前重查 canRestore）現在在 Core 實作、兩個宿主都適用。I13 刪除專案原本就檢查，沒動。I14：WorkbenchModel 沒動；改動檔案行數在預算內。其他不相關。
- 測試紕漏：四個專案測試涵蓋 chooseLead、ask、acceptRound、reviewProjectWithClaude、acceptProject、預覽四個讀取入口；其他約一半入口拿掉檢查抓不到（TODO 雜項 #319）。Mac 還原兩案涵蓋忙碌重試、拒絕第二備份與可攜匯入；回呼重入沒有直接測試。
- 推論：專案頁停用時沒寫原因，差異清單變空（TODO 雜項 #318）。忙碌時 confirm 靜默返回不回報，但 Mac 設定頁按鈕已依 canRestore 停用並顯示原因，碰不到，未列。
- CI：1044（1027/17/0），對 main 6187a5f 1038 多 6 新測試；headless 5；core-linux 根因錯誤相同（#286）。
- 疊：TODO +8（#314、#315 驗證署名；雜項 #318、#319）＋ repo invariants.md 同步本段。沒加實機項目（#236 涵蓋最終候選複驗）。

### 2026-12-16 05:54 #328（head 890af84，程式 c3c6396 → 疊下一個 commit，base main 9d4434d，Closes #318 #319 #235 #237）
- 內容：bc96bcf 新增 App 端 `ProjectStorageNotice`（兩種專案頁頂端，只在記憶體／不能存檔各一句中英文）、ProjectStorageTests 17 項（每個入口三態跑一次，已儲存那次當正向對照）、Mac 還原回呼重入兩項、無畫面腳本改成同時跑 15 個 Core 測試套件（共 139 項）。c3c6396：Core 的 Automation、ChatDraftBook、DeskDraftCoordinator、DeskEngine、LegacyProjectEngine.updateProjectTask、LiveShowEngine、LiveStageSetup、LoungeRoomEngine、ProjectFlowCoordinator（pause、setParallel）、RoundtableEngine 加 canEdit 或 storageAvailable 檢查；`RoundtableDeliberation.post`、`ProjectFlowServices.post` 改回傳 Bool；`say`、`addTask`、`supplementTask`、`sendToDeliberation` 回傳是否接受，畫面只在接受時清稿；addTask 4,000、supplementTask 2,000、say 8,000 超限改成拒收並提示（原本 supplement 截斷、addTask 不限）。DeskEngine 的個人工作區改成不能存檔時不開（開啟會建目錄）。
- 對 be706a6..PR：I5 原本只靠 SettingsView 外的畫面停用，現在各 Core 入口自己擋 canEdit，等待確認時直接呼叫也改不到；I1、I11 不變（只在記憶體時仍可編輯）。I12 新增入口：LoungeRoomEngine resume/pickHand/runMemberChat、RoundtableEngine beginPreparation/reveal/recompileFindings/sendToDeliberation/conclude、LiveStageSetup buildOBSScene/rehearseStage、LiveShowEngine enqueueScheduledMessage、DeskEngine 工作區。I4：DeskWorkspace 不再在不能存檔時建目錄。I9、I15：草稿計時器觸發時再查 storageAvailable，`changed` 在不能存檔時不標 dirty，`pendingBackupDrafts` 沒動。I20：清單裡「不看結果的呼叫端 ProjectFlowStore、RoundtableDeliberation.post」這個缺口補上，被拒時保留草稿。I10：工位、茶歇、圓桌、直播舞台的寫檔或跑工作按鈕改成 `!storageAvailable` / `storage != .saved` 停用。I14：WorkbenchModel 沒動，ArchitectureBudgetTests 通過。I13、I16–I19、I21 不相關。
- 相容性：`RoundtableDeliberation.post` 和 `ProjectFlowServices.post` 是 public，回傳型別改變，外部實作要跟著改（repo 內已同步，Windows 還沒接共用 Core）。`ProjectFlowServices` 的 post 預設值由什麼都不做改成回傳 false（＝拒收、保留草稿），只影響沒傳 post 的組裝。
- 推論：工位文字框在 `.unavailable` 時沒停用，回呼因 canEdit 為 false 直接返回，下一次 updateNSView 由 `DraftTextView.display` 蓋回原稿（TODO 雜項 #329）。原本等待確認時就這樣，#328 擴大到所有 `.unavailable`。
- 查過沒問題：pause 改成要 canEdit，但進入 `.unavailable` 只有啟動讀檔失敗和 suspendSavingForRestore（要 canRestore，閒置），不會有執行中的流程卡在無法暫停；stop 沒擋。只在記憶體時 ChatDraftBook 不再每 800 毫秒把草稿寫進 archive，切話題或開新話題仍會 flush；匯出在只在記憶體時本來就停用，沒有讀到舊草稿的路徑。
- 測試：ProjectStorageTests 有正向對照，拿掉任何一個存檔檢查會失敗（Codex 反向驗證 89 次，我讀了 check() 的結構）。#319 列的缺口補齊。
- CI：1278（1261/17/0）＝ main 9d4434d 的 1108 全部在且狀態相同，＋36 個新測試＋134 個新的無畫面項目；core-linux 根因錯誤相同（#286）。
- TODO：#318、#319、#235、#237 原文搬到已完成並加 Codex 解決／驗證行，逐行比對無遺失；只有「收尾順序」第 2、3 點被改寫（Codex 自己寫的計畫步驟，非署名項目）。合併會自動關閉 #235、#237。
- 疊：TODO +8（雜項 #329；#318、#319、#235、#237 Claude 驗證行）＋ repo invariants.md 同步本段。沒加實機項目（#236 涵蓋）。

### 2026-12-16 08:18 be706a6 完整累積審查（終點 53696cb＝#328 head，Claude，紀錄見 docs/verification/FullReview-be706a6.md）
- 範圍：`git diff be706a6 53696cb`，255 檔 +21,681／−1,140。只看終點的整體，重點是單一 PR 看不到的組合問題；沒重跑 Codex 的 178 路徑與反向驗證，沒有實機。
- I2：正式程式碼寫 storageAvailable／memoryOnly 只剩 ArchiveState（didSet、acceptLoadedState）、LaunchSequence（讀檔失敗）、BackupCenter（還原成功、needsConfirmation、取消或確認後失敗）。memoryOnly=true 只在 enableMemoryOnlyEditing，兩個呼叫端都在 needsConfirmation 之後。成立。例外：ArchiveStore.storageAvailable 的 setter 正式程式碼沒人用、只有測試用（雜項 #332）。
- I5、I6、I13、I22：還原入口只有 WorkbenchModel→BackupCenter 和 HeadlessDeskHost；兩邊 canRestore 都是 Workstation.canRestore，忙碌來自同一個 ActivityState（畫圖用 roomRunning）。BackupCenter 有 isRestoring 防重入、確認時再查 canRestore。成立。
- I4：be706a6 只靠畫面擋的 storeMemberImage、backup、exportPortable、deleteBackup 現在都在函式內查 canPersist。新發現的例外：ImageGenerationEngine.storeReference 只查 persistence 就寫加密附件（be706a6 就有，雜項 #331）。BackupCenter.cancel 進只在記憶體時會建工作資料夾（a247bb6 為 I8 刻意加的），不寫存檔內容。
- I11、I12：Core 引擎、Session、HeadlessDeskHost 的 public／package 入口逐一看第一個 guard，除停止類、唯讀查詢和指揮室 setBudgetLimit（指揮室這串沒改）外都有權限檢查。resolveProposal 已有 canEdit（be706a6 的已知例外消失）。
- I10：排程頁、成員生活編輯、直播房、指揮室沒有任何存檔條件。排程頁新增／修改在只在記憶體或不能存檔時仍可按，Core 拒收卻回報「請填寫有效的排程名稱…」並清空表單（be706a6 就有，雜項 #330）。
- I23：只剩 LoungeStore.roomID(_:) 在沒指定 ID 時用目前選取。成立。
- 測試：be706a6 的 770 個測試名稱都在（排程、舊專案、參考圖三案仍在 `SmallEngineTests`）；累積差異刪的 32 行 XCTAssert 抽查都是改寫或搬家；沒有新增 XCTSkip／XCTExpectFailure。
- 結論：沒找到這串引入的新錯誤。這串引入、仍開著的：#329、#230、#231、#233、#229、#287、I20 的隱私推論。
- ［校正 Codex 2026-12-16 08:36 +08:00］上列三個測試的類別已按兩端原始碼與[逐名結果](docs/verification/MacA279/cases.tsv#L744-L746)核對。僅更正類別歸屬，不變量維持原樣。

### 2026-12-16 10:08 +08:00 #335（Codex，head ccf0d4b，程式 48fa0ec，base main fb9d51c，Closes #329 #330 #331 #334）
- 內容：ChatView 文字框依 canEdit 停用（#329）；saveSchedule／deleteSchedule 回傳 Bool，先分辨只在記憶體／不能存檔，寫檔失敗或原排程已刪時不改 archive、不清 delays，表單抽成 ScheduleForm 只在成功時清空，排程頁依三態停用並提示（#330）；參考圖改成 pickReference 只讀進記憶體，submitImage 用 save(next, adding:) 和房間訊息一起寫，storeReference 改查 storageAvailable（#331）；#334 改成有上限的條件等待。
- I2：沒有新的 storageAvailable／memoryOnly 寫入點。
- I4：新增的寫檔路徑（commitScheduleChange 的 store.save、submitImage 的 save(next, adding:)）都在 storageAvailable 之後；submitImage 經 availableMember 擋 storageAvailable；pickReference 讀檔前後各查一次。#331 的例外消失。
- I10：排程頁補上三態停用與提示，be706a6 的這個缺口補上；成員生活編輯、直播房、指揮室仍沒逐一看。
- I11、I12：deleteSchedule 擋 canEdit 且要找得到項目；saveSchedule 擋 storageAvailable；submitImage 擋房間、人數上限、availableMember。
- I23：submitImage 只用傳進來的 roomID，找不到就拒收，不退回目前選取；LoungeStore 另比對 draftGeneration。成立。
- 查過沒問題：commitScheduleChange 的 `persistence == nil && storageAvailable` 那行只對測試用的記憶體 holder 有作用（正式 ArchiveState 的 persist 在沒有 persistence 時直接返回），不是死碼。
- 相容性：saveSchedule／deleteSchedule 是 public，回傳 Bool 加 @discardableResult，當函式值用的外部呼叫要改（PR 有寫）。
- 測試：刪掉的斷言都是改寫（storeImageReference→pickImageReference，比對 .image）；沒新增跳過。CI 1297（1280/17/0）＝ main fb9d51c 的 1278 全在且狀態相同，＋19 個新測試；headless 145。
- 新雜項：#336 參考圖讀不到檔時提示誤說超過 5 MB（be706a6 就有，推論）。
- 疊：TODO +8（四項 Claude 驗證行、雜項 #336）＋ repo invariants.md 同步本段。沒加實機項目：鍵鼠與系統輸入法由 #236 涵蓋。

### 2026-12-16 10:43 +08:00 #337（Codex，head 9ccc31d，程式 8caa58c，base main 55a4e0a，Closes #336）
- 內容：ImageGenerationEngine 加私有 ReferenceRead（tooLarge／bytes），讀不到、超過 5 MB、格式不支援分開回報，並補三句英文；pickReference 先清 URL 的屬性快取再查大小（同一 URL 換檔後會拿到舊大小）。
- I4、I11、I12：storeReference、pickReference 的存檔檢查沒變；讀檔仍在 withAccess 範圍內，最多讀 5 MiB＋1，讀完再比一次大小，查大小後檔案變大也擋得住。
- 其他 I1–I24：這次只動參考圖的讀檔與提示，碰不到。
- 相容性：沒動公開 API；referenceMaterial 是 private。
- 測試：刪的斷言只有 reports.count == 4，改成逐條比內容（5 筆）；沒新增跳過。CI 1303（1286/17/0）＝ main 55a4e0a 的 1297 全在且相同，＋3 個新測試（Core、無畫面各 3 筆名稱）。
- 疊：TODO +1（#336 Claude 驗證行）＋ repo invariants.md 同步本段。沒新雜項，沒加實機項目。

### 2026-12-16 11:24 +08:00 #338（Codex，head 65bc81e，程式 fb23c5e，base main ff24d74，Closes #332）
- 內容：ArchiveStore.storageAvailable 拿掉 setter，只讀 Core 的 ArchiveState。SavedStateHolding 只要求 get，不用改介面。
- I2：正式程式碼寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:78、87。App 端不再有寫入口，成立且更緊。
- 其他 I1–I24：只動一個屬性的寫入權限，碰不到。
- 測試：CommandRoomStoreTests、RoundtableStoreTests 改用 archive.state 或 acceptLoadedState 建前提，沒刪斷言；新增 testStorageAvailabilityIsAReadOnlyViewOfTheCoreState。沒新增跳過。
- 疊：TODO +1（#332 Claude 驗證行）＋ repo invariants.md 同步本段。沒新雜項，沒加實機項目。

### 2026-12-16 11:59 +08:00 #339（Codex，head 38c7b25，程式 9661fb7，base main 212bad7，#279 第一批）
- 內容：App 端收回共用狀態的寫入口。WorkbenchModel、ArchiveStore、各 Store 的 archive 改唯讀；AgentActivity 七個旗標改唯讀；ArchiveStore 不再符合 SavedStateHolding；用量記錄搬到 Core 的 ArchiveState.installCallObserver（host 釋放後丟掉排隊的事件）。
- I2：正式程式碼寫 storageAvailable 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:78、87。App 端連 archive 也寫不到，成立且更緊。
- I4：用量記錄和原本一樣只改記憶體、不另外存檔，由下一次存檔帶出；沒有新的寫檔路徑。
- I10、I11、I12：檢查點沒動；Store 和引擎改拿 archiveStore.state，走的是同一份 Core 狀態。
- 其他 I1–I24：沒碰到還原、合併、房間選擇、停止流程。
- 測試：刪掉的都是測試直接寫 archive／旗標的安排，改由 WorkbenchFixture 透過 Core 安排；XCTUnwrap 換成回傳 fixture，斷言沒少。沒新增跳過。新增唯讀 KeyPath 測試和兩個用量觀察器測試（加進無畫面重播）。
- 推論：指定 init 的 runner 可以和 archiveStore 的不同（#340）。
- 疊：TODO +4（#279 Claude 驗證行、#340 雜項）＋ repo invariants.md 同步本段。沒加實機項目。

### 2026-12-16 12:29 +08:00 #341（Codex，head 81e3a01，程式 e0edac3，base main 27bb886，#279 第二批）
- 內容：茶歇室、參考圖、排程、圓桌的 report／notify／progress 回呼改傳 RoomReport、RoomNotice、RoomProgress；Mac 新增 RoomPresentation，在 LoungeStore 依當下語言轉成文字。LocalizedUI 拿掉 9 個只有這些引擎用的鍵，譯文搬進 RoomPresentation。
- 行為：逐條對過，中英文字串、5 MB、20,000 的數字格式、語言取法（回報當下讀 archive.settings.language）都和原本相同；通知正文照原樣傳。
- I1–I24：只動回報與顯示，存檔、房間紀錄、提示詞、旗標、存檔檢查點都沒動，碰不到。
- 相容性：Core 的四個 Services 回呼型別改變，Swift 呼叫端要跟著改；repo 內只有 LoungeStore 一處，已改。
- 測試：刪掉的斷言都改成事件比對，文字比對移到 RoomPresentationTests（中英文），沒新增跳過。無畫面重播加 3 個名稱。
- 推論：英文介面仍只有中文的幾則提示與通知（#342，be706a6 就有）。
- 疊：TODO +4（#279 Claude 驗證行、#342 雜項）＋ repo invariants.md 同步本段。沒加實機項目。

### 2026-12-16 13:20 +08:00 #343（Codex，head 5bcebfc，程式 ee1c0b9，base main 10c7d67，#279 第三批）
- 內容：工位、存檔與備份還原、成員記憶、成員名冊、更新提醒共 52 處回報與通知改傳事件（DeskReport、DeskNotice、BackupReport、MemberReport、MemoryProposalNotice、UpdateReminders.Status、AttachmentImportFailure），Mac 新增 Desk／Backup／Member／UpdatePresentation 轉成文字。LocalizedUI 拿掉 11 個只有這些地方用的鍵，譯文搬進 Presentation。
- 行為：逐條對過，中英文字串、分隔符號、30,000 與 8 MB 的寫法、語言取法都和原本相同。還原成功時完成句用採用前的語言、暫停句用採用後的語言；還原失敗用進入記憶體編輯前的語言；復原結果兩則回報共用同一個語言。都和原本一致。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87（memoryOnly 那兩行原本就在），成立。
- 其他 I1–I24：還原、確認、取消、記憶體編輯的流程與順序沒動，只換回報型別，碰不到。
- 相容性：Core 的 DeskServices、MemberLifeServices、MemberRoster、BackupCenter、StateRestorer、ArchiveState、UpdateReminders、AttachmentImporter、HeadlessDeskHost 回呼或回傳型別改變；repo 內呼叫端都已改。
- 測試：刪掉的斷言都改成事件或 localizedDescription 比對，文字比對移到四個 PresentationTests（中英文），沒新增跳過。無畫面重播加 3 個測試套件、4 個名稱。
- 推論：英文介面仍只有中文的幾則提示與通知（#344，be706a6 就有）。
- 疊：TODO +4（#279 Claude 驗證行、#344 雜項）＋ repo invariants.md 同步本段。沒加實機項目。

### 2026-12-16 13:59 +08:00 #345（Codex，head f378b52，程式 4b889b8，base main 02d0966，#279 第四批）
- 內容：直播、OBS、VTube Studio 的回報與狀態改傳事件（LiveReport、LiveBodyNote、LiveStageIssue、LiveStageLaunch、LiveRigSample、OBSFailure、OBSSceneStatus、OBSOutputStatus、OBSWarning），Mac 新增 Live／LiveStage／OBSPresentation 轉成文字。LocalizedUI 沒動（這些字串本來就沒有英文對照）。
- 行為：逐條對過，中文字串、「4 分鐘」（240 秒換算）、1–2,000 的千分位、骨架串流格式與「待機」、154 換模型提示（仍經 VTSError.localizedDescription）、OBS 斷線句（OBSError.disconnected 同字）、輸出名稱排序都和原本相同。154 只在換模型重試用完時轉 modelBusy，其他 API 錯誤保留原碼與訊息。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- 其他 I1–I24：直播流程、VTS 連線與重連、OBS 開播收播順序都沒動，只換狀態型別，碰不到。
- 相容性：LiveSession／LiveBodyShow 的 report 回呼、LiveStageDirector 的 lastWarning／launchStatus／rigStatus／Connection.failed、OBSShowDirector 的 Snapshot 欄位與 Connection.failed 型別改變；Mac 用 Snapshot 擴充保留舊屬性名，repo 內呼叫端都已改。
- 測試：刪掉的 5 個斷言都改成事件比對（額度用盡改成檢查第一則、更嚴），文字比對移到 LivePresentationTests、LiveOutputCompatibilityTests，沒新增跳過。無畫面重播加 2 個測試套件、5 個名稱。
- 已知：makeHub 拋錯時留下空的 airoom-live-* 目錄（#346，Codex 兩版重現，be706a6 就有）。推論：英文介面仍只有中文的直播提示（#347，be706a6 就有）。
- 疊：TODO +7（#279 Claude 驗證行、#346、#347 雜項）＋ repo invariants.md 同步本段。沒加實機項目（Codex 已做 OBS 本機錄影）。

### 2026-12-16 16:26 +08:00 #348（Codex，head 9f78f9c，程式 b8819ba，base main 4104aaf，#279 第五批）
- 內容：專案流程、舊專案、專案與指揮室額度、指揮室共 49 處回報改傳事件（ProjectReport、LegacyProjectReport、ProjectNotice、ProjectProgress、ProjectStage、ProjectTaskActivity、CommandNotice、CommandRoomIssue），Mac 新增 ProjectPresentation、CommandPresentation 轉成文字。LocalizedUI 沒動。
- 行為：逐條對過，中英文字串、8,000／4,000／2,000 的千分位、分隔符號都和原本相同。專案回報在回呼當下用目前語言組句，和原本 t() 相同；指揮室通知與 lastError 在發生時記下語言，和原本先組好字串相同。提問通知仍先取 200 字；交回通知仍優先 PR 網址、沒有才用分支名。進度各任務仍是排序後換行。
- 存檔：FlowQuotaWait.stage 仍是 Core 寫的原格式中文（ProjectStage.quotaLabel，package 層級）。各任務呼叫仍帶自己的階段；整體工作呼叫改用 jobStage，原本用最後顯示的進度行。實際上整體呼叫前都會先 show() 階段，結果相同。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- 其他 I1–I24：專案刪除與還原順序、方案接受寫入、指揮室核准、預算、交回與升級流程都沒動，只換回報型別，碰不到。
- 相容性：ProjectFlowServices、LegacyProjectServices、ProjectSession、ProjectQuotaWaits、CommandQuotaWaits、CommandRoomHub、CommandRoomEngine 的回呼型別，以及 CommandRoomHub.lastError、CommandDeliverySubmission.failed 型別改變；repo 內呼叫端都已改。
- 測試：刪掉的 6 個斷言都改成事件比對（通知數量改成比對完整內容，更嚴），文字比對移到 ProjectPresentationTests、CommandPresentationTests、ProjectOutputCompatibilityTests，沒新增跳過。無畫面重播加 1 個測試套件、6 個名稱。
- 既有、#279 追蹤中：四處用顯示文字判斷是否覆寫的條件（controls.tsv）。推論：英文介面仍只有中文的專案提示（#349，be706a6 就有）。
- 疊：TODO +4（#279 Claude 驗證行、#349 雜項）＋ repo invariants.md 同步本段。沒加實機項目。

### 2026-12-16 16:44 +08:00 #350（Codex，head d3ca59b，程式 565e76e，base main 63cd029，#279 6A）
- 內容：工位、會議紀要、直播、舊專案執行與審查改用每次請求各自的 ReplyProgress（只記已收字數，空片段不收，之後可同長或更長）；拿掉 #348 記下的四處顯示文字判斷（DeskEngine 執行中提示、LegacyProjectEngine 審查中提示與失敗前綴、RoomReplies 執行中……）；updateReply／setReviewNotes 拿掉 force，最終結果和失敗訊息一律寫入。
- 遲到回呼：工位看 activeRuns == .running(runID)，舊專案執行與審查新增 projectRunID == runID，房間看 delivery == .inProgress。三處在最終寫入後到清掉狀態（removeValue／projectRunID = nil／finishRoomReply）之間沒有 await，排隊中的片段之後都會被擋。
- 空最終結果：CLIProcessRunner 遇到空回覆拋 noResponse，ZCode、Codex App Server 也會拋，舊專案不會用空字串蓋掉進度。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- 其他 I1–I24：存檔欄位、提示詞、專案接受寫入、刪除還原、指揮室都沒動，碰不到。
- 相容性：public SavedState.updateRoomReply 改成 @MainActor 並多一個 ReplyProgress 參數；repo 內只有 LiveShowEngine、LoungeRoomEngine 兩處呼叫，都已改。
- 測試：沒刪斷言、沒新增跳過；LiveShowEngineTests 的 makeEngine 放寬成 any CLITaskRunning，新增一個直播測試；新增 StreamOutputCompatibilityTests 10 案，test-headless.sh 加進套件和 4 個重點。
- 疊：TODO +1（#279 Claude 驗證行）＋ repo invariants.md 同步本段。沒新雜項、沒加實機項目。

### 2026-12-16 17:04 +08:00 #351（Codex，head 47e6290，程式 59b1e8a，base main 0c10f35，#279 6B）
- 內容：LocalizedUI 從 AIROOMCore 搬到新 target AIROOMPresentation（依賴 AIROOMCore；Native、兩個測試 target 加依賴，Body、Command 不變）。Core 的 t() 拿掉，改成 archiveText(_:)。
- 存檔用語：8 鍵（你、工位執行中／失敗、舊專案執行中／中斷／請檢查副本、審查中／失敗）改由 package 層級的 ArchiveText 提供，中英文和原字典逐字相同，寫入時機仍是呼叫當下的語言。LocalizedUI 英文查不到時退回 ArchiveText，Mac 顯示結果不變。
- 其他 44 處：逐條用原字典查過，全部原本就查不到英文（固定句或含插值），t() 原本就退回原文；改成直接寫原文，中英文介面結果都不變。t(reason) 的三種茶歇室結束理由也不在字典裡。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- 其他 I1–I24：存檔欄位、提示詞、流程順序沒動，只換字串來源，碰不到。
- 相容性：LocalizedUI 改在 AIROOMPresentation，外部要 import 新模組；沒有新增公開產品。ArchiveText 是 package 層級，之後 Core 若拆成獨立套件，呈現端要另外拿到這 8 鍵。
- 測試：沒刪斷言、沒新增跳過；三處原本用 LocalizedUI 算預期值的斷言改成直接寫原文或依語言寫死，強度相同。新增 CatalogCompatibilityTests（129 鍵固定測資）和工位、茶歇室各一個換語言測試；ArchitectureBudgetTests 禁止 Core 匯入 AIROOMPresentation、AIROOMNative。
- 疊：TODO +1（#279 Claude 驗證行）＋ repo invariants.md 同步本段。英文缺漏仍由 #342、#344、#349 追蹤，沒新雜項、沒加實機項目。

### 2026-12-16 19:11 +08:00 #352（Codex，head 39d49eb，base main 6796b1b，#286 前置）
- 內容：Package.swift 多匯出 AIROOMPresentation library product；ArchiveText 從 package 改成模組內部，Core 只公開 `InterfaceLanguage.archiveText(for:)`，查不到回 nil；LocalizedUI.text 改走這個查詢。新增 Scripts/test-swiftpm-consumers.sh，macOS CI 加跑 Debug 版。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- 其他 I1–I24：存檔欄位、提示詞、流程沒動，碰不到。
- 相容性：外部套件要加 AIROOMPresentation 產品才能用 LocalizedUI。上次 #351 記的「ArchiveText 是 package 層級，Core 拆成獨立套件時呈現端拿不到」由這張解決。
- 測試：全量 1,231（1,214／17／0）和 PR 附的 cases.tsv 逐名相同；無畫面 194/194；Release 專項 66/66；跨套件檢查 Debug、release 都過。反向四項都抓到，其中拿掉產品、改成 package 兩項只有跨套件檢查抓得到。
- 疊：TODO +1（#286 Claude 驗證行，f0c4147）。沒新雜項。

### 2026-12-16 19:33 +08:00 A 段最後核驗：靜態部分（Claude，終點 main 1722b7b，基線 be706a6）
- 範圍：留言與提交、累積變化、SOLID、錯誤引用。實機由 Codex 先驗，Claude 之後覆核；這段沒跑會開視窗的測試。報告見 docs/verification/FinalReview-1722b7b.md。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence、BackupCenter，App 沒有寫入點，成立。
- I5、I13：BackupCenter.replace／confirm／cancel 只由 WorkbenchModel 和 HeadlessDeskHost 呼叫。
- I14：WorkbenchModel 42／28／3（基線 48／29／3），架構測試以等號鎖住。
- I23：`?? active…ID` 只剩 LoungeStore.roomID(_:)，只在省略 ID 時用目前選取。
- 新找到（be706a6 就有）：#353 專案審查回覆不是 JSON 時「不通過」會被當成通過；#347 補充 VTS 除錯列兩句錯誤由 Core 組中文。
- 給 B 段：77 個 package 成員外部套件用不到（N1）；Core 直接用 FileManager.default 91→104，由 #284 規劃 14 追蹤（N2）。
- 疊：TODO +5（#279 Claude 驗證行、#347 調整、#353 雜項）＋ repo invariants.md 同步本段。I1–I21 逐條核對不在這次範圍（#237 已結，B 段後由 #308 再對）。

### 2026-12-16 20:32 +08:00 #355（Codex，head 3b6c57a，程式 a0c2c2b，base main 3576b17，Closes #353、#347 部分）
- 內容：專案複核改成三態（pass／changes／unreadable），只採信整份 JSON 物件或單一完整程式碼區塊；嚴格解析失敗才對同一份內容套用 LoungeEngine.repairedJSON（repairedJSON 也補上 CRLF）。無法判讀時拋 UnreadableReview，任務停在 failedAt = reviewing，原文附在任務 error 欄，繼續只重做複核。VTS 骨架列錯誤改傳 VTSStreamDiagnostic，由 LiveStagePresentation 依語言組字；LiveStageDirector 內部可注入 makeClient。
- 二審（00e751a）退回：拿掉修補後，含未跳脫引號或字串內換行的回覆會被判成無法判讀。三審確認已修，探測 P1、P2 恢復，P3、P5（前後夾說明）照設計仍擋。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- 其他 I1–I24：存檔欄位、提示詞、刪除還原與接受寫入都沒動；FlowTask.error 仍是同一個 String? 欄位，只多存複核原文。
- 相容性：public FlowReview 改成 verdict 加計算屬性 pass；VTubeStudioClient.lastUnmatchedError、LiveRigSample.error 由 String? 改為 VTSStreamDiagnostic?，repo 內呼叫端都已改。LoungeEngine.repairedJSON 的 CRLF 修正也影響茶歇室、記憶、方案等共用解析，只會讓更多輸入解析成功。
- 測試：全量 1,246（1,229／17／0）、無畫面 231/231，和 cases.tsv 逐名相同；CI core、test 通過。自做反向四項都抓到，還原後重點 34＋6＋8 全過。
- 疊：TODO +2（#353、#347 Claude 驗證行）＋ repo invariants.md 同步本段。沒新雜項、沒加實機項目。

### 2026-12-18 11:14 +08:00 #370（Codex，head 2386488，base main 165a2b7，#284 B2 第一批；累積差異改對 06b37de）
- 內容：新 target AIROOMAppleStorage（只在 macOS，依賴 Core）放 KeychainStateProtector、AppleExportCryptography，以及 `LocalStateStore(root:protector:)`、`PortableExportCodec.seal/open` 的 Mac 預設組裝。Core 留 StateProtector、StateProtectionError、新協定 PortableExportCryptography，`LocalStateStore` 改成要明確給兩項服務。
- 加密與格式：Keychain service／account／可存取性／競爭後重讀、匯出的 PBKDF2-SHA256（NFC）、AES-GCM 以完整檔頭當驗證資料、錯誤對應，和 165a2b7 逐行相同；匯出多了鹽長檢查。AIROOM1、AIROOMX1、迭代上限、舊明文遷移、備份還原順序仍在 Core。
- 行為：拿掉「沒有保護服務就寫明文」的分支（只有非 Mac 走得到），缺服務時建構就丟 encryptionUnavailable；Mac 原本一定用鑰匙圈，結果不變。沒有匯出服務時匯出、開檔丟 cryptoUnavailable，不動檔案。cryptoUnavailable 的英文說明改字，但畫面用 SettingsView 自己的中英文句子，看不到差別。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- I4、I18：存檔、附件、刪除回執一律經過保護服務；遷移仍先寫加密檔、讀回驗證才刪舊檔，成立。
- 其他 I1–I24：狀態欄位、確認流程、還原入口、提示詞沒動，碰不到。累積差異 06b37de..2386488 另含 #369（#214 拆 CLI 事件），I17 抽查：agy「會話不存在」仍先檢查有沒有回覆，才丟 SessionUnavailable 重送一次，順序和原本相同。
- 相容性：外部 Mac 呼叫端要加 AIROOMAppleStorage 產品並 import；只依賴 Core 的呼叫端改用 `init(root:protector:exportCrypto:)` 和 `using:`。repo 內只有 WorkbenchModel 用 `LocalStateStore()`，已加 import；兩個命令列工具不依賴新模組。
- 測試：沒刪斷言、沒新增跳過。CoreTests 拿掉的 3 行是只建立不使用的 store（Mac 上會碰真鑰匙圈）。新增 AppleStorageTests 3 案、StorageBoundaryTests 7 案（Mac 與無畫面各跑一次）。CI 1,538 ＝ main 1,521 ＋ 17。
- 疊：TODO +6（#284 Claude 驗證行、雜項 #371、Mac 沒測 #372）＋ repo invariants.md 同步本段。

### 2026-12-18 15:33 +08:00 #373（Codex，head e87e607，base main dcd467f，#284 B2 第二批；累積差異對 06b37de）
- 內容：新本地套件 macos/Packages/AIROOMCrypto（PlatformSHA256、AuthenticatedCipher）。Mac 用系統 CryptoKit、不抓遠端；非 Mac 用 swift-crypto 3.15.1（exact）。AIROOMCore 依賴它，`SHA256Hashing`、`SHA256Stream` 改成 public typealias，ContentHash 不變。Core 不再 import CryptoKit，ArchitectureBudgetTests 鎖住。
- 行為：Mac 上 SHA-256 仍是 CryptoKit，結果相同。ZCode `enc:v1:` 解密的格式檢查、金鑰（sha256 of zcode-credential-fallback:平台:home:user）、拒絕其他 `enc:` 格式都不變，只換開箱呼叫；條件由 canImport(CryptoKit) 改成 os(macOS)，對 Mac 一樣。ZCode.encrypt 搬到測試。
- Linux 診斷：SHA256Hashing 的 #error 消失，剩 ScopedFileAccess、SpeechPlaying，和 main dcd467f 比沒有新增阻擋。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- I16：ZCode 權杖仍只能是解得開的值；新增測試確認壞掉的 v1、未知格式都丟 invalidCiphertext，改動密文或換 home 都解不開。成立。
- 其他 I1–I24：存檔、確認、還原、提示詞沒動，碰不到。
- 相容性：外部呼叫端照舊從 AIROOMCore 用 SHA256Hashing／SHA256Stream／ContentHash（test-swiftpm-consumers.sh 驗過）。非 Mac 第一次建置要網路；repo 沒有 Package.resolved，swift-asn1 浮動（雜項 #374）。
- 測試：沒刪斷言、沒新增跳過。新增 ZCodeTests 2 案、AIROOMCrypto 套件 3 案（Mac、Linux CI 都跑）。
- 疊：TODO +3（#284 Claude 驗證行、雜項 #374）＋ repo invariants.md 同步本段。

### 2026-12-18 16:07 +08:00 #375（Codex，head f15260c，base main b88eb4c，#284 規劃 14 第一批；累積差異對 06b37de）
- 內容：新本地套件 macos/Packages/AIROOMFiles（無外部相依）：SystemFileAccess、FilePublication、UserDirectories。Core 的 ScopedFileAccess 改成 public typealias；PlatformDefaults.fileAccess 改用 SystemFileAccess；ApplePlatformServices.swift 刪除。LocalStateStore 的最後替換改成可注入的 publish（預設 FilePublication.publish），暫存寫入與附件交易共用。
- 行為：Mac 選檔授權和原本相同（start 成功才 stop，失敗照讀）。替換仍是同磁碟區 rename（Windows 用 MoveFileExW 不帶 COPY_ALLOWED），不先刪原檔；新增拒絕非 file URL 和含 NUL（%00）的路徑，字面 % 會編成 %25 不受影響。資料目錄由 urls(...).first! 改成 url(for:create:false)，失敗拋錯，路徑相同。
- Linux 診斷：ScopedFileAccess 的 #error 消失，剩 SpeechPlaying 和 ZCodeTurnInput 的 CoreGraphics，兩項 main 原本就有（#373 段漏記 CoreGraphics）。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState、LaunchSequence:45、BackupCenter:58、77、86、87，成立。
- I4、I18、I19：權限設定仍在替換之前，失敗不進入替換；附件交易主檔被拒時只撤回這次的新附件，舊主檔逐位元組不變（FilePublicationTests 兩案鎖住）。成立。
- 其他 I1–I24：狀態欄位、確認流程、還原入口、提示詞沒動，碰不到。
- 相容性：外部照舊從 AIROOMCore 用 ScopedFileAccess（test-swiftpm-consumers.sh 驗過）。MaterialTransaction、DeskRecovery、DeskWorkspace 的 moveItem／link 留給下一批。
- 測試：沒刪斷言、沒新增跳過。新增 FilePublicationTests 2 案（一般與無畫面各跑）、AIROOMFiles 套件 10 案（Mac、Linux CI 都跑）；ArchitectureBudgetTests 把新套件納入行數預算。
- 疊：TODO +1（#284 Claude 驗證行，含 #373 漏記 CoreGraphics 的更正）＋ repo invariants.md 同步本段。沒新雜項、沒加實機項目。

### 2026-12-18 17:11 +08:00 #376（Codex，head edfc2ed，base main 6ea99b6，#284 規劃 14B；累積差異對 06b37de）
- 內容：AIROOMFiles 新增 TransactionFiles（私有暫存目錄、列舉、讀、不覆蓋寫、entry 取種類＋磁碟＋編號、不覆蓋硬連結、可重複的刪除、整個根目錄的互斥鎖）。MaterialTransaction 改用它，預設 removeLink／removeStage 改成它的方法，仍可注入失敗。AttachmentRollbackError 從 LocalState 搬進 MaterialTransaction.swift。FilePublication 的檢查抽成 filePath()。新增 Scripts/test-material.sh（只取正式交易檔＋AIROOMFiles＋測試另建套件），Mac、Linux CI 都跑。
- 行為（Mac、Linux）：和 6ea99b6 逐行對照相同。lstat 不跟最後一段符號連結；回收只在主檔未提交、兩端上層是目錄、兩端是同 st_dev＋st_ino 的普通檔案時刪正式連結；刪除失敗繼續下一筆並拋 AttachmentRollbackError；提交後清暫存失敗不算存檔失敗；link() 不覆蓋；鎖是目錄 flock，程序結束由核心釋放。錯誤優先順序：兩端都非 file URL 時仍先拋 unsupportedScheme。
- Windows：控制代碼取身分（FILE_FLAG_OPEN_REPARSE_POINT，重解析點與裝置算 other）、CreateHardLinkW、固定鎖檔 .airoom-material.lock＋LockFileEx（拒絕重解析點、目錄或多連結的鎖檔），鎖檔不刪。鎖檔在存檔根目錄，attachmentIDs 只列 attachments/ 裡的 .aesgcm，不受影響。推論：ReFS 的 64 位元檔案編號不保證唯一（雜項 #377）。
- Linux 診斷：完整 Core 仍只缺 SpeechPlaying 和 CoreGraphics，和 main 相同；新的交易重播 9/9、AIROOMFiles 17/17、LOCK_OK。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState 73、75、79、129、LaunchSequence:45、BackupCenter:58、77、86、87。
- I4、I18、I19：附件安裝、提交、回收順序沒變；權限失敗仍不進入替換。
- 其他 I1–I24：狀態欄位、確認流程、還原入口、提示詞沒動，碰不到。
- 測試：沒刪斷言、沒新增跳過。Mac CI 1,597＝main 1,558＋39（MaterialTransactionTests 9 案一般＋無畫面＋獨立套件各跑、InterruptedMaterialTests 5 案、AIROOMFiles 7 案），沒少、沒有結果改變。
- 疊：TODO +3（#284 Claude 驗證行、雜項 #377）＋ repo invariants.md 同步本段。沒加實機項目。

### 2026-12-18 17:59 +08:00 #378（Codex，head 3de29b7，base main b169941，#284 規劃 14C；累積差異對 06b37de）
- 內容：AIROOMFiles 新增 WorkspaceRoot（POSIXWorkspaceRoot.swift、WindowsWorkspaceRoot.swift）、WorkspaceCopies、WorkspaceFileError、WorkspaceIdentity。WorkspaceDirectory 只留分頁、衝突、交易順序；平台呼叫全交給 WorkspaceRoot，錯誤經 workspaceIO 換回 WorkspaceError。WorkspaceStaging 的 FileManager 呼叫改走可注入的 WorkspaceCopies。DeskRecovery.JournalRevision 改用 WorkspaceIdentity（只在記憶體比對，非 Codable）。新增 Scripts/test-workspace.sh，Mac、Linux CI 都跑。
- 行為（Mac、Linux）：POSIXWorkspaceRoot 從 replace() 起和 main 的 WorkspaceDirectory 機械比對逐行相同（只差 private→public、pathComponents 搬位置）；readText 讀 limit+1 位元組、UTF-8 邊界退回、目錄分頁排序與游標都不變。WorkspaceCopies 在非 Windows 是原本同一組 FileManager 呼叫（createDirectory 含中間層、私有目錄 0700、fileExists、resourceValues 判斷符號連結先於目錄、copyItem、moveItem、removeItem），overlaps 和原本字串比對相同。
- Windows：每層祖先目錄用 FILE_LIST_DIRECTORY＋不含 FILE_SHARE_DELETE 的控制代碼固定，拒絕重解析點與裝置；新檔 MoveFileExW 不帶 REPLACE_EXISTING＝不覆蓋；檔名拒絕保留裝置名、冒號、反斜線、結尾點或空白；身分用 128 位元 FILE_ID_INFO。只做靜態審查，CI 不跑 Windows。
- Linux 診斷：完整 Core 仍只缺 SpeechPlaying 和 CoreGraphics，和 main 相同；工作區重播 13 案三處各跑、AIROOMFiles 24/24、附件 9/9。
- I2：寫 storageAvailable／memoryOnly 的地方仍只有 ArchiveState 73、75、79、129、LaunchSequence:45、BackupCenter:58、77、86、87。
- I4、I18、I19：存檔、附件交易、權限順序沒動。
- 其他 I1–I24：狀態欄位、確認流程、還原入口、提示詞沒動，碰不到。
- 測試：沒刪斷言、沒新增跳過。Mac CI 1,643＝main 1,597＋46（WorkspaceReplayTests 13 案一般＋無畫面＋獨立套件各跑、WorkspaceFilesTests 7 案），沒少、沒有結果改變。
- 疊：TODO +1（#284 Claude 驗證行）＋ repo invariants.md 同步本段。沒新雜項、沒加實機項目。

### 2026-12-18 18:42 +08:00 #379（Codex，head b903f6f，base main ae564e6，#284 規劃 14D、#371；累積差異對 06b37de）
- 內容：新增 SystemTrash、DirectoryIdentity、WorkspaceSnapshots；ProjectDeletionJournal 的保護服務改成必填（#371），讀寫改用 TransactionFiles；DeskWorkspace 加 `init(root:trashSnapshot:)`；CommandWorktree、ProjectFlowCoordinator 預設改用 SystemTrash。
- 行為（Mac）：SystemTrash.move 與舊 DeskWorkspace.moveToTrash 同一段 trashItem；DirectoryIdentity 的 Mac 分支與舊 ProjectDeletionJournal.metadata 同樣用 lstat 取四個欄位；WorkspaceSnapshots 的 files／sameTree／isPlainDirectory 是原碼搬移；唯一呼叫端 LocalState:235 本來就傳保護服務。
- Linux／Windows：Linux 用 CFileBirth statx 讀建立時間，讀不到就拒絕操作（不會誤刪）；Windows 用 FILE_ID_INFO，超過 64 位元的 id、建立時間為 0 都拒絕。兩者都只做靜態審查。
- Linux 診斷：阻擋點不變（SpeechPlaying #error、CoreGraphics no such module）。
- I2：寫入點不變（ArchiveState 73/75/79/129、LaunchSequence:45、BackupCenter:58/77/86/87）。
- I18：順序不變。
- 其他 I1–I24：沒有新錯誤引入。
- 測試：沒有刪掉 assert、沒有新 XCTSkip；原本傳 nil 的測試改成 RefusingProtector，assert 變多（錯誤碼、只嘗試一次）；新增 TrashReplayTests、RecoveryFilesTests。CI 名單逐項比對見審查回報。
- 疊：TODO +4 行（#284、#371 Claude 驗證行，雜項 #380）；新雜項 #380（Package.swift 用 `#if os(Linux)` 判斷的是建置主機，交叉編譯會漏掉 CFileBirth，推論、沒實測）。

### 2026-12-18 19:32 +08:00 #381（Codex，head 73eb3b4，base main c8046f1，修 #377；累積差異對 06b37de）
- 內容：新增 WindowsFileID（FILE_ID_INFO 的磁碟區序號＋16 位元組識別碼）；TransactionFiles.Entry 加 upperNumber 和 acceptsLegacyDirectoryNumber；MaterialTransaction 的暫存標記加 wideDirectory，與舊 directory 欄位互斥；身分查詢可注入（測試用）。
- 行為（Mac、Linux）：Entry 走原本的建構子，高半為 0、目錄接受舊數字，標記仍只寫 directory，格式與 main 相同；舊版 App 讀得懂。
- Windows：只有證實為 NTFS、高半為 0、舊索引相符的目錄沿用舊數字；其他寫完整身分（舊版讀不到 directory 會略過，不會誤刪）。混合或缺欄位的標記不授權清理；查詢失敗留重試紀錄。專案刪除回執仍拒收高位（DirectoryIdentity 行為與 #379 相同）。只做靜態審查，實機只有 Codex 的 NTFS。
- Linux 診斷：阻擋點不變。
- I2：寫入點不變。
- I18：順序不變（沒碰）。
- 其他 I1–I24：沒有新錯誤引入。
- 測試：沒有刪 assert、沒有新 XCTSkip；新增 MaterialTransactionTests 六案（三個 target）與 WindowsFileIDTests 三案，CI 1,699 = 1,678 + 21，沒有缺漏、沒有狀態變動，跳過 17 與 main 相同。
- 疊：TODO +1 行（#377 Claude 驗證行）。沒有新雜項（FAT 不支援硬連結，原本就不能走附件交易，不算退步）。

## #383（Codex，#285 規劃 15，head `fde7448`，base main `25b1a22`；累積對 `06b37de`）
- 範圍：拆出 AIROOMProcesses、AIROOMGit、AIROOMTransport、AIROOMCommandWire、AIROOMStage、AIROOMSpeech、AIROOMIdentity；兩支 CLI 只依賴需要的目標。
- 搬移：LiveStage、LiveBody、Member／Executor／MemberID／InterfaceLanguage、GitRunning、LineSocket、CommandLinkClient、MCPWire、CommandTools 逐行比對為搬移；Core 以 typealias 保留舊名，存檔列舉值不變。
- 行為改寫：單次呼叫改為 CLIExecutors＋CLIAttempt＋PromptProcess，和舊 runBlocking 逐項相同（附件拒收、DeepSeek 固定副本佔用釋放、暫存後取消檢查、ZCode 訊息、0o600／0o700、原地修改才給 Claude 工作者環境、stderr 32 KB、4 MB 單行、結束狀態、送達旗標）；讀取錯誤仍取消優先。
- 程序收尾：ChildProcess.stopAndWait＝SIGTERM、10×50 ms、SIGKILL、wait；stopInBackground＝terminate、2 秒後 SIGKILL，和原本相同。未要求的 stdin 接空裝置；VTS 的 open 保留繼承。ProcessOutput 的 stderr／stdout 讀取與 EOF 判斷和原本兩處 poll 迴圈相同；額度查詢的讀取錯誤從回傳空改成拋出，但外層 try? 仍得到空，結果相同。
- I2：寫入點不變（ArchiveState 73/75/79/129、LaunchSequence:45、BackupCenter:58/77/86/87）。
- 其他 I1–I24：沒有新錯誤引入。
- 測試：沒刪 assert（PDFKit 斷言併入 PDFKit/AppKit/SwiftUI 迴圈）、沒新 XCTSkip；架構預算加嚴；新增 CLIExecutorRoutingTests、ExecutionAdapterTests，CI 腳本加 test-execution.sh、test-companions.sh。
- 疊：TODO #285 Claude 驗證行；依柑橘指示把 #286 的 ReFS 句子和 21:18 補充行移到 #382（原文保留在 #382 調整行），#377 加一行指向 #382。

## #385 規劃 16 媒體與舞台服務隔離（head 63d2267，base main 01d690a，Claude 2026-12-18 23:23 +08:00）
- 搬移：SpeechPlaying、LiveStagePerforming、OBSSettings、OBSLog、LocalPDFPageFiles 逐行比對為搬移；OBS 設定存檔欄位與預設值不變。
- 新 target AIROOMAppleStage（只在 Mac）：預設 SpeechPlayer、VTS 啟動（installedApp、openNewInstance、portIsOpen）、VTS／OBS 的 WebSocket 連線組裝都和原本相同；OBS 連線埠範圍限制與原 URL 建構式相同。Core 不再依賴 AIROOMSpeech。
- 媒體：MediaFiles 的參考圖、生成圖、ZCode 附件讀檔和原本三處相同（大小上限、只讀一般檔、不跟連結），readReference 多一個 maximumBytes < Int.max 防呆；PDFPageLayout 旋轉、1800 縮放、取整、置中與舊 ApplePDFRenderer 相同；AppleAttachmentInspector 的 PDF 鎖定與圖片類型判斷與舊 ZCodeTurnInput 相同。
- I2：寫入點不變（ArchiveState 73/75/79/129、LaunchSequence:45、BackupCenter:58/77/86/87）。
- 其他 I1–I24：沒有新錯誤引入。截斷 PNG 被放行在 main 就有（#384，不是這個 PR 造成）。
- 測試：沒刪 assert（ZCodeTurnInput 呼叫改傳 FixtureInspector）、沒新 XCTSkip；架構預算加嚴（AVFoundation、CoreGraphics、ImageIO、AIROOMSpeech、AIROOMAppleStage 等）；core-linux 圖譜也禁止這些；新增 test-media.sh。
- 疊：TODO #285（已完成段）Claude 驗證行。

## #390 規劃 17 Core 獨立建置（head f736267，base main ed1b400，Claude 2026-12-19 13:08 +08:00）
- CommandGit：DispatchSerialQueue 換成 GitSerialExecutor（DispatchQueue 上 runSynchronously）。OwnerRepository、CommandWorktree 的 unownedExecutor 仍指向同一個物件；assumeIsolated 只在 CommandWorktree 的 actor 工作內呼叫，前提不變。
- 數字判別：AccountQuota 的百分比、重設時間和 CommandWorktreeReader 的 offset 改用 JSONNumber.read（比對布林包裝型別），結果與原本 CFBoolean 判別相同；offset 仍要求可轉成非負 Int。
- CI：core-linux 取消 continue-on-error，加 swift build --target AIROOMCore 和完整 swift test；check-core-graph.py 進兩個 workflow 和 test-headless.sh。
- I2：ArchiveState、LaunchSequence、BackupCenter 與 06b37de 相同。
- 其他 I1–I24：沒有新錯誤引入。
- 測試：Mac／Linux 斷言不變，Windows 分支另寫；沒新 XCTSkip。架構預算加禁 CoreFoundation。CommandWorkerRunTests 改自建符號連結，不再靠 /var 別名。Mac 1,784 對 main 1,776：0 少、0 狀態變、8 新全過；Linux 整套 957（948 過、9 外部服務跳過）。
- Windows：80 個失敗由 #386–#389 追蹤，本 PR 不啟用 Windows 宿主。
- 疊：TODO #286 Claude 驗證行。

## #396 規劃 18 PR 1 建置鎖版本（head 3bc1570，base main 6203962，Claude 2026-12-19 20:48 +08:00）
- 只改建置設定和文件：macos/Package.resolved（swift-crypto 3.15.1、swift-asn1 1.8.1，revision 和上游 tag 一致）、AIROOMFiles CFileBirth 改目標平台條件、C 檔 #ifdef __linux__、AIROOMCrypto 註解、check-core-graph.py 加 dump-package 核對、Linux CI 加 Release 建置、兩個 workflow 檢查 Package.resolved 未被改寫。
- 沒改 macos/Sources、macos/Tests，不碰存檔、還原、停止和房間流程。
- I2：寫入點不變。I14：架構預算不變。其他 I1–I24：沒有新錯誤引入。
- Linux 整套 957（948 過、9 外部跳過），和 main 逐名相同。
- 已知行為改變：Mac 會依釘選下載兩個套件，沒快取又斷網時無法建置（PR 與交接文件已寫明）。
- 既有不穩定測試 #395（Antigravity JSON 鍵順序，非 Apple 平台），main 就有。
- 疊：TODO #374（已完成段）Claude 驗證行。

## #397 規劃 18 PR 2 03 基準跨平台（head 12b1500，base main 40e51d7，Claude 2026-12-19 21:44 +08:00）
- 只動測試、腳本、CI、文件：CoreReplayHost 搬進 AIROOMCoreTests（內容不變）；DeskReplayTests.swift、FakeCLIRunner.swift 在 AIROOMCoreTests 另有一份，與 AIROOMNativeTests 逐位元組相同（cmp），ArchitectureBudgetTests 把關；test-headless.sh 改從 AIROOMCoreTests 複製；Linux CI 加計數＋單獨重播 AIROOMCoreTests.DeskReplayTests 五項。
- 沒改 macos/Sources；desk-replay.json 沒動；原測試名稱都保留，只新增。
- I2：寫入點不變。I14：WorkbenchModel 預算 42/28/3 不變。其他 I1–I24：沒有新錯誤引入。
- 疊：TODO #286 Claude 驗證行；交接文件 CoreReplayHost 連結改到新路徑。

## #398 規劃 18 PR 3a Core 完整工作站入口（head 519a036，base main e01ab26，ZCode 2026-12-19 22:56 +08:00）
- 新增 `WorkstationHost`、`WorkstationServices`：`WorkbenchModel.init` 的組裝、`LaunchSteps` 和 `RestoreHost` 的 Core 實作、全部中止、結束提醒搬進 Core。`macos/Sources/AIROOMNative` 沒改，各房間的 engine 沒改。`DeskComposer`、`WorkstationSettings`、`QuitConfirmation` 改 public；`LiveSession.show(…)` 從原 init 抽出（逐行相同），原 init 不變；`LiveBodyServices.bundledBody()` 比照 `CommandRoomHub.bundledTool()`。
- I1–I5、I7–I9、I15：`ArchiveState`、`BackupCenter`、`StateRestorer`、`ChatDraftBook`、`LaunchSequence` 沒改；入口寫入 `memoryOnly`／`storageAvailable` 只經過 `BackupCenter`，等待確認時工位的操作被 `ready` 擋住（反向驗證）。
- I6、I22：`WorkstationHost.canRestore` 用同一個 `Workstation.canRestore`，讀 `LiveBroadcasting.showInProgress` 和 `memberLife.proposingMemory`；還原、確認、取消都經 `BackupCenter`，它問的 `canRestore` 就是 `host.canRestore`（反向驗證三項：拿掉 OBS 閘門、拿掉記憶提案閘門、把 `Recovery` 回答的 canRestore 改成永遠 true）。PR 3b 前和 `WorkbenchModel.canRestore` 並存，改一個要同時改另一個。
- I10、I13：沒有新的畫面按鈕；無畫面的還原入口多一個，同樣經過 `BackupCenter`。I11、I12：engine 的 guard 沒改，入口的成員和工位方法多一層 `ready`（已載入、不在還原、沒有待確認副本）。I23：`selectRoom(_:)` 只設成指定的 ID，不是茶歇室就拒收，不退回目前選取。I24：`stopAll()` 是同一個 `Workstation.stopAll`，各取消一次；開播與收尾在 engine，沒改（反向驗證）。
- I14：`WorkbenchModel` 沒動（42/28/3）；`WorkstationHost.swift` 321 行、`WorkstationServices.swift` 86 行、`WorkstationHostTests.swift` 497 行；Core 沒有匯入 UI 框架，也沒有 `Process`、`socket`、`Bundle.main`（`ArchitectureBudgetTests` 通過）。I16–I21：相關程式碼沒改。
- 測試只新增 `AIROOMCoreTests.WorkstationHostTests` 12 項，原名稱都保留；`ModelCatalogLoaderTests.CatalogRunner` 加鎖（一次只問一個程式時行為不變）。Mac 1,396（1,379 通過、17 跳過、0 失敗），對 main 0 消失、0 退步；Linux 974（965／9／0）；Windows 974（818／76／80，80 個失敗名稱和 main 相同）。反向驗證 Mac 13 項、Linux 6 項全部抓到。
- 疊：TODO #286 Claude 驗證行之後補一行；交接文件兩個 ［調整 ZCode］ 子項；`HeadlessDesk.md`、`macos/README.md` 補註。

## #398 審查（Claude 2026-12-19 23:01 +08:00，head 4b0ce24）
- 對照 WorkbenchModel.init：WorkstationHost 的房間組裝、排程→直播佇列、指揮室→專案接線相同；Launch／Recovery 對照 WorkbenchLaunchSteps／WorkbenchRestoreHost，只少 App 的畫面狀態（LoungeStore 草稿與問題、LegacyProjectStore 討論稿世代、MemberLifeStore persona 世代、圓桌與專案選取、成員圖片）。canRestore、stopAll 都用同一個 Workstation 函式；LiveSession.show 是原 init 逐行抽出。
- I2：寫入點不變（ArchiveState、LaunchSequence、BackupCenter 沒改）。I14：WorkbenchModel 42/28/3 不變。其他 I1–I24：沒有新錯誤引入。
- 給 PR 3b：App 的 notify 只在 startsBackgroundWork 時發，入口一律轉給 outlets；茶歇室目前話題 LoungeStore.selectedRoomID 和 WorkstationHost.selectedRoomID 各一份，3b 要合一；並存期間 canRestore 兩處要一起改（作者已記在 I6）。
- 疊：TODO #286 Claude 驗證行。

## #399 審查（Claude 2026-12-20 08:50 +08:00，head 8413000）
- WorkbenchModel 改用 WorkstationHost：各 Store 綁 host 的工作物件；App 只留 WorkbenchPresentation（狀態、進度、通知）和 WorkbenchRestoreHost.resetEditors（茶歇、舊專案、成員編輯、圓桌與專案選取、圖片、工位輸入代數）。
- I6：canRestore 只剩 WorkstationHost.canRestore 一處（忙碌、OBS 收尾、記憶提案）；記憶提案改由 MemberLifeEngine willSet 先通知，畫面讀到的值和舊 @Published 時一致。
- I7／I8：還原重載順序（選茶歇室→清 App 編輯→換代→載入工位草稿）、啟動順序（開窗先檢查更新再每日開場）逐行對照 main 相同；載入仍只在背景跑一次。
- I14：WorkbenchModel 預算收緊為 40 函式／28 var／2 @Published。其他 I1–I24：沒有新錯誤引入。
- 茶歇室目前話題合成 LoungeSelection 一份；通知仍只在 startsBackgroundWork 時發。
- 給 PR 4：DeskStore.loadAfterLaunch 已無呼叫端。
- 疊：TODO #286 Claude 驗證行。

### 2026-12-20 11:18 +08:00 規劃 18 第 4B 批（Codex，base #400 `be05708`）

- I5、I6、I13、候選 I22。Mac 由 WorkstationStore 觀察 host 變更與還原資格所需的工作、OBS 狀態，仍由 WorkstationHost 判斷是否允許還原。設定、遮罩、指令和選單改讀各自需要的 Store。
- I14。WorkbenchModel 的函式上限由 40 降到 30，實例 var 由 28 降到 2，@Published 維持 2。只保留導覽需要的 focusedMember 和 settingsRequest。
- 候選 I24。骨架回合中途停止後，即使 session 回傳 completionUnconfirmed 也不能報逾時。X4 在三平台移除停止檢查時皆失敗，還原後皆通過。見 [4B 實測與逐案紀錄](docs/verification/WorkbenchStores286/README.md)。

## #402 審查（Claude 2026-12-20 13:35 +08:00，head 18cd365）
- 決定 5：CLI 查找、登入腳本、家目錄、環境來源依系統分支；CLIHost 編譯時選 Mac／Linux／不支援，Windows 一律回 CLIPlatformError（#386、#389）。
- Mac 行為不變：MacCLIPlatform.candidates、cliEnvironment、Mac 登入 .command 和 0700 逐行對照搬移前相同；MacExecutableLayout 為 ExecutableDiscovery 原段落搬移。
- I4：登入腳本寫檔路徑和權限在 Mac 不變，Linux 加每次一個 UUID 資料夾（暫存清不掉，雜項 #403），Windows 在建資料夾前拒絕。I12：子程序環境允許清單不變，PATH 改用所選平台的後備目錄。其他 I1–I24：沒有新錯誤引入。
- 同步：repo 版 #401（4B）Codex 條目補進頻道版。
- #399 留給 PR 4 的 DeskStore.loadAfterLaunch 已在 #400 拿掉。#400、#401 沒經過審查 thread。
- 疊：TODO #286 Claude 驗證行、雜項 #403。

## #404 審查（Claude 2026-12-20 16:13 +08:00，head d390489）
- 規劃 18 第 5 批（交付驗收），只動文件和驗收資料，macos 沒改；說明 Closes #286（最後一個 PR）。
- 交接文件步驟 5 逐項有紀錄：兩宿主 16 點、取消、事件；三版舊存檔在 Linux 二次啟動讀回；冷啟動；OBS；SwiftPM Debug／Release；SHA-256、重跑步驟、未驗項目、宿主差異表、#306–#308 交接。
- Codex 另附 Delivery286/invariants.tsv：I1–I24 對應具名測試，Mac 43 筆通過；Windows I17 因 CLI 查找回不支援未驗到（#386）。
- 原始碼沒改，I1–I24 不受影響。完整工作站重播和舊存檔雙啟動只在臨時測試（雜項 #405）。
- 下一步：#306（對 06b37de 完整審查）、#307（正式安裝版實機）、#308（最新清單逐項簽核），何時做由柑橘決定。
- 疊：TODO #286（已完成段）Claude 驗證行、雜項 #405。

## #406 審查（Claude 2026-12-20 17:03 +08:00，head 01e57ad）
- 處理雜項 #405：完整工作站版 5 項重播和三版舊存檔二次啟動轉成正式測試 DeliveryReplayTests，Mac、Linux CI 和無畫面腳本用 check-replay-cases.sh 逐名確認。
- 只動測試、腳本、CI、文件，原始碼沒改；兩份 DeskReplayTests 仍逐位元組相同，斷言沒刪、多一個 16 檢查點斷言。
- I7／I8／I9 的重播保護從 HeadlessDeskHost 擴到 WorkstationHost；存檔轉存（I2、I4）多一條舊檔雙啟動回歸。其他 I1–I24：沒有新錯誤引入。
- 疊：TODO #405（已完成段）Claude 驗證行。

## #308 B 段最終核對（Claude 2026-12-23 22:24 +08:00，head e84350c）
- 按函式名稱重讀現行程式，I1–I21 和候選 I22–I24 都成立。原稿行號多半已過時，這次沒有逐一改寫。
- I4：原稿列的四個只靠畫面擋的例外（storeMemberImage、backup、exportPortable、deleteBackup）現在都在函式裡檢查能否存檔。
- I5、I10：安裝版 1080 比對三種儲存狀態。等待確認時只剩取消和繼續覆蓋可用，只在記憶體時會寫檔的入口都停用。新增指揮室可以打開填寫視窗，實際按下建立時由 CommandRoomHub 擋下並說明原因。
- I12：`LiveStageSetup.launchVTubeStudio` 和 `LiveShowEngine.start` 的守門原本沒有測試看著，已補強一個案例、新增一個案例。產品程式沒有改。
- 三平台逐案結果、33 處反向驗證和按鈕對照見[最終核對](docs/verification/BFinal307/Invariants308.md)。
- 疊：TODO #307、#308、#372 Claude 驗證行。

## #427 B 段獨立複驗（Codex 2026-12-24 00:19 +08:00，產品 e84350c，測試 138ed49）

- I4 在停寫時分別檢查靜默的 persist 和必須回報拒絕的 saveArchive。另用仍可正常讀取的資料排除解碼失敗，並驗證完成還原後入口重新可用。
- I9 同時觀察已排程的工作和實際落盤結果。只查主檔不變會漏掉第一道取消，因為計時器回呼另有檢查。
- [複驗紀錄](docs/verification/BFinal307/Codex.md)列出 24 條、[81 筆案例](docs/verification/BFinal307/codex/invariants.tsv)、Windows 部分驗證和操作例外。六項新增測試未改變產品程式。

## SOLID 重構（Claude 2026-12-24 00:24 +08:00，分支 claude/solid-debt，基底 cbe28df）
- 12 個提交只拆分職責、收窄介面和集中執行器差異，行為與存檔格式不變。每個提交的理由和取捨寫在提交說明裡。
- 搬了位置的條目：
  - I18：`ProjectRemoval`。
  - 存檔與備份（I4）：寫檔步驟在 `SealedFiles`，備份在 `StateBackups`，附件在 `AttachmentVault`，入口仍是 `LocalStateStore`。
  - 指揮室：房間紀錄在 `CommandRoomRecords`，引擎在 `CommandRoomEngines`，交付與升級在 `CommandRoomHandover`，入口仍是 `CommandRoomHub`。
  - 茶歇室：進行中的狀態與停止在 `LoungeRoomContext`，紀錄與摘要在 `LoungeRecordKeeper`，每日問候與閒聊在 `LoungeDailyLife`，入口仍是 `LoungeRoomEngine`。
  - OBS：輸出擁有權在 `OBSOutputLedger`，確認節目場景在 `OBSProgramScene`，入口仍是 `OBSShowDirector`。
- 反向驗證 51 處：34 處原有測試抓到，14 處沒有測試看著，已補測試並重跑抓到。其餘 3 處後面還有同樣的檢查，拿掉一道結果不變。
- 接上 #427 的 Codex 補測後重跑三平台，和 [Codex 的逐名清單](docs/verification/BFinal307/codex/cases.tsv)比對，沒有少掉的案例，結果都相同。Mac 1,649 過、17 略過，Linux 1,125 過、9 略過，Windows 968 過、76 略過，75 個失敗是 #386–#389 的同一批。
- Codex 的 33 組與 10 組反向改動套到重構後的程式，43 組都有測試失敗。40 組失敗的案例和它的清單相同，2 組多抓到它後來新增的案例。I12b 的第二個失敗換了案例，因為替身的錯誤會記到下一個執行的測試，只跑原本 7 個案例時結果相同。
- 其他 I1–I24：沒有新錯誤引入。

### SOLID 重構，Codex 複驗後的修改（Claude 2026-12-24 09:28 +08:00，同一分支，`e822788`、`68eae8c`）
- 模型選單：重構後兩個選單各取兩次 ZCode 清單，每次都掃描目錄。`ModelCatalogLoader.options(for:model:)` 改成一次讀完。實際畫出兩個選單計數，每畫一次讀目錄的次數：基底 `cbe28df` 1 次、`5bd26f4` 2 次、`68eae8c` 1 次。
- 外部呼叫端：三處公開介面和基底不相容，README 新增升級對照。用 Swift 的 API 比對工具掃過，並把七種舊寫法在兩版各編一次，會編不過的就是這三處。外部套件測試改從套件外組裝並載入工作站，確認存檔裡不認得的執行器以原名交給執行器。
- 三平台全量（`68eae8c`）：Mac 1,650 過、17 略過；Linux 1,126 過、9 略過；Windows 969 過、75 失敗、76 略過。逐名比對 `5bd26f4`：沒有少掉或改變的案例，三台各多 1 個，都通過。無畫面套件 404 過，外部套件 Debug 與 Release 都通過。
- 反向驗證 5 處（選單 4、外部套件 1）都有對應的測試失敗，還原後沒有改動。
- 實機 1103（隔離資料夾，滑鼠操作）：工位和人物卡的模型選單列出真實的 ZCode 清單，換模型後思考程度跟著更新，已選的程度保留，「成員預設」帶到人物卡的設定。

## 直播補漏（Claude 2026-12-24 08:10 +08:00，分支 claude/live-body-leftovers，疊在 claude/solid-debt）
- 開場等 OBS 時仍可在人物卡頁換程式。原本在等待之前就決定由誰操控身體，換成 DeepSeek 後仍照 Claude Code 的方式啟動。改成開場結束後才決定，不支援常駐的程式一律由 AI Room 代演。
- 直播中 agent 自己結束，原本說成「沒有在 4 分鐘內結束」。`AgentSession.exitReason` 和停止狀態在同一把鎖裡寫入，直播據此分辨中斷與逾時。由 `stop()` 停下的不算中斷。
- `LiveStageSetupTests` 等連線結束才換下一個案例，替身的失敗不會再記到別的測試。
- 三平台全量（`1c880fa`）：Mac 1,653 過、17 略過，Linux 1,129 過、9 略過，Windows 971 過、76 失敗、76 略過。逐名比對重構版，沒有少掉或改變的案例。Windows 失敗比原本多 1 個，是新增的 `testStoppingASessionIsNotAnExit`，和同類別另外兩個案例一樣卡在 #386。
- 反向驗證 6 處都有對應的測試失敗。
- 實機（滑鼠操作，隔離資料夾）：
  - 換程式：OBS 停住 8 秒，期間把主持人改成 DeepSeek。修正前 1096 直播 0 輪就結束，1104 由 AI Room 代演，字幕、語音和 23 秒本機錄影都正常。
  - 中斷提示：1105 用真實 Claude Code 操控聲音，停掉它的程序後，提示說 agent 中斷並附離開碼。重新開播正常，按停止不會誤報。
  - 指揮室 1104：真實 Claude Code 派工給 Codex 和 DeepSeek，交回分支、升級成專案，重開後都在。圓桌 1104 從準備走到確認結論。
- 沒有驗：VTube Studio（啟動會改寫模型檔）、實際推流。
- I1–I24：沒有新錯誤引入。

### 直播補漏第二批（Claude 2026-12-24 09:04 +08:00，同一分支，`d62d536`、`e5f1464`）
- 沒有人能開口：agent 自己操控身體時，沒登入、額度用完或身體工具沒連上，每一輪都只寫「這一輪沒有開口」，一路輪到上限（預設 80 輪），沒有提示。從 be706a6 起就有。現在面板寫出原因，並由新的 `LiveSilence` 判斷何時停播：
  - 額度用完立刻停；其他原因是每位主持人接連開不了口才停，只有一位時給第二次機會。
  - 自己選擇安靜不算，有人開口就重新計算。由 AI Room 代演的模式本來第一次失敗就停，沒有改。
- 停播閃過確認提示：OBS 答應停止後約半秒才回報已停止，中間這段原本就請人去 OBS 確認。現在由新的 `OBSStopWait` 等 3 秒，期間顯示收播處理中。斷線、停止失敗、啟動狀態不明照舊立刻提醒。送出停止的時機、哪些輸出算這場直播的，都沒有改；收到「已停止」前，直播仍算進行中。
- `testFailedBodyResponseEndsTheTurnWithoutTimingOut` 原本把「失敗等於沒有開口」寫成預期，改成要求看得到原因；不誤報逾時的檢查保留。
- 三平台全量（`e5f1464`）：Mac 1,664 過、17 略過；Linux 1,140 過、9 略過；Windows 982 過、76 失敗、76 略過。逐名比對 `1c880fa`：沒有少掉或改變的案例，三台各多 11 個，都通過。Windows 失敗的仍是原本那 76 個。Mac 其餘套件全過。
- 反向驗證 15 處（10＋5）都有對應的測試失敗，還原後沒有改動。
- 實機（隔離資料夾，真實 OBS 33.0.3，只錄在本機）：
  - 真實 Claude Code 沒登入：1105 到第 40 輪仍沒有提示，由人停止；1107 在 2 輪後停播並說出原因。額度用完（替身）0 輪停播。身體工具壞掉 2 輪停播，錄影隨停播結束。一切正常時照常輪流說話，沒有誤停。
  - 停播提示：1107 出現約 0.5 秒；1108 正常停播沒有出現。OBS 在停止途中被凍住時，1108 在 3.04 秒請人確認，放開後自己收起。
- 沒有驗：VTube Studio（啟動會改寫模型檔）、實際推流（包含推流停止要多久才回報）。
- I1–I24：沒有新錯誤引入。

### 直播補漏第三批：Codex 額度查詢（Claude 2026-12-24 09:28 +08:00，同一分支，`8c03835`）
- #428 複驗時 Codex 發現，重構前就有。`CodexQuotaWire` 先看編號再看內容，對方的 2 號請求會被當成額度回覆，1 號請求會被當成交握完成，交握前先到的 2 號回覆會被採用。改成先分辨請求和回覆，還沒問就先到的回覆不採用。
- 這是用合成資料重現的時序，沒有在官方服務上看到過。`testCodexProtocolExtractsRateLimitResponse` 原本沒有交握就餵回覆，補上交握，斷言不變。
- 三平台全量（`8c03835`）：Mac 1,668 過、17 略過；Linux 1,144 過、9 略過；Windows 986 過、76 失敗、76 略過。逐名比對 `e5f1464`：沒有少掉或改變的案例，三台各多 4 個（額度 3、模型選單 1），都通過。無畫面套件 410 過，外部套件 Debug 與 Release 都通過。
- 反向驗證 4 處都有對應的測試失敗，還原後沒有改動。
- 實機 1113：用真實的 Codex 程式按「刷新額度」，顯示每週額度與重置時間。
- I1–I24：沒有新錯誤引入。
- 合進 `aa6fb14`（Codex 二次複查後的修改）後重跑三平台：Mac 1,668、Linux 1,144、Windows 986 過，逐名比對 `8c03835` 完全相同（Claude 2026-12-24 11:14 +08:00）。

### SOLID 重構，Codex 二次複查後的修改（Claude 2026-12-24 11:10 +08:00，同一分支，`aa6fb14`）
- 更正上一段的「就是這三處」。`68eae8c` 還有兩處不相容，當時只試了直接呼叫，沒有試函式值和省略型別名的寫法。
  - `ModelCatalogLoader.init(runner:)` 不能再當成函式使用（Codex 發現）。原因是為了測試多開一個有預設值的公開參數。已收回，注入版限套件內使用。
  - `LiveStageSetup` 的舞台和 OBS 參數不能再省略型別名寫成 `.init(…)`（這次重查發現）。改收協定的設計保留，README 補上改法。
- API 比對工具點名 16 項。44 種寫法用兩版模組、Swift 5 與 6 模式各編一次，舊版能編的 43 種裡有 11 種會編不過，分屬 README 列出的四處。
- 三平台全量（`aa6fb14`）：Mac 1,650 過、17 略過；Linux 1,126 過、9 略過；Windows 969 過、75 失敗、76 略過。逐名比對 `68eae8c`：案例和結果完全相同。無畫面套件 404 過，外部套件 Debug 與 Release 都通過。
- 反向驗證 1 處：把有預設值的公開參數加回去，外部套件測試編譯失敗，還原後沒有改動。
- 實際畫出兩個選單計數，每畫一次仍讀目錄 1 次。沒有重跑安裝版，畫面程式沒有改。
- I1–I24：沒有新錯誤引入。

### 直播補漏第四批：中途啟用主持人，和合併前的預驗收（Claude 2026-12-24 11:56 +08:00，同一分支，`ba5e542`）
- 複查 #306 之後的累積差異（`9620a07` 到本分支）時發現，0.6.0 就有。agent 自己操控身體時，直播中到人物卡頁啟用另一位在場的主持人，下一輪輪到他就無聲結束。`LiveShowEngine.nextSpeaker` 依目前啟用的成員挑人，那位沒有工作階段。改成只從有工作階段的主持人裡挑，中途啟用的人從下一場開始。AI Room 代演的直播不受影響。
- 三平台全量（`ba5e542`）：Mac 1,669 過、17 略過；Linux 1,145 過、9 略過；Windows 987 過、76 失敗、76 略過。逐名比對 `4c76c2a`：沒有少掉或改變的案例，三台各多這個案例，都通過。無畫面套件 411 過，外部套件 Debug 與 Release 都通過。
- 反向驗證：這項修正 2 處都有對應的測試失敗。Codex 在 #427 的 43 組改動套到 `4c76c2a`，43 組都抓得到。40 組失敗的案例和它的清單相同，I4、I9 各多抓到它後來新增的案例。I12b 少一個，因為 `2d15550` 修好了替身錯誤記到下一個案例的問題，負責 I12b 的案例照樣失敗。
- 累積差異的其他檢查：Core 沒有匯入 UI 框架，產品檔最長 737 行，測試檔最長 1,156 行，存檔鍵沒有改名。沒有找到其他產品錯誤。
- 實機預驗收（隔離資料夾、合成存檔）。1120 是 `4c76c2a` 的產品碼，1121 只多這項修正：
  - 中途啟用主持人（替身程式）：1120 第 2 輪就結束，沒有提示；1121 跑滿 16 輪，下一場兩位都輪到。
  - #372（1120）：0.6.0 建立的存檔讀寫、重開、匯出、錯誤密碼、另一資料夾匯入都通過。
  - #307（1120）：備份、不可讀主檔、取消、只在記憶體編輯、注音下 ⌘Q 與選單結束的警告、待確認時結束、確認覆蓋後重開都通過。Claude Code、Codex、DeepSeek、Antigravity 直接呼叫和工位都回覆指定代碼。OBS 本機錄影兩輪。
  - #307（1121）：只在記憶體時，「開始直播」停用，指揮室「建立並開始」顯示無法儲存，存檔、資料夾和呼叫紀錄都沒變。OBS 本機錄影一輪。
  - #308：24 條都成立，75 筆 Mac 全過；Windows 仍是 I16、I17 兩筆既有失敗（#386）、I24 一筆略過。
- 這是合併前的預驗收。TODO 要求的最後一次，要等產品碼凍結後用同一個版本重做。
- 沒有驗：VTube Studio（啟動會改寫模型檔）、實際推流、ZCode 真實服務。
- I1–I24：沒有新錯誤引入。

### 直播補漏第五批：Codex 複驗 #429 後的修改（Claude 2026-12-24 13:30 +08:00，同一分支，`bde1151`、`6c40ddc`、`bbc5b34`、`fb82169`）
- 四點都重現：Codex 的六個案例在 `ab3842d` 四敗兩過，原封不動套到 `fb82169` 六個都過。
  - `LiveSilence` 原本拿連續失敗次數和開場人數相比，同一人失敗兩次會被當成兩個人。改成記下哪些主持人開不了口，和現在還能上場的人比對。原本的多主持人測試每輪都用同一位，保護了錯的行為，一併改正。
  - `LiveBodyShow` 先建立每位主持人的工作階段再逐一啟動，執行器和模型在建立時固定。建立時只記下設定和程式路徑，不會啟動程式，也不寫檔。
  - `OBSShowDirector` 在所有輸出只剩等待 STOPPED 時收掉舊的 `.verifyStopped`，其他警告不動。
  - `LiveAgentSession.exitReason` 預設 `nil`，外部套件測試加入沒有實作它的工作階段。
- SOLID：「在場而且啟用」的名單由輪替和停播判斷共用，抽成 `SavedState.enabledParticipants`。`LiveBodyShow.Cues.nextSpeaker` 改收名單，不再收房間索引。`LiveBodyShow.run` 和 `hostsDriveBodies` 開場時仍各算一次名單，這次沒有動。
- 三平台全量（`fb82169`）：Mac 1,677 過、17 略過；Linux 1,153 過、9 略過；Windows 995 過、76 失敗、76 略過。逐名比對 `ba5e542`：沒有少掉或改變的案例，三台各多 8 個，都通過。無畫面套件 415 過，外部套件 Debug 與 Release 通過。
- `LiveStoreTests` 的停播案例原本檢查「只建立一個工作階段」，改成檢查下一位沒有啟動、兩個都有停掉。
- 反向驗證 11 處，都有對應的測試失敗。
- 實機對照 1121 與 1126（隔離資料夾、替身主持人）：誤停播、0 輪結束、舊警告殘留三項都在 1121 重現，1126 正常。最後一項用真實 OBS 33.0.3 本機錄影，設定還原 12/12。
- 沒有改，留作後續：
  - 停用剛說完的主持人時，輪替從第一位重新開始。#428 就有，現在只影響順序。
  - `LiveShowServices.quotaExhausted` 讀的是主持人現在選的程式。直播中把他換成另一個額度已滿的程式，仍可能提早停播。讀程式推論，沒有實測；要修得改公開介面。
- I1–I24：沒有新錯誤引入。

### 直播補漏第六批：Codex 二次複查 #429 後的修改（Claude 2026-12-24 14:00 +08:00，同一分支，`f1ff3a3`）
- 更正上一段的「`quotaExhausted` 讀的是主持人現在選的程式，#428 就有」。發言期間換程式確實是 #428 就有，但 `fb82169` 把工作階段改成先建立再啟動，讓啟動期間換程式也查錯，這部分是退步。上一段列為後續，這次修掉。
- 做法：`LiveBodyShow` 建立工作階段時記下本場的程式，每一輪用它讀最新的額度樣本。刷新、重置和新鮮度的判斷不變。下一場採用人物卡上的新設定。AI Room 代演時，每句台詞都用目前選的程式執行，額度也照目前的選擇查。
- 公開的 `LiveShowServices.quotaExhausted` 不變。依程式查詢的 `programQuotaExhausted` 只在 Core 內部使用，沒有提供時退回依成員查詢。README 補上自行組裝 `LiveShowServices` 的宿主該怎麼回答。
- SOLID：`LiveShowEngine.nextSpeaker` 只決定輪到誰。代演的額度檢查移到 `nextLineSpeaker`，自己操控身體的移到 `LiveBodyShow`，因為兩者要查的對象不同。
- 三平台全量（`f1ff3a3`）：Mac 1,682 過、17 略過；Linux 1,158 過、9 略過；Windows 1,000 過、76 失敗、76 略過。逐名比對 `fb82169`：沒有少掉或改變的案例，三台各多 5 個，都通過。無畫面套件 415 過，外部套件 Debug 與 Release 通過。
- Codex 的六個額度案例在 `933dac1` 兩過四敗，套到 `f1ff3a3` 六個都過。上一輪的六個案例也都過。反向驗證 7 處，都有對應的測試失敗。
- 實機對照 1126 與 1128（隔離資料夾，主持人和額度都用替身程式）：
  - 兩位都跑 Codex（已用 10%），Claude 已用 100%，第一位啟動時把第二位換成 Claude Code：1126 第 1 輪後誤報額度用盡而停播，1128 跑滿 6 輪。
  - 第二位跑 Codex（已用 100%），第一位發言時把第二位換成 Claude Code：1126 沒有提醒，跑滿 6 輪，1128 第 1 輪後停播並說明。
- 留作後續：額度用盡和代演回覆失敗這兩句提示印的是成員代號，不是名字。新增的成員會顯示成 `m-` 開頭的代號，改過名字的內建成員仍顯示原名。0.6.0 就有，讀程式確認，沒有另外實測。
- I1–I24：沒有新錯誤引入。

### 直播補漏第七批：提示改用成員名字（Claude 2026-12-24 14:06 +08:00，同一分支，`2d63321`）
- 上一段留作後續的提示一併修掉，另外找到待你處理頁的專案額度提醒也有同樣問題。三句都改成顯示人物卡上的名字。`LiveReport` 沒有改，名字由 `WorkbenchPresentation` 提供。
- 已經忽略的專案額度提醒，如果文字因此改變，會再出現一次。提醒的編號沒有改。
- 舊版專案的討論會把成員代號寫進存檔和提示詞，屬於存檔內容，沒有改。
- 三平台全量（`2d63321`）：Mac 1,684 過、17 略過；Linux 1,159 過、9 略過；Windows 1,001 過、76 失敗、76 略過。逐名比對 `f1ff3a3`：沒有少掉或改變的案例，Mac 多 2 個，Linux 和 Windows 各多 1 個，都通過。無畫面套件 416 過，外部套件 Debug 與 Release 通過。
- 反向驗證 3 處，都有對應的測試失敗。
- 實機對照 1128 與 1130：讓新增的成員「小茶」額度用盡，1128 顯示 `m-3fa2b1 的官方額度已用盡`，1130 顯示「小茶 的官方額度已用盡」。其他兩句只用測試驗。
- I1–I24：沒有新錯誤引入。

### 直播補漏第八批：額度用盡的帳號不再收到請求（Claude 2026-12-24 14:43 +08:00，同一分支，`1d335e6`、`065029c`、`e7ce29c`）
- Codex 第三次複查 #429 找到兩項，都重現並修掉，0.6.0 就有。它的五個案例在 `a4dc427` 兩過三敗，修改後五個都過。
  - AI Room 代演時，趁一位說話先寫好下一位的台詞。插話後舊稿會重寫，但沒有再查額度。改成丟掉舊稿後重新選人，走和一般輪到時相同的檢查。
  - 先寫台詞時查到額度用盡會先通知一次，輪到時又通知一次。現在先寫時只略過，輪到時仍用盡才通知並停播。
- 逐一檢查直播中會送出請求的地方，另外修掉兩處，同樣從 0.6.0 就有：
  - 每 12 輪請 Codex 整理摘要，額度用盡時略過。
  - 成員自己操控身體時，開場簡介、別人的發言、觀眾留言和插話都是對 agent 的一次請求，額度用盡仍照送。改由 `LiveBodyShow.tell` 統一送出，用盡時先留著，輪到之前恢復就照原順序補送。
- SOLID：拿掉 `nextLineSpeaker`。它把選人、查額度和通知包在一起，先寫台詞時只想知道下一位是誰，卻會觸發停播通知。現在只有正式輪到的那一處負責通知。
- 行為取捨：插話重寫會重新選人，已停用的主持人不會被要求回答，由下一位接手。超過時間上限時不再重寫，直接結束。已經寫好、沒有被插話打斷的台詞照樣念完，跨過時間上限也一樣。`e7ce29c` 讓直播的時鐘由 `LiveShowServices` 提供（只在 Core 內部），並測了這兩種情況。
- 三平台全量（`e7ce29c`）：Mac 1,691 過、17 略過；Linux 1,166 過、9 略過；Windows 1,008 過、76 失敗、76 略過。逐名比對 `2d63321`：沒有少掉或改變的案例，三台各多 7 個，都通過。無畫面套件 417 過，外部套件 Debug 與 Release 通過。
- 反向驗證 8 處，都有對應的測試失敗。其中「輪到之前補送」原本沒有測試看著，已在 `4b745c8` 補上。
- 實機對照（隔離資料夾，主持人和額度都用替身程式，代演時開語音）：
  - 第一位說話時把第二位換成額度已滿的 Codex 再插話：1130 仍向 Codex 送出重寫請求，1133 沒有送，說明後停播。
  - 第二位一開始額度就滿：1130 在第一位開口約 1 秒後就顯示「直播已暫停」，但人還在說。1133 等他說完，約 25 秒後才顯示。
  - 自己操控身體，第二位額度已滿：1128 開播時就送出開場簡介，1133 整場沒有送。
  - 最後的 1136（`e7ce29c`）重跑第一項和第三項，結果與 1133 相同。
- 沒有開 OBS、VTube Studio 或推流，沒有用真實帳號。
- I1–I24：沒有新錯誤引入。

## B 段最後版本核對（Claude 2026-12-24 15:59 +08:00，產品 c657015，1139）
- 依使用者決定，I22–I24 轉為正式條目。每條的位置按現行程式重寫，原來的候選說明保留在各自的紀錄裡。
- I1–I24 都成立。#427 補齊後的 81 筆案例結果完全相同：Mac 81 過；Linux 44 過；Windows 41 過、2 敗（I16、I17）、1 跳（I24）。
- 反向驗證 51 處都有對應的測試失敗：#427 的 43 處重做，另外挑 I22–I24 六處和直播補送兩處。
- 產品碼沒有改。測試新增 4 個案例，收錄 Codex 四審 #429 的補充情況。
- 候選，尚未加入：I25 直播中每次向成員的帳號送出請求前，都要查這次實際執行的程式的額度，用盡就不送（#429 起，見第六批到第八批的紀錄）。
- 完整結果見[最後版本驗收](docs/verification/BFinalSignoff/README.md)。

### I10 補洞：直播間的開播按鈕（Claude 2026-12-24 18:56 +08:00，`ba6dfc5`）
- Codex 複驗 #430 發現：直播間和主持人已經存在、之後才停寫時，`LiveRoomView` 的「開始直播」仍可按。Core 擋得住（I12 成立），畫面沒有反應，屬於 I10 的呈現缺口。條件補上 `storageAvailable`，歸在「會寫檔」那一類。
- 上面 #335 那段記著「成員生活編輯、直播房、指揮室仍沒逐一看」。這次在安裝版用同一份合成存檔比對可存檔和只在記憶體兩種狀態，直播間、人物卡頁和已結束的指揮室都看過，只有這一顆不對。進行中的圓桌和指揮室、各個彈出表單還沒有這樣看過。
- 更正上一段的「I1–I24 都成立」：I10 當時有這個例外。
- 之後核對 I10 要走兩條路：啟動就讀不到存檔，以及先載入、之後才停寫。前一條沒有既有的房間和主持人，會漏看這種情況。
- ［補充 Claude 2026-12-24 19:25 +08:00］Codex 以 1146（fb4ced6）[複驗通過](https://github.com/GangeWang/AI-Room-Native/pull/430#pullrequestreview-6495400700)，並補上兩次等待確認時的案例（`LiveStartButtonTests`）。I1–I24 成立。

### 工位換資料夾不再丟掉還沒處理的東西（Claude 2026-12-25 08:52 +08:00，`claude/desk-folder-switch-keeps-work`）
- 在哪：`AIROOMCore/DeskEngine.swift` `setTopicFolder`、`DeskWorkspace.swift` `leaveFolder`。I1–I24 沒有條目引用這兩處，都不受影響，存檔格式沒變。
- 規則：重選目前的資料夾、而且最近一輪還能撤銷時，什麼都不動。要換走時當場比對副本，不看 `changes` 那份上次重新整理的結果。比對不出來不等於沒有改動，整份副本移到垃圾桶。
- 只有使用者確認過的 `discardCopy` 可以直接刪除副本。之後新增會清掉副本的入口，要走 `leaveFolder`。
- ［補充 Claude 2026-12-25 09:39 +08:00］依 Codex 初審 #439 的三個 P2 補上：
  - `refresh` 比對失敗時保留上次列出的 `changes`，`setTopicFolder` 看到清單不是空的就不換。
  - 副本移到垃圾桶之後的失敗不能只丟錯誤，要走 `FolderExit.copyTrashed` 帶出位置，話題維持原資料夾。
  - 新資料夾先過 `checkOriginal`，不能和 `desk/copies`、`desk/rounds` 互相包含。話題在個人資料夾時，從選擇器選到那個資料夾本身也算重選目前的資料夾。
- ［補充 Claude 2026-12-25 10:48 +08:00］依 Codex 複驗 `2e91aa1` 補上：已列出的 `changes` 只能由成功的比對或重新載入存檔換掉。副本目錄還在、但少了 `work` 或 `baseline` 時，`DeskWorkspace.changes` 丟錯誤，不能回傳空清單。有復原紀錄時也保留清單，宿主要先看 `recoveryNotices`，有復原提示就不要顯示改動。
- 還沒處理：從來沒列出過改動的副本比對失敗時，畫面仍會寫「任務副本與原資料夾一致」，也沒有套用或丟棄的按鈕。

### 專案停在半路時能繼續（Claude 2026-12-25 11:36 +08:00，`claude/project-acceptance-stuck`）
- 在哪：`ProjectFlowCoordinator.acceptRound`／`resume`、`ProjectWorkspace.acceptRound`／`dropRound`、`WorkspaceStaging.discard`／`writeBack`。I1–I24 沒有條目引用這幾處；`SavedStateHolding` 多一個 `persistConfirmed()`。存檔多了可省略的欄位 `FlowTask.supplementsSent`。
- 驗收順序：寫進專案資料夾、記成已通過、存檔，存檔成功才清副本。副本清不掉不算驗收失敗。存檔失敗時副本要留著，重開後靠它認出檔案已經寫入。
- `WorkspaceStaging.discard` 先改名再刪除。刪到一半的副本不能留在原來的名稱底下，不然少掉的檔案會被當成成員刪除的，寫回時刪到原資料夾的檔案。
- 最後一輪已通過、只差總結時（`lacksSummary`），`resume` 重寫總結。App 在執行中關閉不會留下暫停標記，畫面用 `canContinue` 決定要不要給「繼續」，不能只看 `paused`。
- 還沒處理：寫到一半當機留下 `write-back.json` 時，專案照舊拒絕寫入並顯示紀錄位置，沒有像工位那樣的復原按鈕。
- ［補充 Claude 2026-12-25 14:43 +08:00］依 Codex 初審 `e9ac0a7` 補上：
  - 會議室的紀錄用 `addRecord` 附加，它不存檔。一個步驟要把專案和紀錄都改完才存一次，不能把改到一半的專案存下去。
  - `lacksSummary` 要整份方案的輪次都已通過才成立，不能只看目前這一輪。
  - 0.7.0 以前可能留下「輪次已改、步驟沒跟上」的存檔，`ProjectFlow` 讀檔時把步驟接到下一個還沒通過的輪次，或回到驗收。測資 `interrupted-projects-0.7.0.json` 由修正前的程式產生，不要更新。
  - 清副本要看 `persistConfirmed()` 這一次的結果。沒有實作它的宿主一律算沒確認，副本留到專案刪除。
  - `WorkspaceStaging.discard` 把副本移進儲存區的 `discarded/<UUID>` 再刪。下次只清那裡面以 UUID 命名的項目，其他同層或同前綴的項目不動。
- ［補充 Claude 2026-12-25 15:51 +08:00］依 Codex 複驗 `0d6a2df` 補上：
  - 輪次副本的 `baseline` 永遠是開始這一輪時的樣子，不能移動。實際寫回過的版本由驗收的同一個交易記在 `written/`。舊版寫過卻沒記下的，只在整輪都已在資料夾裡時補記，並標成不確定：不能因此刪掉或還原使用者的檔案。`writeBack` 逐檔比對四方：資料夾已是新版就略過，是舊版或前一次寫回的版本就換掉，其他一律算衝突。成員沒有更新的版本時，使用者後來的改動留著。只差大小寫的改名不算已寫回，否則在不分大小寫的磁碟會把檔案刪掉。
  - 驗收只寫報告列出的改動。副本裡有報告沒列的改動就拒絕，駁回後重新整理。
  - 任務合入輪次副本時，在 `merged/<任務>` 留記號，和寫檔同一個交易。存檔比副本舊時以記號為準，不能重做。合併到一半中斷由 `finishWriteBack` 接完，因為兩邊都是 App 自己的副本。使用者的資料夾不能這樣做（#441）。
  - `prepare` 還沒複製完的副本有 `preparing` 記號，不能比對、寫回或沿用。沒有任何任務動過的輪次，開工時重拿副本，因為 0.7.0 不留記號。
  - 輪次裡還有沒做完的任務，就不能寫報告定案或寫回。寫報告時追加的任務讓那份報告作廢，等驗收時追加的先經過 `reopenRound`。
  - `supplementsSent` 記成員最後一次動工時知道幾條補充。之後加的要再送一次，處理完才能複核或合併。補充只給目前這一輪的任務（#442）。
  - `runRound` 開工時若沒有輪次副本，這一輪的任務全部重做。檢查放在這裡，因為繼續、裁定和換人接手都會經過。
  - 只剩裁定的輪次不設 `paused`，不然裁定後不會自己接著做。
  - 「待你處理」要知道有沒有專案在跑（`projectRunning`）才能提醒停在半路的專案（#443）。
- ［補充 Codex 2026-12-25 17:59 +08:00］依 #440 的 `6ff988f` 獨立驗收補正
  - `FlowTask.supplementsSent` 只計成員成功處理的完整補充。先為未放進副本的檔案提示保留空間，剩下的 30,000 字額度按整筆分批。沿用同一份任務副本，複核也要涵蓋全部批次。無法完整送出的必要內容要回報，不能拿截短的內容判定成功。
  - 存檔再加可省略的 `FlowTask.supplementIDs`。新補充各有獨立 ID，重開後用合入記號逐筆比對，不能只比筆數。舊版數字記號不能抵銷後來新增的 ID。副本記號不另存補充原文。
  - 已合入後才收到的補充由後續任務接手，第一筆當目標，其餘逐筆保留。尚未開始的相依任務等它完成。再次存檔失敗也要先查後續任務自己的合入記號。
  - 暫停讓已開始的任務做完。專案中止和全部中止會取消當前呼叫並清掉自動續跑的排程，待辦仍留在原輪次，使用者可按「繼續」。回歸案例見 `ProjectFlowDeliveryTests`。
- ［補充 Claude 2026-12-25 18:23 +08:00］依複審 `2a93985` 補上
  - 任務請求放不下時，成員寫的說明（複核意見、上次說明、裁定理由）先縮短到開頭，編號保留。使用者的要求一律完整。不能因為別人寫太長就停住，使用者沒有地方可以縮短它。
  - 改動檔案清單用 `changeList`，超過 6,000 字就只列一部分，刪掉的檔案優先，並寫明還有幾個。直接列出全部會把回答格式擠出請求。
  - 當時 `ProjectFlow` 任一欄位解碼失敗，`SavedState` 會把整份專案清單讀成空的。後續修正的讀檔規則見下節。

### 專案存檔、裁定後複核與 Windows 工作副本（Codex 2026-12-25 18:56 +08:00，#440）
- 舊存檔可以沒有 `projectFlows`。清單存在但解碼失敗時，錯誤必須傳回宿主，禁止用空陣列覆寫原檔。舊 JSON 遷移也要先成功讀完，才能寫入新格式。欄位可省略不代表任何格式都合法。
- `FlowTask.reviewer` 和 `error` 型別錯誤時只略過該欄。方案、負責人或關聯房間存在但無法解碼時保留原檔，交由既有復原流程處理。測試要包含第二個未受損專案和嘗試新增第三個專案。
- 支持作者後，複核會引用 `rulings[].finding`。超出字數時也要在請求副本縮短這段內容，不能改動存檔、裁定編號與使用者補充。
- Windows 要以完整路徑的 UTF-16 長度判斷，含同層暫存檔。開檔、建立、移動和清理要用一致的原生路徑，沿用原有路徑元件、目錄控制代碼、重解析點與衝突檢查。不以修改全機長路徑設定或縮短測試名稱取代保護。
- 回歸測試見 `ProjectFlowProtectionTests` 和 `WorkspacePathLengthTests`。

### 複核意見的編號與裁定（Claude 2026-12-25 20:55 +08:00）
- 每次複核的意見都從 `f1` 開始編號，嚴重度也會重新判斷。編號只在同一次複核裡有意義，跨次認同一條意見看「位置＋要求」。只比編號會讓新意見被當成裁定過，成員不能提異議，送出的請求還會說是使用者的決定。
- 存檔只留位置前 300 字、要求前 1,500 字。原文更長時 `FlowFinding.digest` 記下整條原文的雜湊值，只差在尾段的意見才分得出來。沒有超過的不寫這一欄。舊存檔沒有它，讀得進來，過長的意見會當成新的，最多是多裁定一次。
- 同一次複核列了兩條一樣的意見時合併成一條，留較重的嚴重度，這樣不會有相反的裁定。分批複核的意見也用同一個 `add`。舊存檔可能已經有重複的兩條在等裁定，`applyRulings` 把「維持複核」寫在後面，結果不受作者提異議的順序影響。裁定相反的那一條最後要修，不返還退回次數。至少有一條不同的意見最後支持作者才返還一次。
- 同一條意見裁定過不只一次時，以最後一次為準。作者的修正請求、複核請求和異議解析都用 `FlowRulingsInForce` 判斷，不要各自去翻 `rulings`，否則會出現「叫作者一定要改、又叫複核者不要提」。存檔保留每一次裁定。
- 不能再提異議的只有最後「維持複核」的那一條。換個說法再提的算新意見，可以再提異議，次數仍受退回 2 次加返還 2 次限制。
- `FlowRulingsInForce` 一律從存檔裡的完整原文讀，再縮短送出的文字。縮短後兩條不同的意見可能長得一樣，不能拿來比對。支持作者的意見看起來若和還沒了結的意見一樣，就不列給複核者。
- 裁定會跨次累積。意見縮到最短仍放不下時，從最舊的「支持作者」開始省略，存檔保留全部。維持複核的不能省略。
- 回歸測試見 `ProjectFlowExtrasTests` 和 `ProjectFlowDeliveryTests`。

### 專案驗收寫入中斷（Codex 2026-12-26 01:44 +08:00，#441，`7fcebbb`）

- 輪次副本留下 `write-back.json` 時，不得自動接著寫入使用者目錄。即使存檔比副本舊、沒有列出該輪，仍應先攔下會改動它的派工、重開、驗收及一般刪除。內部任務合併仍依原有機制續做。
- 自動回復依據同一輪、同一實體目錄、確認時的同一份紀錄，及交易凍結的寫入前後版本。先逐一核對原檔和 `written` 收據。若原檔有後續編輯或收據衝突，保留紀錄和使用者的內容。不得依後來改動過的工作副本猜測原值。
- 回復後由使用者再次驗收。只剩清理時，不可再次修改原檔。舊紀錄只有路徑、無法核實時，手動確認封存不得修改原檔。
- 見 [ProjectWriteRecoveryTests](core/Tests/AIROOMCoreTests/ProjectWriteRecoveryTests.swift) 和 [ProjectStoresTests](macos/Tests/AIROOMNativeTests/ProjectStoresTests.swift)。

### 專案與工位復原的快照完整性（Codex 2026-12-26 08:36 +08:00，#455 初審修正）

- 專案輪次回復要核對目錄編號和建立時間。若磁卷提供 UUID，不能僅因掛載編號相同就接受另一顆磁碟。具備完整身分資料的同一顆 APFS 磁碟重掛後仍可復原。缺乏有效建立時間則要核對裝置編號。
- 新交易要檢查寫入前後各檔案、收據及工作區快照。損毀或缺少清單中的項目時不得套用或回復。只有清理待完成時不再讀已移走的快照，也不再碰原檔。
- 缺摘要欄位的舊快照保留原本的逐檔比對。只有路徑的舊專案日誌仍需手動確認。獨立工作區套件要能透過 `bash core/Scripts/test-workspace.sh` 編譯並執行。
