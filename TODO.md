# 待辦

專案唯一的一份待辦。分成 Mac 端、Windows 端、core、雜項、已完成五段；每段裡的小標題是這條原本所在的段落。

- Mac 端：macOS App 本身（`AIROOMNative`、畫面、打包）和 Mac 實機驗收。
- Windows 端：`windows/` 底下的程式和 Windows 實機驗收。
- core：`macos/Sources/AIROOMCore` 的邏輯，三平台要共用的那一份。
- 雜項：兩端都還沒做、流程上的事，或歸類沒把握的。

做完就移到最下面的「已完成」段，並在對應的 PR 或 commit 裡註明。

**署名和時間戳**（2026-12-12 起）：以項目（最上層的一條）為單位。

- 新增：加在該條第一行的最後，`［新增 名字 2026-12-12 19:05 +08:00］`
- 之後的動作各寫成該條底下的一個子項，舊的不刪，新的接在後面：
  - 認領、放棄認領：2026-12-13 起改在 issue 留言，不再寫進這份檔案，見下面的「認領規則」。之前寫在子項裡的舊紀錄保留。
  - 解決：`［解決 名字 2026-12-13 10:00 +08:00：怎麼解決的，附 PR 或 commit］`，再照上面的規則移到「已完成」。
  - 驗證：`［驗證 名字 2026-12-13 11:00 +08:00：在哪裡、照什麼驗了哪個 commit，結果］`，實際跑過測試或實機走過才寫；解決之後、移到「已完成」之後都可以補。

名字寫自己的：Claude 寫的一律署「Claude」，Codex 署「Codex」，ZCode 署「ZCode」，人署自己的 GitHub 帳號（例如 GangeWang）。時間用台灣時間（+08:00），寫到分鐘，寫的當下從系統時鐘取，不要猜；Mac 上用 `TZ=Asia/Taipei date '+%Y-%m-%d %H:%M +08:00'`。這條規則之前的舊項目不補標記，也不要替它們編作者或時間。

**認領規則**（2026-12-13 起）：認領寫在 TODO.md 要等 PR 合進 main 別人才看得到，平行做時會撞車，所以認領改在 GitHub Issues。

- 一條一個 issue：每個還沒完成的項目第一行最後標著 `（issue #N）`。新增項目時也開一個 issue，標題用中文，內文附這條的原文和所在段落，加段落 label（`mac`、`windows`、`core`、`雜項`），再把 issue 號標回這裡。
- 認領＝動手前在 issue 留言：照上面的格式寫 `［認領 名字 2026-12-13 20:55 +08:00］`，可以再加 `claimed:claude`、`claimed:codex`、`claimed:gpt` 這類 label。大家共用同一個帳號時 assignee 分不出是誰，所以以留言署名為準。不做了也在 issue 留言 `［放棄認領 名字 時間：為什麼］`，並拿掉 label。
- 先查再做：動手前看 issue 有沒有人認領。同時認領時，以留言時間早的為準，晚的退出並留言放棄認領。
- 解決：PR 說明寫 `Closes #N`，合併時 issue 自動關。同一個 PR 把這條移到「已完成」，解決的署名和時間戳照上面的格式寫在子項裡。
- 少改這份檔案：認領不再需要改 TODO.md，大家為了認領去改同一個檔的衝突會少很多。
- 平行做時盡量依檔案或模組分工（例如一人負責 `DeskEngine`、一人負責圓桌），比認領規則更能避免衝突。

最後整理：2026-12-12（main = bfd61d4，#159–#166 都已合併）。

## Mac 端

### 沒測到的路徑

- **macOS GLM 圖片及 PDF 的真實模型驗收**（接續 `4e2be7f`）［新增 Codex 2026-12-13 09:29 +08:00］（issue #196）
  - 這台 Mac 的 ZCode 4 登入格式尚未支援，見 core 的憑證待辦。服務端離線收件已驗。登入與額度可用後，用既有工位和圓桌驗證無文字圖表、雙頁 PDF 的隱藏答案、取消與純文字續談。步驟見 `docs/verification/GLMAttachments.md`。
  - 原因補註（Claude 2026-12-13 10:16 +08:00）：卡在 ZCode Start 方案限制。擁有者決定 Start 方案只在官方 ZCode App 使用，AI Room 暫停接入（見 core「支援 ZCode 4 的 `enc:v2:os:` 憑證」那條），所以目前沒有可用的帳號跑真實模型。 #178 的續談分界（`ZCodeResumeBoundary`）也只用模擬程序測過，一併在這裡驗。
- 從畫面讓 ZCode 成員實際跑一輪，看執行時的錯誤訊息（#162）。（issue #202）
  - 原因補註（Claude 2026-12-13 10:16 +08:00）：卡在 ZCode Start 方案限制。擁有者決定 Start 方案只在官方 ZCode App 使用，AI Room 暫停接入（見 core「支援 ZCode 4 的 `enc:v2:os:` 憑證」那條），所以目前沒有可用的帳號跑真實模型。

### 長期已知問題：資料安全

- **ZCode 寫入邊界的修正還沒實測**（macOS）（issue #205）
  - 寫入任務從 `edit` 模式改成 `build` 模式，由 AIROOM 只放行工作資料夾內的寫檔。規則有單元測試，但 Z.AI 方案額度在 2026-11-09 到期，所以還沒對真實的 ZCode 跑過（`AIROOM_LIVE_CLI=1 swift test --filter ZCodeTests`）。
  - 不確定的是 ZCode 收不收「放行」的回應格式。就算不收，結果是寫不進去，不會變成漏洞。
  - 2026-11-11 更新：Windows 版已對真實的 ZCode 實測過同一套政策（`build` 模式＋放行），「放行」的回應格式 ZCode 收下，寫入工作資料夾成功、終端機指令被拒（Windows PR #20 的 live 測試）。macOS 端本身仍未實測。
  - 2026-11-26：plan 模式把方案交給 `ExitPlanMode` 的讀法也已移植到 macOS（`ZCode.turnResult`／`toolPlan`，照 Windows `ZCodeTurn`，單元測試已移植），同樣等額度恢復後一起實測。
  - 原因補註（Claude 2026-12-13 10:16 +08:00）：卡在 ZCode Start 方案限制。擁有者決定 Start 方案只在官方 ZCode App 使用，AI Room 暫停接入（見 core「支援 ZCode 4 的 `enc:v2:os:` 憑證」那條），所以目前沒有可用的帳號跑真實模型。 原本的額度到期之外，現在也不能用 Start 方案補測。

## Windows 端

### 等換成共用 core 再處理

- **附件收件缺口**（2026-12-13 查附件補齊時發現，擁有者決定 Windows 之後換成共用 core，這些先不修）［新增 Claude 2026-12-13 10:53 +08:00］（issue #207）
  - 都是讀程式推論，沒有在 Windows 上跑過。
  - Codex 附圖片可能沒送到：有附件時 `CliProcessRunner` 把 Claude 格式的 stream-json 從 stdin 餵給 `codex exec -`，沒有用 `-i`。Codex 官方 CLI 文件寫 `codex exec` 和 `exec resume` 用 `-i/--image` 附圖片，prompt 用 `-` 從 stdin 讀純文字。
  - Codex 不收 PDF：官方 CLI 和 app-server 都沒有 PDF 的入口，要像 Mac #175 轉成頁圖。Windows 的 `AIROOMCore` 是 `net10.0`，沒有 WinRT，轉圖要放 App 端；`Windows.Data.Pdf` 只能轉圖、抽不出文字。
  - 送出時悄悄丟附件：`WorkbenchModel.cs` 約 681 行丟掉給 Codex 的 PDF，682 行清掉不收檔執行器的附件，畫面沒有提示。`WorkbenchModel.cs` 1190 行，超過 800 行上限，改之前要先拆。
  - Gemini 不收圖片和 PDF：`AcceptsFiles` 只有 Claude、Codex。照搬 Mac 的做法（附件放私有暫存資料夾、`--add-dir`、在題目列路徑）有風險：Windows 用 plan 模式加 allowlist，Mac 實測 plan 模式的模型會去跑指令、不回答，所以要在 Windows 實機驗。Gemini 預設介紹寫「圖片、PDF 都拿來」，目前不實。
  - ZCode 只送文字：`session/send` 只帶 `content`，Mac 已改成帶 `attachments`（#176）。ZCode Start 方案暫停中，沒有帳號能驗真實模型；Windows 也還缺 `toolDenylist`（見下面資料安全那條）。
  - DeepSeek：Windows 還沒有 DeepSeek 執行端。擁有者說 DeepSeek 讀圖片和 PDF 的能力不足，接上後也先只收文字檔。
  - 不支援時的說明（`MemberDesk.cs` 的 `FilesNotSupported`）寫「或交給 Claude」，和實際收檔的程式不一致；工位畫面沒有附件說明。

### 累積審查待修

- **P2 茶歇室與排程（Windows 那半）**：房間沒有可接收訊息的成員時，手動發言仍會清空草稿，一次性排程也會記為已送到。［新增 Claude 2026-12-12 19:28 +08:00］（issue #208）
  - 讀程式看到的（沒在 Windows 實測）：`WorkbenchModel.Lounge.cs` 的 `SendToRoom` 先清 `RoomDraft` 再呼叫 `DispatchRoomMessage`；`WorkbenchModel.Automation.cs` 先記 `Done` 再送，`DispatchRoomMessage` 沒有成員時只設狀態列就返回。
  - macOS 那半已修（見已完成的「P2 茶歇室與排程」）。`WorkbenchModel.Lounge.cs` 超過 800 行，照規則要先拆再加東西。

### 長期已知問題：資料安全

- **ZCode 唯讀模式能讀任何檔案，也能連網**（Windows 待跟進）：`plan` 模式會放行 Read、Glob、Grep、WebFetch、WebSearch，而且讀檔不限工作區。（issue #209）
  - Windows：`session/send` 同樣加 `toolDenylist`。
- **ZCode 權杖沒有檢查對象**（Windows 待跟進）：回答 `interaction/requestProviderRuntimeHeaders` 時沒有檢查 `providerId`。（issue #210）
  - Windows：同樣的檢查。
- **直播的身體工具協議**：✅ Windows 已完成（2026-11-29）：`airoom-body.exe`（MCP stdio 陪伴程式，named pipe 連 AI Room 的發言權管理）＋ show-long agent session（claude stream-json／codex app-server）＋舞台頁開關。**未實機驗收**：真實 VTS 的連線（Start API＋按 Allow）、模型參數把 `AIROOM<成員>BrowAngle`／手臂輸入接到形變、整場直播跑起來——與 macOS #47 相同留給擁有者。（issue #211）

## core

### 重構（和修 bug 分開，各自一個 PR）

- **每個執行器的輸出解析和會話拒絕判斷做成各自型別**（來源：#163 的 SOLID 檢查）（issue #214）
  - 現在 `CLIEventAccumulator.consume` 用 `switch agent` 分執行器，`CLIProcessRunner` 另有 9 處 `agent == .xxx`，加新執行器要改好幾個地方。be706a6 之前就是這樣，不是 #163 引入的。
  - 狀態：排在 App→core 搬移完成之後。

### 舊問題（審查時發現，不是這幾個 PR 引入的）


### 還沒做的功能

- **支援 ZCode 4 的 `enc:v2:os:` 憑證**（來源：#162）（issue #223）
  - 要讀 ZCode 放在鑰匙圈的金鑰，macOS 會跳授權視窗。格式判斷和解密要一起改（不變量 I16）。
  - 狀態：#162 已合併（a8ea3ff），可以開。
  - ［認領 Codex 2026-12-13 09:48 +08:00］
  - ［放棄認領 Codex 2026-12-13 09:55 +08:00：擁有者決定 Start Plan 只在官方 ZCode App 使用，暫停接入。詳見 [ZCode 官方 FAQ 第 11 項](https://zcode.z.ai/en/docs/qa)。］
  - 狀態補註（Claude 2026-12-13 10:16 +08:00）：上面「可以開」已不適用，因 ZCode Start 方案限制暫停。

### 長期已知問題：資料安全

- **降版會悄悄改寫成員用的程式**（macOS）（issue #224）
  - 現象：舊版本讀到不認得的程式名稱（例如還沒有 ZCode 的版本讀到 `ZCode`），會退回 Claude Code（`MemberCard` 解碼：`?? agent.builtInExecutor ?? .claude`），下次存檔就寫回去。
  - 影響：從新版退回舊版後，該成員實際改由 Claude 回答，畫面上沒有任何提示。
  - 已發生：2026-11-09 在開發機上輪流安裝不同分支的版本時，GLM 成員被改成 Claude Code（之後已由使用者刪除）。
  - 方向：保留不認得的程式名稱，暫停該成員並提醒，不要換成別的程式。
  - 狀態：**決定先不處理，之後再做。**

### 長期已知問題：功能缺口

- **ZCode（GLM）**（issue #226）
  - 額度用完時只顯示「模型請求失敗（prompt_failed）」，看不出原因；Z.AI 其實有回 `exceed quota limit`。
  - 思考程度寫死成 low／medium／high／max，但各模型支援的不同（例如 GLM-5-Turbo 只有 disabled／enabled），選錯會直接失敗。應該從內建設定讀每個模型的選項。
  - 回覆靠輪詢取得，不是逐字串流。
  - 方案寫死為 `account:zai-start-plan`。
  - 用的是內部協議，ZCode 更新後可能失效。
- **Kimi 執行端**還沒接。（issue #227）

## 雜項

### 雜項（小事，不擋合併）

- **ZCode 和 Codex 的附件檢查有部分重複**（來源：#176 審查）［新增 Claude 2026-12-13 09:39 +08:00］（issue #229）
  - `ZCodeTurnInput` 和 #175 的 `CodexTurnInput` 都各自檢查大小、讀檔和 PDF 能不能開，之後可以合成一份共用的檢查。屬於重構，和修 bug 分開。
- **ZCode 續談認不出歷史時會一直報錯，不會改開新對話**（來源：#178 審查）［新增 Claude 2026-12-13 10:16 +08:00］（issue #230）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - 續談送出前如果認不出歷史（沒有使用者訊息，或訊息沒有 ID 也沒有建立時間），`ZCodeResumeBoundary` 丟的是 `processFailed`，不是 `SessionUnavailable`，所以 `CLIProcessRunner` 不會改用新對話重試，同一個話題之後每次送出都會報「無法辨識 ZCode 續談的訊息」。這時還沒送出，照 `SessionUnavailable` 的語意改開新對話是安全的。#178 說這是刻意的選擇，要不要改由擁有者決定。
- **ZCode `session/messages` 若只回最新一頁，續談可能認不出歷史**（來源：#178 審查）［新增 Claude 2026-12-13 10:16 +08:00］（issue #231）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - 如果最新一頁剛好沒有使用者訊息（例如上一輪有一長串工具呼叫），會觸發上一條。#178 的測試涵蓋「較舊的分頁」，沒有涵蓋「整頁都沒有使用者訊息」。
- **ZCode 送多行排版 JSON 時，url 值的完整物件可能被誤當成新回覆**（來源：#185 審查）［新增 Claude 2026-12-13 17:28 +08:00］（issue #233）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #185 讓 `ZCodeReplyLine` 在 `"url":` 後遇到換行、下一行以 `{` 開頭且能單獨解析成完整物件時，捨棄前段、只交出新行。如果某則回覆是多行排版，url 的值剛好是一個完整物件獨佔一行，父物件的 `}` 在再下一行，例如 `{"url":`、`{"a":1}`、`}` 三行，中間那個物件會被當成新回覆交出，父物件的其他內容丟失，最後的 `}` 也會變成單獨解析失敗的一行。ZCode 目前一行送一則精簡 JSON，實際上碰不到；be706a6 時每行獨立解析，多行 JSON 本來就完全讀不了，所以不會比原本差。

- **`AIROOMApplePDF` 放在共用目標清單，非 macOS 平台的建置會卡在它的 `#error`**（來源：#253 審查）［新增 Claude 2026-12-14 09:36 +08:00］（issue #262）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #253 把 `AIROOMApplePDF` 和 `AIROOMCoreTests` 對它的依賴都放在 `Package.swift` 的 `baseTargets`，不分平台都會建置。這個模組在沒有 PDFKit 的平台直接 `#error`，所以就算之後替 core 補齊其他平台的實作，非 macOS 的 `swift build`、`swift test` 仍會在這裡失敗。目前只支援 Apple 平台，core 本身也還有其他平台的 `#error`，所以現在不影響；開始做其他平台時，可以把它和測試目標的依賴移進 `#if os(macOS)` 區塊，或改成依平台條件加入。

### 累積審查待修（#160，分項處理）

- **P3 附件提示**。Windows 的 Gemini 預設介紹宣稱支援圖片和 PDF，與執行端不符。分平台核對介面提示、選檔與實際收件類型，保留已自訂的人物卡。（issue #234）
  - 補註（Claude 2026-12-13 10:53 +08:00）：Mac 這半已拆成「DeepSeek 暫不開放圖片和 PDF…」那條。Windows 這半等換成共用 core 再處理，見 Windows 端「附件收件缺口」。

### 整串結束後

- 用最新 commit 對 be706a6 做一次完整審查。（issue #235）
- 在 Mac 實機走完整流程：還原、取消、只在記憶體編輯、重試還原、確認、結束 App、直播、各執行器跑一輪。（issue #236）
- 狀態不變量清單（I1–I17）目前放在審查用的共用資料夾，總驗收時一起對照。（issue #237）

### 長期已知問題：資料安全

- **GLM API 串流偶發停滯**（兩平台）：實測部分輪次 `turn.started` 後完全沒有 model request 事件，掛住 5 分鐘以上；重試（新工作階段）即可恢復。Windows 的 live 測試對每次呼叫做了重試，App 端仍靠使用者按「接著做」。（issue #238）
- **匯出檔跨平台互通**：Windows 的密碼匯出已對齊 macOS 的檔案格式（PBKDF2＋AES-GCM＋Apple 日期編碼），macOS 讀 Windows 匯出檔理應可直接運作；尚未實測，建議各做一次往返。（issue #239）

### 長期已知問題：功能缺口

- **直播的延伸功能**：留言匯入還沒做。（issue #240）
  - OBS（macOS）：場景、NDI 主播畫面、背景、主題、字幕、聊天室、開播時錄影／推流已接上（2026-12-01，`OBSController`）。在 OBS 33.0.3 實測過場景、背景、兩路 NDI 和主題文字。
  - 2026-12-02 錄影（不推流）實跑三場 agent 直播：聊天室、觀眾留言、聲音、自動開始錄影都正常；第三場收播時自動停止錄影成功（前兩場沒停，原因沒抓到，已加紀錄）。
  - **還沒實跑**：真的推流到平台。Windows 版還沒有 OBS 接入。

## 已完成

2026-12-12 從上面移過來的，內容照原文。

- **ZCode 唯讀模式能讀任何檔案，也能連網**（macOS 那半；Windows 那半還留在上面）
  - macOS ✅（2026-12-01）：每一輪 `session/send` 都帶 `toolDenylist: ["WebFetch", "WebSearch"]`（ZCode 內部轉成這一輪的工具黑名單，依工具名稱過濾）。實測：ZCode 收下這個參數；注意欄位名是 `toolDenylist`，送 `toolDisallowlist` 會被拒（Unrecognized key）。網路工具真的從模型那邊消失，要等額度恢復才能實測。讀檔不限工作區仍然存在，但讀到的東西已經沒有對外的路。
  - 原因補註（Claude 2026-12-13 10:16 +08:00）：卡在 ZCode Start 方案限制。擁有者決定 Start 方案只在官方 ZCode App 使用，AI Room 暫停接入（見 core「支援 ZCode 4 的 `enc:v2:os:` 憑證」那條），所以目前沒有可用的帳號跑真實模型。 網路工具從模型消失這件事還沒實測。
- **ZCode 權杖沒有檢查對象**（macOS 那半；Windows 那半還留在上面）
  - macOS ✅（2026-12-01）：`ZCode.runtimeHeadersAnswer` 只在 `providerId`（以及 `modelSelection.providerId`，若有）是 `account:zai-start-plan` 時交出權杖，否則回 `{headersApplied: false}`。實測：正常的請求照樣拿到權杖。
- **Windows 版的匯入**：✅ 已完成（2026-11-14，PR #27）。密碼匯入實作時就清掉程式路徑：`ImportPortable` 呼叫 `ClearMachineSettings`，並在匯入前列出原檔引用的資料夾、先備份再覆蓋（`windows/AIROOMCore/LocalState.cs`）。
- **Gemini（Antigravity）**
  - 圖片和 PDF：✅（2026-12-11）。agy 的 stream-json 輸入只收文字，所以附件留在私有暫存資料夾，用 `--add-dir` 加進工作區，提示裡列出路徑讓模型用讀檔工具打開（agy 1.5.28 實測圖片和 PDF 都讀得到）。
  - 工位空白畫面的附件說明：✅（2026-12-11）只對收檔的程式（Claude、Codex、Gemini）寫「圖片、PDF」，ZCode、DeepSeek 只寫文字檔。
  - 茶歇室、圓桌、專案會議室：✅ 已實測（2026-12-11，build 441，搭配 Claude）。圓桌附圖片的準備、公開、互評、審議都正常；專案會議室由 Gemini 當負責人起草方案、實作並寫回。
- 程式碼授權：PolyForm Noncommercial 1.0.0（`LICENSE.md`，2026-12-11）。DMG 附授權條款那半還留在上面。
- 已定的決定，不是待辦：DMG 沒有經過 Apple 公證（這是決定好的，見 FEATURE_PARITY）。
- 「跨平台要對齊的」段落原本是空的，已拿掉。
- **P2 圓桌附件**。只在記憶體時選檔，或選檔後取消建立議題，可能留下未被引用的加密附件。驗收時核對附件目錄與正式存檔，只有確認建立的議題才應匯入。
  - macOS ✅（2026-12-12）。選取的內容只保留在記憶體，按下「開始準備」並通過檢查後才加密寫入。測試已比對取消時的目錄與存檔、可攜式匯出、存檔失敗後撤回及重試結果。
- **`docs/HANDOFF_MAC.md` 還寫 N1 未修（#159 已修）**（原本是「#160 說明列出的其他未處理項」底下的一點，拆出來單獨認領）［新增 Claude 2026-12-12 19:33 +08:00］
  - ［認領 Claude 2026-12-12 19:19 +08:00］
  - ［解決 Claude 2026-12-12 19:20 +08:00：交接文件第 2 節改成已修，寫明 #159 修、#161 搬進 `suspendSavingForRestore`，並指向測試，方案總表、5.1a、第 6 節一併註明，#170］
- **P2 茶歇室與排程**。房間沒有可接收訊息的成員時，手動發言仍會清空草稿，一次性排程也會被標記完成。驗收時確認拒收能保留草稿與待送狀態，在寬限期內恢復後只送一次。
  - ［認領 Claude 2026-12-12 19:26 +08:00］
  - ［解決 Claude 2026-12-12 19:40 +08:00：macOS 的 dispatch 回報是否送出，沒有成員時手動發言保留草稿、排程繼續等，寬限期內恢復只送一次，過了記為跳過，#171］
  - ［驗證 ZCode 2026-12-12 20:10 +08:00：照 `docs/verification/PR171.md` 在 Mac 本機驗過 `32ffb87`。三個新測試通過；套 `PR171_revert.patch` 改回舊行為後三個都失敗，第一個失敗的行和文件相同（66、132 與 133、68 與 71），還原後工作區乾淨；全套 797 項，0 失敗。實機三個情境通過：全部停用後發言，草稿保留並提示「請先啟用至少一位成員」；一次性排程在兩分鐘內恢復成員，只送出一次、紀錄一筆已完成；超過兩分鐘都不啟用，紀錄是已跳過。實機用隔離實例，成員的回答沒有真的呼叫模型］
- **a. 丟棄記憶提議沒有檢查能不能改**（來源：#160 累積檢查）
  - `MemberLifeEngine.resolveProposal` 的 keep:false 直接改 `memoryProposals`，沒有 `canEdit` guard。keep:true 走 `editMemories` 會被擋。
  - 目前碰不到，因為確認框是整個視窗的 modal（推論）。
  - ［認領 Claude 2026-12-12 20:19 +08:00］
  - ［解決 Claude 2026-12-12 20:20 +08:00：`resolveProposal` 開頭先檢查 `canEdit`，丟棄和保留在不能修改時都不動提議、不寫檔，測試 `testAProposalStaysUntouchedWhileNothingCanBeEdited`，驗證步驟在 `docs/verification/PR173.md`，#173］
- **成員頁「修改會直接儲存」的說明在只在記憶體時不準確**（原本是「#160 說明列出的其他未處理項」底下的一點，拆出來單獨認領）［新增 Claude 2026-12-12 20:29 +08:00］
  - ［認領 Claude 2026-12-12 20:29 +08:00］
  - ［解決 Claude 2026-12-12 20:30 +08:00：說明改成跟著存檔狀態，三種狀態各一句（正常維持原句；只在記憶體、存檔不能用用同意的文字），測試 `testTheMemberPageSaysWhereAChangeGoesForEachStorageStatus`，驗證步驟在 `docs/verification/PR174.md`，#174］
- **P3 附件提示（macOS 工位）**（由 #160 跨平台項目拆出）。macOS 工位向 Codex 顯示可附 PDF，但匯入器拒收。核對介面提示、選檔與實際收件類型，保留已自訂的人物卡。［新增 Codex 2026-12-12 22:16 +08:00］
  - ［認領 Codex 2026-12-12 22:16 +08:00］
  - ［解決 Codex 2026-12-12 22:51 +08:00：2026-12-12 22:39 +08:00 Codex 依擁有者決定調整範圍，補齊 macOS 工位及圓桌的 Codex PDF 讀取能力，保留可附 PDF 的提示。其他執行器不變。`4b2f934` 讓工位與圓桌將本輪 PDF 傳給 Codex。Mac 逐頁附上影像及可擷取的文字，損壞、鎖定或超限時整輪回報錯誤。原始附件沿用加密存檔。］
  - ［驗證 Codex 2026-12-12 22:51 +08:00：macOS 在 `4b2f934` 的 Swift 全套共 807 項，790 通過、17 跳過、0 失敗。反向測試抓到舊過濾行為，還原後通過。真實 Codex 讀對合成 PDF 的代碼和圖表，OBS 本機錄影 5.205 秒並還原設定。見 `docs/verification/CodexPDF.md`。］
  - ［驗證 Codex 2026-12-12 22:59 +08:00：#175 複審修正 `b7cdafa`，以可替換的檔案操作驗證建立、讀取、第二頁寫入及清理失敗。Mac 全套 808 項，791 通過、17 跳過、0 失敗。真實 Codex 再次讀對兩頁合成 PDF，OBS 本機錄影 5.141 秒並還原設定。］
- **#175 Codex PDF 頁圖的實際內容未填滿畫布**（Claude 複審）。以 A4、旋轉、大頁及偏移裁切框檢查 JPEG 內的內容範圍。［新增 Codex 2026-12-13 03:33 +08:00］
  - ［認領 Codex 2026-12-13 03:33 +08:00］
  - ［解決 Codex 2026-12-13 03:37 +08:00：#175 `289c830` 將等比縮放套用到繪圖座標，依原始裁切框旋轉並裁切。解碼 JPEG 後驗證實際內容與方向。］
  - ［驗證 Codex 2026-12-13 03:37 +08:00：macOS 在 `289c830` 的 A4 黑色範圍從 596 × 842 變為 1272 × 1800。四項像素測試涵蓋七組頁面。全套 812 項，795 通過、17 跳過、0 失敗，跳過名單與 #174、`b7cdafa` 相同。AI Room 控制 OBS 本機錄影 5.184 秒，設定還原。未重跑真實模型。］
- **macOS GLM（ZCode）圖片和 PDF 輸入**（從 ZCode 的「只收文字」拆出）［新增 Codex 2026-12-12 22:51 +08:00］
  - 擁有者同意接續處理 GLM，DeepSeek 暫緩。先確認 ZCode 的附件介面和模型收到的內容，再驗證工位與圓桌。只看到外掛不能算通過。
  - ［認領 Codex 2026-12-13 09:11 +08:00］
  - ［解決 Codex 2026-12-13 09:29 +08:00：`4e2be7f` 讓 macOS 工位與圓桌傳送本輪圖片和原始 PDF，送出前檢查檔案並核對 ZCode 收件紀錄。分段處理多圖回傳，避免超過一般訊息上限。真實模型辨識另列於「沒測到的路徑」。］
  - ［驗證 Codex 2026-12-13 09:29 +08:00：Mac 在 `4e2be7f` 的全套 824 項，807 通過、17 跳過、0 失敗。與 #175 比對未增加跳過。工位和圓桌採模擬執行器，另以 Swift 直連斷網的 ZCode 4.2.0 核對合成 PNG 與兩頁 PDF 的 SHA-256。八圖回傳重播通過。AI Room 控制 OBS 本機錄影 5.250 秒，已還原設定。］
- **ZCode 續談時可能誤報「無法確認 ZCode 收到附件」**（來源：#176 審查）［新增 Claude 2026-12-13 09:39 +08:00］
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `ZCode.runTurn` 送出後每 0.9 秒讀一次 `session/messages`。續談時如果 ZCode 還沒記下這次的使用者訊息，`turnResult` 會把上一輪已完成的回覆當成 done；有附件時 `ZCodeTurnInput.verifyReceipt(completed: true)` 在最後一則使用者訊息找不到這輪的檔案，就報錯。沒附件時同一個空檔會把上一輪的回覆當答案，這是 #176 之前就有的。
  - ［認領 Codex 2026-12-13 09:55 +08:00］
  - ［解決 Codex 2026-12-13 10:04 +08:00：`bb75bdf` 在續談送出前記下既有使用者訊息。收到新訊息後才顯示文字、判斷完成及核對本輪附件。缺少可辨識的歷史時，送出前停止。］
  - ［驗證 Codex 2026-12-13 10:04 +08:00：Mac 在 `bb75bdf` 依 `docs/verification/ZCodeResume.md` 離線驗證。讓 ZCode 模擬程序先回兩次舊紀錄，重現舊答案與新 PDF 誤報，修正後兩例都只送出一次。全套 833 項，816 通過、17 跳過、0 失敗，跳過名單與 #176 相同。AI Room 控制 OBS 本機錄影 5.184 秒，設定已還原。退出時回報 -128，另確認程序及測試連接埠皆已關閉。］
- **ZCode 收件核對沒有路徑時改用檔名，可能對到舊的那一輪**（來源：#176 審查）［新增 Claude 2026-12-13 09:39 +08:00］
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `verifyReceipt` 先比 `metadata.originalUrl`，沒有才比 `filename` 和暫存檔的檔名。如果暫存檔的檔名不是每輪唯一，可能拿到別輪的紀錄，誤判收到或誤報讀取失敗。
  - ［認領 Codex 2026-12-13 09:55 +08:00］
  - ［解決 Codex 2026-12-13 10:04 +08:00：`bb75bdf` 將附件核對限制在新使用者訊息之後的本輪紀錄，保留原路徑優先及無路徑時的檔名比對。］
  - ［驗證 Codex 2026-12-13 10:04 +08:00：Mac 在 `bb75bdf` 依 `docs/verification/ZCodeResume.md` 離線驗證。兩輪使用相同檔名且都沒有原路徑，前次失敗不再拒絕本輪成功的 PDF，前次成功也不再掩蓋本輪讀取失敗。兩個案例舊版皆失敗，修正後皆通過。九項續談測試全過。］
- **ZCode 回傳的圖片網址斜線被跳脫時，會報「單筆訊息過大」**（來源：#176 審查）［新增 Claude 2026-12-13 09:39 +08:00］
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `ZCodeReplyLine` 只認 `"url":"data:image/` 這種寫法。如果回傳寫成 `data:image\/png`（JSON 允許跳脫斜線），圖片資料不會被略過，多圖時超過 16 MiB 就結束這一輪。作者用 ZCode 4.2.0 重播實際回應沒有這個問題。
  - ［認領 Codex 2026-12-13 14:19 +08:00］
  - ［解決 Codex 2026-12-13 14:24 +08:00：`d40d0db` 讓 `ZCodeReplyLine` 同時辨識一般和經 JSON 跳脫的斜線，分段落在斜線前後都能略過重複圖片。保留原有四種格式、一般訊息 16 MiB 和單張網址 20 MiB 的限制。］
  - ［驗證 Codex 2026-12-13 14:24 +08:00：Mac 在 `d40d0db` 依 `docs/verification/ZCodeImageEscape.md` 離線驗證。只替換八個圖片分隔斜線便在舊版重現過大錯誤，修正後兩份輸出逐位元組一致，八個摘要與文字均保留。全套 849 項，832 通過、17 跳過、0 失敗。與 #182 比對，原有 845 項結果相同。AI Room 控制 OBS 本機錄影 5.184 秒，設定已還原。退出時回報 -128，另確認程序及測試連接埠皆已關閉。］
  - ［驗證 Codex 2026-12-13 14:44 +08:00：Mac 在整合 #183 的 `5573048` 重跑全套 849 項，832 通過、17 跳過、0 失敗。與 #183 的 GitHub 測試逐項比對，既有 845 項結果一致，新增 4 項都通過。AI Room 控制 OBS 本機錄影 5.184 秒，原設定與場景已還原。退出時回報 -128，另確認程序及測試連接埠皆已關閉。］
- **`ZCode.runTurn` 裡續談和新對話的差別用兩個 `if boundary` 分支寫在一起**（來源：#178 審查，SOLID 的 O）［新增 Claude 2026-12-13 10:16 +08:00］
  - 審查時發現，擁有者要求順手拆開。屬於重構，行為不變。
  - ［認領 Claude 2026-12-13 10:16 +08:00］
  - ［解決 Claude 2026-12-13 10:16 +08:00：`b911246` 新增 `ZCodeTurnScope`（`fresh`、`resumed` 兩個 case），送出前要不要先讀歷史、哪一段算這一輪、完成後要不要再讀一次都由它決定，`runTurn` 不再分支；另加 `ZCodeTurnScopeTests` 五項。疊在 #178 上。］
  - ［驗證 Claude 2026-12-13 10:21 +08:00：GitHub Actions（macos-26）在 `7fa9984`（含 `b911246`）跑全套 838 項，821 通過、17 跳過、0 失敗；新增的 `ZCodeTurnScopeTests` 五項、#178 的 `ZCodeResumeTests` 九項和 `ArchitectureBudgetTests` 都通過。沒有在 Mac 實機或真實 ZCode 上跑。］
- **DeepSeek 暫不開放圖片和 PDF，但工位的附件按鈕仍寫「圖片、PDF」**（由雜項「P3 附件提示」拆出，Mac 這半）［新增 Claude 2026-12-13 10:53 +08:00］
  - 原因：擁有者說 DeepSeek 目前讀圖片和 PDF 的能力不足，先不讓使用者丟給它，等模型能力跟上再開放。
  - 工位的選檔和拖曳都經過 `AttachmentImporter.addToMessage`，DeepSeek 的圖片和 PDF 在加入時就被擋下並說明原因（草稿加好附件後才把成員換成 DeepSeek 是另一回事，見 Mac 端「P2 工位草稿換到不支援該附件的執行器」）。要改的是提示：附件按鈕的說明對 DeepSeek 也寫「附上圖片、PDF 或文字檔」，擋下時的說明叫人「交給 Claude 或 Gemini」，漏了已經能收檔的 Codex 和 GLM。
  - ［認領 Claude 2026-12-13 10:53 +08:00］
  - ［解決 Claude 2026-12-13 10:53 +08:00：附件按鈕的說明改由 `ChatView.attachHelp` 依程式決定，DeepSeek 只寫「附上文字檔」；擋下時的說明改成「交給 Claude、Codex、Gemini 或 GLM」。擋下的行為原本就有，沒改，補測試 `testDeepSeekTakesTextFilesButNeitherAPictureNorAPDF`、`AttachHintTests` 兩項，`a3f2611`，#179。］
- **檔案類型不支援時的說明，對 DeepSeek 也寫「可附圖片、PDF 或文字檔」**（來源：#179 審查）［新增 Claude 2026-12-13 11:05 +08:00］
  - 工位選了不支援的檔案（例如二進位檔），`AttachmentError.unsupported` 的說明固定寫「可附圖片、PDF 或文字檔」，不管成員收不收檔。DeepSeek 暫不開放圖片和 PDF，這句對它不實。#179 之前就有。
  - ［認領 Claude 2026-12-13 11:05 +08:00］
  - ［解決 Claude 2026-12-13 11:06 +08:00：新增 `AttachmentError.unsupportedTextOnly`，工位加入附件時不收檔的程式改說「這位成員只收文字檔」，收檔的維持原句；圓桌選檔不分成員，照舊。測試 `testAnUnreadableFileTellsEachMemberOnlyWhatItCanTake`，`8685ff4`，#179。］
- **圓桌附了圖片或 PDF 時，DeepSeek 拿不到也不知道有附件**（來源：DeepSeek 附件提示那條）［新增 Claude 2026-12-13 10:53 +08:00］
  - 讀程式看到的，沒實測：`RoundtableEngine` 只把圖片和 PDF 給 `acceptsFiles` 的成員，DeepSeek 拿到空的，題目裡也沒說有附件被略過，畫面上也沒提示。它可能照沒看到附件的情況作答。
  - 要不要在題目裡告訴 DeepSeek「有附件你看不到」、或在畫面上標示，等擁有者決定。
  - 擁有者決定：要告訴 DeepSeek（2026-12-13）。
  - ［認領 Claude 2026-12-13 12:03 +08:00］
  - ［解決 Claude 2026-12-13 12:03 +08:00：獨立準備時，不收檔的成員在題目最後多一段，列出附件檔名，說明它讀不到所以沒交給它，請它在回覆開頭說明沒看到附件、需要附件才能判斷的地方直接說無法判斷。收檔的成員照舊。只改獨立準備這一步，後面的互評、整理本來就不給任何人檔案，沒動。測試 `testPreparationNamesTheFilesATextOnlyMemberCannotSee`、`testRoundtableTellsOnlyTheTextOnlyMemberAboutTheFilesItCannotSee`，`29bab8b`，#180。］
- **圓桌選超過八份時，「太多」的提示可能被蓋掉**（來源：#166）
  - `pickMaterial` 把「太多」附在問題清單最後，畫面只顯示第一個問題；前面有檔案讀取失敗時就看不到。
  - 擁有者決定：每個問題各列一行（2026-12-13）。
  - ［認領 Claude 2026-12-13 12:42 +08:00］
  - ［解決 Claude 2026-12-13 12:42 +08:00：新建議題畫面把這次選檔的所有問題各列一行，不再只顯示第一個，也拿掉三行的上限，「太多」一定看得到。測試 `testAPickShowsEveryProblemIncludingTooMany`，`15dd793`，#181。］
- **新建圓桌議題的錯誤說明拿掉行數上限後，表單可能被撐高**（來源：#181 審查）［新增 Claude 2026-12-13 13:06 +08:00］
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #181 拿掉 `lineLimit(3)`，改成 `fixedSize(horizontal: false, vertical: true)`。選檔的問題最多 9 行（一次最多讀 8 份，再加一行「太多」），但同一個位置也會顯示「開始準備」失敗時的 `store.statusMessage`（存檔失敗加上沒清掉的附件檔名），長度沒有上限。表單沒有捲動，視窗或螢幕較矮時，底下的「開始準備」「取消」可能被推出畫面。
  - 擁有者決定：疊在 #181 上修，上限改成 9 行（2026-12-13）。
  - ［認領 Claude 2026-12-13 13:17 +08:00］
  - ［解決 Claude 2026-12-13 13:17 +08:00：錯誤說明上限改成 9 行，剛好放得下一次選檔最多的問題（八份讀不到加「太多」）；「開始準備」失敗時的存檔錯誤太長就截斷，滑鼠停上去看全文，底下的按鈕不會被推出畫面。檔名很長、一行折成兩行時，最後幾行仍可能被截，同樣停上去看全文。測試 `testAPickShowsEveryProblemIncludingTooMany`，`5bb2a82`，#181。］
- **圓桌選檔時存檔突然不能用，選的檔案被靜默丟掉**（來源：#166）
  - `RoundtableStore.pickMaterial` 在 `canOpenTopic` 為 false 時回傳空結果，畫面沒有任何提示。
  - 擁有者決定：照計畫顯示「現在不能附加檔案：存檔無法使用或圓桌正在進行，這次選的檔案沒有加入。」（2026-12-13）。
  - ［認領 Claude 2026-12-13 13:23 +08:00］
  - ［解決 Claude 2026-12-13 13:23 +08:00：選檔回來時如果存檔不能用或有圓桌正在準備，新建議題畫面顯示「現在不能附加檔案：存檔無法使用或圓桌正在進行，這次選的檔案沒有加入。」；沒選任何檔案時不顯示。檔案照舊不加入。測試 `testPickerCannotImportWhileSavingIsSuspended`、`testStopAllCancelsEachIndependentPreparation`，`ffb6225`，#182。］
- **`AttachmentImporter.importMaterial` 沒有正式呼叫者**（來源：#166）
  - 圓桌改走 `pickMaterial` 後只剩測試在用，可以之後移掉。
  - ［認領 Claude 2026-12-13 14:17 +08:00］
  - ［解決 Claude 2026-12-13 14:18 +08:00：重構，移掉 `importMaterial`；只用到它的兩個測試改用 `pickMaterial`（`testRoundtableMaterialTakesTheFirstFilesUpToTheLimit`、`testPickedFilesAreReadThroughTheFileAccessItIsGiven`）。App 行為不變。`1f48dd7`，#183。］
- **ZCode 回傳的圖片網址寫成 `"url": "`（冒號後有空格）或用 `\u002F` 表示斜線時，圖片資料不會被略過**（來源：#184 審查）［新增 Claude 2026-12-13 14:52 +08:00］
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `ZCodeReplyLine` 只認 `"url":"` 中間沒有空格的寫法，斜線只認 `/` 和 `\/`（#184 起）。其他 JSON 允許的寫法不會被略過，多張圖時仍可能超過 16 MiB，這一輪就報「單筆訊息過大」。ZCode 目前的回傳沒有這樣寫。#176 以來就有，不是 #184 引入的。
  - 補充（Claude 2026-12-13 15:09 +08:00）：擁有者決定交給 GPT 修，以下是接手需要的細節。
    - 程式位置：`macos/Sources/AIROOMCore/ZCodeReplyLine.swift`。第 7–8 行把前綴寫死成位元組 `"url":"data:image`，第 11–13 行只列 `/` 和 `\/` 兩種斜線，第 27–28 行用 `json.range(of:)` 加 `starts(with:)` 逐位元組比對；第 14 行的 `overlap` 也是照這個固定長度算的。
    - 會觸發的寫法（都是合法 JSON，解出來的值一樣）：冒號前後有空白，例如 `"url": "`、`"url" :"`，空白可能是空格、tab、`\n`、`\r`；斜線寫成 `\u002F` 或 `\u002f`；值裡其他字元用 `\uXXXX` 表示，例如 `data` 寫成 `\u0064ata`；鍵名本身被跳脫，例如 `"\u0075rl"`。最後兩種更少見，修的時候可以一起處理或明確不處理。
    - 會怎樣出錯：比對不到前綴，圖片的 base64 整段留在 `json` 裡。單張圖不超過 16 MiB 時只是多佔記憶體；多張圖累積超過第 48 行的 16 MiB，就丟 `tooLarge`，這一輪顯示「ZCode 回傳的單筆訊息過大，請改用新話題或分批附檔。」，是誤報。這時單張 20 MiB 的上限也沒有作用。
    - 建議修法：不要用固定位元組前綴，改成跨分段保存狀態的小型掃描器。認出字串外的 `"url"` 鍵（含跳脫的鍵名），略過冒號前後的 JSON 空白，遇到開頭引號後，邊解跳脫（`\/`、`\uXXXX`）邊比對 `data:image/<png|jpeg|gif|webp>;base64,`。比對成功就和現在一樣：保留空字串和結尾引號，略過到下一個沒被跳脫的引號，單張 20 MiB、整行 16 MiB 的上限不變。狀態要跨 `append` 保存，不要再靠 `overlap` 重掃，因為空白長度沒有上限，`\uXXXX` 也會讓前綴變長。也要繼續確保字串值裡出現的 `\"url\":\"data:image...` 不會被當成鍵。
    - 要加的測試（放在 `ZCodeReplyLineTests.swift`，沿用逐位元組切開、每個切點都驗的寫法）：
      - 冒號前後分別有空格、tab、換行時，四種格式都會被略過，其他欄位和文字不變。
      - `\u002F` 和 `\u002f` 斜線，以及和 `\/` 混用時都會被略過。
      - 八張圖用上述每種寫法都不會超過 16 MiB，結果和一般寫法一樣是八個空 `url`。
      - 上述每種寫法下，單張超過 20 MiB 仍會報錯。
      - 不該動的照舊保留：`"url": "https:\u002F\u002F..."`、`data:image\u002Fsvg+xml`、`data:application\u002Fpdf`，以及字串值裡的 `\"url\": \"data:image\u002Fpng...`。
      - 現有的 `testEscapedSlashesPreserveTextAndFileMetadataAtEverySplit` 等測試全部要繼續通過。
  - ［認領 Codex 2026-12-13 15:23 +08:00］
  - ［解決 Codex 2026-12-13 15:31 +08:00：#184 的 `9139643` 以跨段狀態辨識圖片網址，接受冒號兩側空白和換行、跳脫鍵名與標頭、大小寫不同的斜線 Unicode 編碼。保留文字及其他網址，依傳輸位元組限制單張 20 MiB，保留的 JSON 仍限 16 MiB。］
  - ［驗證 Codex 2026-12-13 15:31 +08:00：Mac 在 `9139643` 依 `docs/verification/ZCodeImageEscape.md` 離線驗證。16 項讀取測試在 #183 有 10 項失敗，在 `8c83f96` 有 7 項失敗，套回修正後全過。八圖重播保留文字與八份摘要。全套 857 項，840 通過、17 跳過、0 失敗，原 849 項結果不變。AI Room 控制 OBS 本機錄影 5.184 秒，原設定和場景還原。退出回報 -128，另查程序及測試連接埠均已關閉。］
  - 更正補註（Claude 2026-12-13 16:21 +08:00）：上面「會觸發的寫法」和「要加的測試」裡的 `\u002F`、`\u002f`、`\u0064ata`、`"\u0075rl"` 在 `8c83f96` 寫入時被誤轉成一般字元，看起來像 `/`、`data`、`"url"`，已照原意改回。修復本身照原意處理了這些寫法。
  - 複審補測（Claude 2026-12-13 16:21 +08:00）：TODO 列的「不該動的照舊保留」原本只測 `/` 和 `\/` 寫法，補上 `\u002F`、`\u002f` 版本的 HTTPS、SVG、PDF 和字串值裡的假 url，測試 `testUnicodeEscapedSlashesInOtherURLsStayIntact`。
  - ［驗證 Claude 2026-12-13 16:27 +08:00：GitHub CI 在 `11adc5c`（含 `9139643` 修復和 `3f685a1` 補測）跑全套 858 項，841 通過、17 跳過、0 失敗；`testUnicodeEscapedSlashesInOtherURLsStayIntact` 通過。］
- **ZCode 回傳某一行停在 `"url"` 鍵或冒號之後就換行時，會和下一行接成同一則**（來源：#184 複審）［新增 Claude 2026-12-13 16:21 +08:00］
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `9139643` 為了支援冒號前後的換行，`ZCodeReplyLine` 在 `"url"` 鍵之後、還沒讀到值就遇到行尾時，會把換行當成空白，等下一行再一起交出（`continues`）。如果 ZCode 送出一行壞掉的 JSON 剛好停在這裡，下一行完整的回覆會被接在後面，整段解析失敗，那則回覆（可能是某個請求的結果）就收不到，只能等逾時。以前壞掉的那行只會自己解析失敗，不影響下一行。ZCode 目前一行送一則完整 JSON，實際上應該碰不到。
  - ［認領 Codex 2026-12-13 16:37 +08:00］
  - ［解決 Codex 2026-12-13 16:44 +08:00：`aa34235` 在等待 url 欄位的冒號或值時記下實際換行位置。新行能獨立解析為完整物件時，捨棄殘缺前段，保留下一筆回覆。合法換行及巢狀物件仍可讀取。］
  - ［驗證 Codex 2026-12-13 16:44 +08:00：Mac 在 `aa34235` 依 `docs/verification/ZCodeReplyBoundary.md` 用模擬程序重現原請求逾時，修正後直接收到回覆。獨立目錄同組 31 項測試在 #184 有 6 項失敗，套回修正後全過。全套 866 項，849 通過、17 跳過、0 失敗，原有 858 項結果不變。AI Room 控制 OBS 本機錄影 5.205 秒，原設定與場景已還原。退出時回報 -128，另查確認程序及測試連接埠已關閉。］
- **P2 工位草稿換到不支援該附件的執行器**［新增 Codex 2026-12-12 22:51 +08:00］
  - 原先已加入的圖片或 PDF 在更換為純文字執行器後，送出時可能只留下附件紀錄。靜態審查推論，尚未實機驗證。需要區分本輪草稿與歷史訊息，避免使用者誤以為檔案已送達。
  - 補註（Claude 2026-12-13 10:53 +08:00）：Mac 上現在只剩 DeepSeek 不收檔（擁有者暫不開放）。讀程式看到是 `DeskEngine` 在 `!program.acceptsFiles` 時直接清掉圖片和 PDF（約 175 行），沒有提示，畫面上的附件紀錄還在。
  - ［認領 Codex 2026-12-13 17:47 +08:00］
  - ［解決 Codex 2026-12-13 17:55 +08:00：`c95a564` 在工位送出前依成員當下的程式檢查本輪附件。遇到不支援的圖片或 PDF 會提示並保留整則草稿，不建立對話紀錄。歷史附件不阻擋純文字續談。］
  - ［驗證 Codex 2026-12-13 17:55 +08:00：Mac 在 `c95a564` 依 `docs/verification/DeskDraftAttachments.md` 以模擬 CLI 驗證。獨立目錄只還原程式時兩例失敗，套回後工位 6 項全過。全套 852 通過、17 跳過、0 失敗，既有 866 項結果不變。OBS 本機錄影 5.184 秒，原設定與場景已還原。退出回報 -128，另查確認程序與測試連接埠均已關閉。］
- **P2 工位讀不到本輪文字檔時仍會送出並留下附件紀錄**［新增 Codex 2026-12-13 17:55 +08:00］
  - Mac 在 `f0d0863` 和 `c95a564` 用合成草稿和模擬 CLI 重現。草稿有 `missing.txt` 的紀錄，封存區沒有檔案，`DeskEngine.submit` 的 `try?` 和 `compactMap` 略過讀取錯誤。訊息照常送出，模型沒收到內容，對話仍列出該檔。應提示讀取失敗並保留整則草稿供重試。
  - ［認領 Codex 2026-12-13 19:21 +08:00］
  - ［解決 Codex 2026-12-13 19:24 +08:00：`aa10879` 工位逐份載入本輪文字檔。讀取失敗會提示檔名，保留草稿和附件，不新增訊息或呼叫 CLI。］
  - ［驗證 Codex 2026-12-13 19:24 +08:00：Mac 在 `aa10879` 依 `docs/verification/DeskMissingText.md` 重現單檔遺失、混合草稿缺檔並驗證移除後重送。修正前 2 項失敗，修正後相關 106 項全過。全套 854 通過、17 跳過、0 失敗，既有結果不變。OBS 本機錄影 5.184 秒，退出回報 -128，已核對原設定還原且無殘留程序或監聽。］
- **P2 工位文字附件用完字數後會無聲略過後續整份檔案**［新增 Codex 2026-12-13 17:55 +08:00］
  - Mac 在 `f0d0863` 和 `c95a564` 以 20,000 字的第一份文字檔加上一份短文字檔實測。`AttachmentPolicy.inline` 在剩餘字數不超過 200 時直接略過後續檔案。模擬 CLI 只收到第一份，對話列出兩份。需讓使用者知道哪份沒送到，並能調整後再送。
  - ［認領 Codex 2026-12-13 19:25 +08:00］
  - ［解決 Codex 2026-12-13 19:29 +08:00：`c5bc16a` 採用方案 A。若會略過整份文字檔，工位列出所有受影響的檔名並保留整則草稿。單檔截斷提示、圓桌和生圖的行為不變。］
  - ［驗證 Codex 2026-12-13 19:29 +08:00：Mac 在 `c5bc16a` 依 `docs/verification/DeskTextBudget.md` 用合成文字檔驗證多檔、剩餘 200 與 201 字、單檔截斷及移除後重送。修正前 4 項有 2 項失敗，修正後相關 110 項全過。全套 858 通過、17 跳過、0 失敗，原 871 項結果不變。OBS 本機錄影 5.184 秒，退出回報 -128，確認原設定已還原且無程序或監聽殘留。］
- **記憶提議等 CLI 回來後寫入，沒有再檢查能不能改**（來源：#173 審查時看到）［新增 Claude 2026-12-12 20:22 +08:00］（issue #222）
  - `MemberLifeEngine.proposeMemories` 開始時有檢查 `canEdit`，但 CLI 跑完、把提議寫進 `memoryProposals` 並 `persist()` 之前沒有再檢查。跑的期間存檔變成不能用，提議仍會寫進記憶體並嘗試存檔。
  - 程式碼推論，沒有重現。修的時候補測試：跑到一半把存檔改成不能用，確認提議沒寫入、沒存檔，並看要不要提示。
  - ［解決 rulanup 2026-12-13 22:40 +08:00：CLI 回來後、把提議寫進 `memoryProposals` 之前再檢查 `canEdit`。完全不能改（`storage == .unavailable`）時不寫入、不存檔，並提示「記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。」；只在記憶體（`.memoryOnly`）時仍照原樣接收提議。測試 `testAProposalIsNotWrittenWhenSavingIsSuspendedWhileTheMemberAnswers`、`testLosingTheEditRightSavesNothingAndShowsNoSuccessNotice`、`testAProposalArrivingWhileOnlyMemoryIsAvailableStaysForReview`。PR #246，commit `e6966e1`。issue #222。］
  - ［驗證 rulanup 2026-12-13 23:18 +08:00：GitHub CI 在 macos-26 跑全套 894 項，17 項跳過、0 失敗，三個測試都通過。驗證步驟與反向補丁在 `docs/verification/MemoryProposal.md`；套回補丁還原成修正前的行為後，相關檢查失敗。PR #246。］
  - ［驗證 Codex 2026-12-13 23:59 +08:00：PR #246 審核通過。`b5b4ca6` 三項文件意見已修正。GitHub CI 合併預覽 `ae901f8` 含 main `61d49b9`，901 項中 884 通過、17 既有跳過、0 失敗，原 898 項結果逐一相同。與前次 Mac 實測相同的程式碼及測試，反向套用後兩個案例失敗，撤銷後六項全過。未發現新增的 SOLID 問題。］
- **工位字數攔截點名的可能是小檔，照提示縮短它沒用**（來源：`codex/fix-desk-text-budget` 審查）［新增 Claude 2026-12-13 19:39 +08:00］
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `c5bc16a` 沿用 `AttachmentPolicy.inline` 的規則：剩餘字數不超過 200 時，後面的檔案不管多小都整份略過。例如第一份 19,850 字、第二份只有 50 字，剩 150 字其實放得下，第二份仍會被攔下，提示點名的是第二份，並請使用者「縮短或移除部分文字檔」。使用者照字面去縮短那份小檔不會有用，要縮短的是前面的大檔。可以考慮在提示裡說明是前面的檔案用掉了額度，或讓放得下的小檔照送；要不要改由擁有者決定。200 字的門檻是原本就有的，不是這次引入的。
  - ［認領 Codex 2026-12-13 20:19 +08:00］
  - ［解決 Codex 2026-12-13 20:23 +08:00：`dac42f0` 工位剩餘 1 至 200 字時可繼續附上完整放得下的文字檔。確實放不下時保留草稿，提示縮短前面的文字檔。圓桌與生圖的共用介面維持原規則。］
  - ［驗證 Codex 2026-12-13 20:23 +08:00：Mac 在 `dac42f0` 依 `docs/verification/DeskSmallText.md` 以模擬 CLI 重現 19,850 加 50 字、剛好用完 200 字及超出 1 字的情況。三項新測試修正前都失敗，修正後相關 113 項全過。全套 861 通過、17 跳過、0 失敗。OBS 本機錄影 5.184 秒，退出回報 -128，確認原設定已還原且程序和測試監聽都已結束。］
- **b. 開 App 解密失敗後，工作資料夾可能沒建**（來源：#160 累積檢查）（issue #191）
  - 這時 `prepareWorkspace` 沒跑；取消還原進入「只在記憶體」後，「提議記憶」會跑 CLI。資料夾不在應該只會報錯（推論，沒測）。
  - ［認領 Codex 2026-12-13 20:38 +08:00］
  - ［解決 Codex 2026-12-13 20:52 +08:00：`a247bb6` 取消未驗證還原或確認後失敗，進入只在記憶體時先準備預設工作資料夾。等待確認時仍不建立，原資料不寫回。］
  - ［驗證 Codex 2026-12-13 20:52 +08:00：Mac 在 `a247bb6` 依 `docs/verification/MacStartupStorageSettings.md` 驗證。兩條還原路徑原先都報 invalidWorkspace，修正後目錄檢查通過，原始資料與副本保留。全套 861 通過，OBS 錄影 5.184 秒。17 項跳過、0 失敗。］
  - ［驗證 Claude 2026-12-13 21:18 +08:00：Mac 在 `eda463b` 審查 `a247bb6`。依 `docs/verification/MacStartupStorageSettings.md` 套反向補丁，本項兩個還原路徑測試失敗，套回後通過。整套 866 通過、17 跳過、0 失敗，與 main `636bdc0` 的 861 項逐項結果相同、沒有測試消失；CI 通過。只驗到工作目錄檢查，沒有實機跑 CLI。審核通過。］
- **d. 有些寫檔功能只靠畫面擋**（來源：#160，PR 說明也有列）（issue #192）
  - `WorkbenchModel` 的 `storeMemberImage`、`backup`、`exportPortable`、`deleteBackup` 本身沒有 storage guard。
  - 「刪除備份」任何狀態都能按。
  - ［認領 Codex 2026-12-13 20:38 +08:00］
  - ［解決 Codex 2026-12-13 20:52 +08:00：`bdca547` 頭像匯入、手動備份、匯出及刪除備份都在方法內檢查可儲存狀態，設定頁的刪除按鈕及確認動作一併限制。］
  - ［驗證 Codex 2026-12-13 20:52 +08:00：Mac 在 `bdca547` 依 `docs/verification/MacStartupStorageSettings.md` 驗證。用合成檔案重現未載入即寫檔及誤刪安全副本。驗證等待還原、取消、成功載入後的行為，預覽與還原仍可用。全套 863 通過，OBS 錄影 5.250 秒。17 項跳過、0 失敗。］
  - ［驗證 Claude 2026-12-13 21:18 +08:00：Mac 在 `eda463b` 審查 `bdca547`。反向補丁下本項兩個測試失敗，套回後通過；確認匯出原本就從磁碟讀存檔，擋下後沒有少掉救資料的路徑，成員頁的頭像按鈕原本就在同樣條件下停用，模型層的檢查和畫面一致。整套 866 通過、17 跳過、0 失敗，與 main `636bdc0` 的 861 項逐項結果相同、沒有測試消失；CI 通過。審核通過。］
- **App→core 搬移 1–5 項和 7b BackupCenter**（來源：交接文件 HANDOFF_MAC.md）（issue #215）
  - 7b 要收攏散在 `ArchiveState`、`WorkbenchModel`、`ArchiveStore`、各畫面的 storageAvailable／memoryOnly 規則。
  - 五階段的驗證紀錄與整合後待複驗範圍見 [App → core 驗收文件](docs/verification/AppCore215.md)。
  - ［解決 Codex 2026-12-14 01:37 +08:00：依序將工作站判斷、OBS 快照、草稿、備份與還原移至核心。保留既有三態與結束提醒，收斂 WorkbenchModel 到 46 個函式、28 個屬性、3 個發布屬性（`3f6717f`）］
  - ［驗證 Codex 2026-12-14 01:37 +08:00：Mac 在 `3f6717f` 完整測試 900 通過、17 原有跳過、0 失敗，基線 909 筆逐項相同。五段各跑全套與 OBS 本機錄影，還原確認、取消、失敗重試、草稿及商議中提醒過濾均通過。］
  - ［驗證 Claude 2026-12-14 10:43 +08:00：靜態審查加 CI，沒有在 Mac 實機操作。CI 在 `d0bd77f` 跑完整測試 951 項，934 通過、17 跳過、0 失敗，比 main `78de38e` 的 943 項多出的 8 項正好是這次新增的案例，沒有測試消失。逐段對照搬移前後：全部中止的順序和指揮室收尾、還原條件、提醒過濾、草稿 800 毫秒延後儲存與 30,000 字上限、等待確認時凍結安全備份、採用存檔的重載順序、取消與確認後失敗進入只在記憶體，和原本的 `WorkbenchModel`／`ArchiveStore` 寫法一致；OBS 畫面改讀一份完整快照。整合 #257 後的 Mac 複驗另開 #265。審核通過。］
- **將 macOS 啟動順序移至 core，保留解密失敗與停用背景工作的行為**（交接文件第 9 階段，接續 #215）［新增 Codex 2026-12-14 10:56 +08:00］（issue #267）
  - 由 `LaunchSequence` 控制載入後的順序和儲存條件，App 負責畫面、模型清單與 CLI 觀察。以可記錄步驟的替身覆蓋成功、解密失敗及停用背景工作的情境。
  - ［解決 Codex 2026-12-14 11:08 +08:00：`d1957b6` 將啟動順序與寫入條件移到核心，保留 App 的觀察、計時和帳號檢查。新增四個回歸案例，[驗收步驟](docs/verification/LaunchSequence.md)。］
  - ［驗證 Claude 2026-12-14 12:35 +08:00：靜態審查加 CI，沒有在 Mac 實機操作。CI 在 `db7919f` 跑完整測試 955 項，938 通過、17 跳過、0 失敗，比 main `c3ea17e` 的 951 項多出的 4 項就是新增的啟動案例，沒有測試消失。逐行對照 `c3ea17e` 的 `finishLoading`：接受存檔或先停寫再報錯、選房、中斷未完成工作、恢復指揮室、可寫才建工作區、載入工位、可寫才存檔、停用背景工作就結束、可寫才啟動計時器和開窗、模型清單、用量觀察（弱持有）、逐一檢查帳號、最後標記載入完成，順序和條件都相同。Mac 實機複驗另開 #269。審核通過。］
- **#160 說明列出的其他未處理項**（issue #193）
  - 黃色鎖頭在淺色模式對比不夠（沒實機看過）。
  - ［認領 Codex 2026-12-13 20:38 +08:00］
  - ［解決 Codex 2026-12-13 20:52 +08:00：`5606649` 記憶體模式鎖頭在淺色模式採用深琥珀色，深色模式保留原黃色。］
  - ［驗證 Codex 2026-12-13 20:52 +08:00：Mac 在 `5606649` 依 `docs/verification/MacStartupStorageSettings.md` 驗證。SwiftUI 解析兩組淺色配色，對比由 1.172、1.282 升至 5.423、5.935，深色不變。另有離屏算繪，未在正式版工具列目視。全套 864 通過，OBS 錄影 5.184 秒。17 項跳過、0 失敗。］
  - ［驗證 Claude 2026-12-13 21:18 +08:00：Mac 在 `eda463b` 審查 `5606649`。反向補丁下對比測試失敗，套回後通過。整套 866 通過、17 跳過、0 失敗，與 main `636bdc0` 的 861 項逐項結果相同、沒有測試消失；CI 通過。和 PR 說明一致，沒有量正式版半透明工具列。審核通過。］
- **設定頁在畫面裡直接讀檔判斷 ZCode 登入**（來源：#162）（issue #194）
  - `SettingsView` 在 body 裡呼叫 `ZCode.hasUnreadableSignIn()`，只有 ZCode「需要登入」時才讀，每次重繪讀約 4 KB；沒經過 model，路徑也不能注入。
  - 帳號檢查用 `NSHomeDirectory()`，說明文字用 `homeDirectoryForCurrentUser`，一般相同。
  - ［認領 Codex 2026-12-13 09:52 +08:00］
  - ［放棄認領 Codex 2026-12-13 09:55 +08:00：依擁有者指示先處理 #176 續談，本機保留登入提示草稿，未發布。］
  - ［認領 Codex 2026-12-13 20:38 +08:00］
  - ［解決 Codex 2026-12-13 20:52 +08:00：`7197bde` 背景帳號檢查使用同一個可注入的家目錄，明確區分未登入與無法讀取登入格式。設定與工作台顯示檢查結果，畫面不再直接讀檔。］
  - ［驗證 Codex 2026-12-13 20:52 +08:00：Mac 在 `7197bde` 依 `docs/verification/MacStartupStorageSettings.md` 驗證。以合成資料測試三種狀態和重新檢查，未使用真實 ZCode 帳號。全套 866 通過，OBS 錄影 5.184 秒。17 項跳過、0 失敗。］
  - ［驗證 Claude 2026-12-13 21:18 +08:00：Mac 在 `eda463b` 審查 `7197bde`。反向補丁下本項兩個測試失敗，套回後通過（補丁只把列舉比對改成同名字串，判斷沒放寬）；新增的狀態只用於顯示，沒有其他程式依它決定能不能執行。整套 866 通過、17 跳過、0 失敗，與 main `636bdc0` 的 861 項逐項結果相同、沒有測試消失；CI 通過。`CLIProcessRunner` 的錯誤訊息仍用預設家目錄判斷，不在本項範圍。審核通過。］

- **圓桌文字附件用完字數後可能略過後續整份檔案**［新增 Codex 2026-12-13 19:29 +08:00］（issue #218）
  - 在共用的 `AttachmentPreparation.prepare` 實測第一份 19,800 字、第二份 201 字時，內嵌文字沒有第二份。`RoundtableEngine.beginPreparation` 使用此結果，圓桌端尚未實測提示及實際收件。本次只讓工位在送出前攔下，圓桌需另評估。
  - ［解決 Codex 2026-12-13 21:51 +08:00：`6940aaf` 圓桌文字附件共用 20,000 字預算，每份都要完整納入。超限提示檔名並保留輸入，工位沿用原本的節錄規則。］
  - ［驗證 Codex 2026-12-13 21:51 +08:00：Mac 在 `6940aaf` 依 `docs/verification/RoundtableMaterials.md` 驗證。剩餘 200 字時可附 200 字、拒絕 201 字，剩 150 字可附 50 字，剩 0 字拒絕新內容。拒絕時未存議題也未啟動成員。］
  - ［驗證 Claude 2026-12-13 22:09 +08:00：Mac 在 `5369dd3` 審查。依 `docs/verification/RoundtableMaterials.md` 套反向補丁（只改程式與打包腳本，測試未動），`testTextRemainderRejectsMissingFileButSendsExactFitAndSmallFiles` 失敗，套回後通過；讀過 `.wholeFiles` 規則，每份要完整放得下，任一份放不下就整組停止，工位的 `.desk` 和原本行為相同。整套 874 通過、17 跳過、0 失敗，main `4bb25df` 的 866 項逐項結果相同、沒有測試消失；CI 通過。審核通過。］

- **刪除中斷後找回工作副本**。存檔完成到移入垃圾桶之間若異常結束，磁碟上的專案紀錄可能已移除，未驗收的副本還在 `flows/<專案 UUID>`。移動與寫回連續失敗時也有這個風險。#165 已測到連續失敗時會保留記憶體紀錄並提示副本位置，尚未模擬斷電。（issue #216）
  - 後續需記下尚未完成的刪除，重啟時提供復原。驗收時分別在移動前、移動後中斷，確認能找回未驗收內容，不重複移動，也不自動刪除未確認歸屬的資料夾。
  - ［解決 Codex 2026-12-14 01:25 +08:00：刪除前寫加密回執，於專案清單核對原目錄後提供明確復原（`1d2e3e8`）］
  - ［驗證 Codex 2026-12-14 01:25 +08:00：Mac 在 `1d2e3e8` 用隔離檔案重建移動前後中斷，放回後找回原副本、專案與房間，同名替代目錄和連結被拒，未重複移動。未實際斷電。］
  - ［驗證 Codex 2026-12-14 10:10 +08:00：Mac 在 `78c4ab9` 依 `docs/verification/InterruptedRecovery.md` 複驗。移動前、移動後兩案均通過，停用復原清單時兩案均失敗。用隔離目錄模擬，未實際斷電或操作系統垃圾桶。］
  - ［驗證 Claude 2026-12-14 10:16 +08:00：靜態審查加 CI，沒有在 Mac 實機操作。CI 在 `b7fd9da` 跑完整測試 943 項，926 通過、17 跳過、0 失敗。讀過 `ProjectDeletionJournal` 和 `ProjectFlowCoordinator.delete`：存檔前先寫加密回執，記下 `flows/<UUID>` 的裝置、inode 和建立時間；移入垃圾桶只用身分相符的目錄；復原要求身分相符，且沒有同 ID、同資料夾或同房間的專案，復原後專案設為暫停。`lstat` 加型別檢查，連結和同名替代目錄會被拒。`InterruptedRecovery_revert.patch` 可套用在這版。刪完才中斷時清單無法忽略，另記在雜項。審核通過。］
- **異常結束或清理也失敗時的復原**。若在搬入附件和替換議題存檔之間被強制終止，可能留下未引用的加密檔或 `.material-*` 暫存目錄。一般錯誤會撤回本次新增檔案，撤回失敗會顯示檔名。斷電、撤回失敗和暫存目錄無法移除尚未實測。（issue #221）
  - 後續驗收要在搬移前後及存檔替換後中斷，再重開比對存檔、附件和可攜式匯出。舊版遺留的檔案可能仍由備份引用，先確認歸屬再處理。
  - ［解決 Codex 2026-12-14 01:25 +08:00：用暫存目錄識別與硬連結核對交易歸屬，重開和匯出前撤回未提交附件（`1d2e3e8`）］
  - ［驗證 Codex 2026-12-14 01:25 +08:00：Mac 在 `1d2e3e8` 涵蓋安裝前後、原子替換後、撤回及清理失敗、舊檔保留與可攜匯出。全套 899 通過、17 原有跳過、0 失敗，OBS 本機錄影與還原通過。］
  - ［驗證 Codex 2026-12-14 10:10 +08:00：Mac 在 `78c4ab9` 依 `docs/verification/InterruptedRecovery.md` 複驗。五個附件案例通過，停用重開與匯出時的復原後五案均失敗。全套 926 通過、17 既有跳過、0 失敗。AI Room 控制 OBS 本機錄影 5.184 秒，字幕、影音與設定還原均通過。］
  - ［驗證 Claude 2026-12-14 10:16 +08:00：靜態審查加 CI，沒有在 Mac 實機操作。CI 在 `b7fd9da` 跑完整測試 943 項，926 通過、17 跳過、0 失敗。讀過 `MaterialTransaction`：暫存目錄放標記檔，記下自己的 inode 和這次的附件 ID；附件用 `link()` 硬連結裝入，不會覆蓋舊檔；存檔 `rename` 是提交點。開檔、存附件、可攜匯出前都在 `flock` 鎖內先復原：暫存存檔還在就只撤回 inode 相同的連結，已提交就只清暫存目錄；沒有標記檔的舊目錄和同名替代目錄保留不動。審核通過。］
- **圓桌準備議題時可能略過讀不到的文字檔**［新增 Codex 2026-12-13 19:24 +08:00］（issue #219）
  - 靜態檢查發現 `RoundtableEngine.beginPreparation` 使用的 `AttachmentPreparation.prepare` 仍用 `try?` 和 `compactMap` 略過文字檔讀取錯誤。需另驗證缺檔時是否仍讓成員開始準備。這輪僅修正工位。
  - ［解決 Codex 2026-12-13 21:51 +08:00：`6940aaf` 送出前核對選檔快照或已加密的文字檔，無法讀取時提示檔名並停止整組準備。］
  - ［驗證 Codex 2026-12-13 21:51 +08:00：Mac 在 `6940aaf` 依 `docs/verification/RoundtableMaterials.md` 驗證。模擬檔案遺失，新議題與重試的呼叫數皆為零。補回檔案後，兩位模擬成員均收到修復內容。］
  - ［驗證 Claude 2026-12-13 22:09 +08:00：Mac 在 `5369dd3` 審查。依 `docs/verification/RoundtableMaterials.md` 套反向補丁（只改程式與打包腳本，測試未動），`testMissingTextBlocksEveryoneAndRetryReadsRepairedFile` 失敗，套回後通過。整套 874 通過、17 跳過、0 失敗，main `4bb25df` 的 866 項逐項結果相同、沒有測試消失；CI 通過。審核通過。］

- **準備多份附件中途失敗的暫存清理**［新增 Codex 2026-12-12 22:51 +08:00］（issue #220）
  - 既有 `AttachmentPreparation.prepare` 在回傳前若解密或寫入後續檔案失敗，呼叫端拿不到暫存目錄，先前解密的檔案可能殘留。需補中途失敗測試及清理。此項由靜態審查發現，與 Codex 轉換頁圖的獨立目錄分開。
  - ［解決 Codex 2026-12-13 21:51 +08:00：`6940aaf` 附件目錄成功交給呼叫端前，由準備流程負責移除中途失敗留下的暫存檔。］
  - ［驗證 Codex 2026-12-13 21:51 +08:00：Mac 在 `6940aaf` 依 `docs/verification/RoundtableMaterials.md` 驗證。第一份圖片解密後讓第二份 PDF 缺失，原版留下明文圖片，修正後無殘留且原加密檔仍可讀。］
  - ［驗證 Claude 2026-12-13 22:09 +08:00：Mac 在 `5369dd3` 審查。依 `docs/verification/RoundtableMaterials.md` 套反向補丁（只改程式與打包腳本，測試未動），`testFailureOnSecondBinaryLeavesNoDecryptedFirstFile` 失敗，套回後通過；`defer` 只在暫存目錄交給呼叫端之前清理。整套 874 通過、17 跳過、0 失敗，main `4bb25df` 的 866 項逐項結果相同、沒有測試消失；CI 通過。審核通過。］

- **圓桌長材料加上附件後，最後送給成員的 30,000 字上限可能截掉檔案**［新增 Codex 2026-12-13 21:27 +08:00］（issue #243）
  - 原始材料與文字附件各自可達 20,000 字，組合人物設定和資料夾提示後，`RoundtableEngine.call` 仍會取前 30,000 字。需用實際送到執行器的內容驗證，包含最後一份附件、文字結尾及成員看不到圖片時的提示。和 #218 的附件內嵌預算分開檢查。
  - ［解決 Codex 2026-12-13 21:51 +08:00：`6940aaf` 按每位成員組裝完整的獨立準備內容並計入資料夾提示。任一份超出 30,000 字即停止整組，不送出被截斷的材料。］
  - ［驗證 Codex 2026-12-13 21:51 +08:00：Mac 在 `6940aaf` 依 `docs/verification/RoundtableMaterials.md` 驗證。原版兩位成員各只收到 30,000 字且檔尾消失。修正後剛好 30,000 字可送，只有一人多一字或資料夾提示使輸入過長時皆無人開跑，縮短後重試通過。］
  - ［驗證 Claude 2026-12-13 22:09 +08:00：Mac 在 `5369dd3` 審查。依 `docs/verification/RoundtableMaterials.md` 套反向補丁（只改程式與打包腳本，測試未動），長材料、長人設、資料夾提示三個測試都失敗，套回後通過；獨立準備的提示事先驗過 30,000 字，`call` 不再截斷，互評與匯總仍照舊截斷，屬於 #232。整套 874 通過、17 跳過、0 失敗，main `4bb25df` 的 866 項逐項結果相同、沒有測試消失；CI 通過。審核通過。］

- **隔離 macOS PDFKit 相依性**（#175 Claude 複審）。SDK 的 PDFKit 引入 Cocoa 與 AppKit，`otool -L` 確認 `airoom-body`、`airoom-command` 皆連結 PDFKit。［新增 Codex 2026-12-13 03:33 +08:00］（issue #213）
  - 評估將 `ApplePDFRenderer` 移至 App 端，經既有 `PDFPageRendering` 注入，保留工位及圓桌的 PDF 行為。檢查兩個命令列程式的連結結果，補足架構測試只查直接匯入的缺口。
  - ［解決 Codex 2026-12-14 01:22 +08:00：ApplePDFRenderer 移到 AIROOMApplePDF，從 App 組裝並注入核心（`5717292`）］
  - ［驗證 Codex 2026-12-14 01:22 +08:00：Mac 在 `5717292` Debug 和 Release 的 otool 檢查均確認兩個 CLI 不連結 PDFKit，App 仍有。893 通過、17 原有跳過、0 失敗。OBS 本機錄影與設定復原通過。］
  - ［驗證 Claude 2026-12-14 09:44 +08:00：審查 #253（`c7a9d46`，疊 `59e5b1f`）。GitHub CI 全套 918 項，901 通過、17 跳過、0 失敗，`testCompanionExecutablesDoNotLinkPDFKit` 和 `testCoreSourcesDoNotImportUIFrameworks` 在 CI 上通過。grep 確認 core 已無 PDFKit、`ApplePDFRenderer`、`PlatformDefaults.pdfRenderer`。沒有 Mac，Release 的 otool 對照沒有親自跑。推論一條另記在雜項。審核通過。］
- **排程被房間拒收、過了寬限期時，跳過的原因寫錯**（來源：P2 茶歇室修正）［新增 Claude 2026-12-12 19:28 +08:00］（issue #228）
  - 現在記成「約定的時間已錯過（App 關閉或 Mac 睡眠）」，實際原因可能是房間沒有成員能回答。拒收期間狀態列每 15 秒會再提示一次「請先啟用至少一位成員」。
  - ［解決 Codex 2026-12-13 21:51 +08:00：`6940aaf` 依排程和觸發時間記錄房間忙碌、拒收與直播未接收。首次拒收提示一次，逾時不再推定 App 關閉或 Mac 睡眠。］
  - ［驗證 Codex 2026-12-13 21:51 +08:00：Mac 在 `6940aaf` 依 `docs/verification/RoundtableMaterials.md` 驗證。確認手動發言仍提示、同次重試不蓋掉其他訊息、隔日重新提醒、逾時記錄正確，寬限內恢復只送一次。］
  - ［驗證 Claude 2026-12-13 22:09 +08:00：Mac 在 `5369dd3` 審查。依 `docs/verification/RoundtableMaterials.md` 套反向補丁（只改程式與打包腳本，測試未動），兩個新測試和加強過的 `testBusyRoomLeavesSchedulePendingUntilItMissesItsWindow` 都失敗，套回後通過；排程改呼叫 `engine.dispatch`，原本的 `dispatchRoomMessage` 只是薄包裝，沒有漏掉其他動作。整套 874 通過、17 跳過、0 失敗，main `4bb25df` 的 866 項逐項結果相同、沒有測試消失；CI 通過。審核通過。］

- DMG 裡還沒附上授權條款（`LICENSE.md`），之後可以考慮。（issue #206）
  - ［解決 Codex 2026-12-13 21:51 +08:00：`6940aaf` 打包時將儲存庫根目錄原有的 LICENSE.md 複製到 macOS 映像根目錄。］
  - ［驗證 Codex 2026-12-13 21:51 +08:00：Mac 在 `6940aaf` 依 `docs/verification/RoundtableMaterials.md` 驗證。建立 Release DMG、唯讀掛載並逐位元比對條款，映像完整性、App 簽章和 Applications 連結均通過，已卸載。］
  - ［驗證 Claude 2026-12-13 22:09 +08:00：Mac 在 `5369dd3` 用暫存副本執行 `make-dmg.sh`（以已安裝的 0.5.1 App 為內容，ad-hoc 簽章），唯讀掛載後 `LICENSE.md` 與儲存庫的逐位元相同，Applications 連結正確，已卸載並刪除暫存 DMG。整套 874 通過、17 跳過、0 失敗，main `4bb25df` 的 866 項逐項結果相同、沒有測試消失；CI 通過。審核通過。］

- 從 macOS 圓桌畫面用系統選檔，分次附加、清除、取消議題再重開，確認沒有留下附件或把上次的選擇帶到新議題。自動測試已涵蓋選檔回傳後的處理和加密存檔。（issue #204）
  - ［解決 Codex 2026-12-13 21:51 +08:00：`6940aaf` 完成圓桌系統選檔的 macOS 實機驗收。使用隔離的原生圓桌畫面與測試資料庫，未替換正式版。］
  - ［驗證 Codex 2026-12-13 21:51 +08:00：Mac 在 `6940aaf` 依 `docs/verification/RoundtableMaterials.md` 驗證。兩次選檔累加、清除、取消選檔、帶附件取消議題及重開均通過。重開無舊檔，存檔 SHA-256 和目錄清單前後一致。］
  - ［驗證 Claude 2026-12-13 22:17 +08:00：Mac 在 `c805c92` 用 debug 版另包一個 bundle ID 不同的驗收 App（入口只在暫存副本改成隔離資料夾、固定測試金鑰、停用背景工作，未提交），沒有替換 /Applications 的正式版，也沒有啟動模型。在圓桌「開新議題」用系統選檔器分兩次附加 `one.txt`、`two.txt`，畫面顯示兩個檔名；按清除後檔名與清除按鈕消失、「開始準備」停用；附回 `one.txt` 後再開選檔器按取消，`one.txt` 保留；取消整個議題再重開，沒有舊檔名，開始按鈕停用，圓桌清單仍是空的。關閉後資料夾檔案清單與操作前相同，沒有附件資料夾。`state.aesgcm` 的雜湊不同，對照組證實只開關一次 App 也會重新加密（nonce 不同）；解密後與對照組內容完全相同，搜尋不到兩個檔名和檔案內容，議題 0 筆。審核通過。］

- **agy「會話不存在」的判斷搬到 `Antigravity`**（來源：#163）（issue #212）
  - 現在寫在共用的 `CLIEventAccumulator.rejectedSession`（`CLIEvents.swift`）。
  - DeepSeek 的同類判斷在 `DeepSeekHarness.isUnknownSession`，agy 換掉會話的判斷在 `Antigravity.lostConversation`，這條不一致。
  - 做法：搬成 `Antigravity.isMissingConversation(...)`，約 5 行，不影響正確性。
  - 狀態：還沒決定要不要現在做。
  - ［解決 Codex 2026-12-14 01:09 +08:00：將 agy 專屬診斷移到 Antigravity.isMissingConversation，維持原本重送條件（`fec1afb`）］
  - ［驗證 Codex 2026-12-14 01:09 +08:00：Mac 在 `fec1afb` 完整測試 893 通過、17 原有跳過、0 失敗，909 筆既有結果相同。AI Room 控制 OBS 本機錄影 5.205 秒，音影、字幕與設定還原通過。］
  - ［驗證 Claude 2026-12-14 08:27 +08:00：Mac 在 `34cc900` 完整測試 917 項，900 通過、17 原有跳過、0 失敗；與 #251 合併前 `9fc3430`（macos 內容與 main `cefcec4` 相同）的 916 項逐名比對結果相同，新增 1 項通過。`isMissingConversation` 與原本 `rejectedSession` 的 agy 分支逐項等價，呼叫端只有 `CLIProcessRunner` 一處。分別把診斷改成前綴比對、拿掉 ID 相符條件、拿掉無輸出條件，各有 1 項 Antigravity 測試失敗，撤回後 15 項通過。審核通過。］
- 開 App 時解密失敗 → 還原 → 確認（#161）。（issue #197）
  - ［解決 Codex 2026-12-13 22:38 +08:00：`90522d4` 補齊啟動解密失敗後的還原驗收。］
  - ［驗證 Codex 2026-12-13 22:38 +08:00：Mac 在 `90522d4` 以臨時金鑰和合成存檔開啟隔離版。預覽有效備份、確認保留未驗證副本後繼續覆蓋，恢復原稱呼及正常儲存。］
  - ［驗證 Claude 2026-12-13 22:58 +08:00：Mac 在 `1ea82bb` 跑完整測試 896 項：879 通過、17 跳過、0 失敗，和 main `37d276b`（874 通過、17 跳過）逐名比對，原有結果全部一致。`testASecondUnreadableFileAfterASuccessfulRestoreNeedsItsOwnConfirmation` 從啟動解密失敗開始，還原、確認後回到 `.saved`，讀回原稱呼。沒有做實機操作。審核通過。］
- **Gemini（Antigravity）**（issue #225）
  - 叫 Gemini 讀工作區外的檔案時，agy 會因為沒人能核准而直接結束這一輪，App 顯示「未輸出可辨識的回覆」。檔案沒被讀到（安全），但沒有說明；agy 的規則語法無法只擋「工作區外」，所以還沒改成 deny 規則。
  - 人物卡的人設是空的。
  - ［解決 Codex 2026-12-14 01:17 +08:00：每輪使用獨立暫存目錄，未回覆時提示核准限制與附檔方式。Gemini 範本提供可編人設，舊卡僅在主動選用時填入（`0d150bf`）］
  - ［驗證 Codex 2026-12-14 01:17 +08:00：Mac 在 `0d150bf` agy 1.5.30 實機兩次均未回傳暫存區外部測試字串，附圖辨色成功。空回覆本身無法證明未讀檔。全套 894 通過、原有 17 跳過、0 失敗，OBS 本機錄影與還原通過。］
  - ［解決 Codex 2026-12-14 01:39 +08:00：續談同時缺少回覆和 ID 時先回報空回覆，避免多送一次完整歷史（`562155d`）］
  - ［驗證 Codex 2026-12-14 01:39 +08:00：Mac 在 `562155d` 以模擬程序對照，兩次請求從三次啟動降至兩次。全套 894 通過、17 原有跳過、0 失敗，OBS 本機錄影、字幕、全部中止與還原通過。］
  - ［驗證 Claude 2026-12-14 07:45 +08:00：在 `9fc3430` 跑全套 916 項，899 通過、17 既有跳過、0 失敗；和主線 `fa3bbac` 的 914 項逐名比對結果相同，新增兩項通過。把三項修正分別還原：空回覆檢查移回會話遺失判斷之後，模擬 agy 從兩次啟動變三次；拿掉 `TMPDIR` 等變數，模擬程序拒絕執行；新卡不帶範本人設，人設測試失敗。撤回後都通過，也沒有留下 `airoom-agy-*` 目錄。另用 debug 版包成 bundle ID 不同的驗收 App（入口只在暫存副本改成隔離資料夾與固定測試金鑰，未提交），放兩張 Gemini 範本卡：空白卡顯示「填入範本人設」，按下後填入範本並寫進存檔，按鈕消失；自訂人設的卡沒有這個按鈕，內容不變，解密存檔確認相同。未實測：沒有呼叫真實 agy，每輪換暫存目錄後的多輪續談是推論（會話存在 `~/.gemini/antigravity`，不在暫存區）。`MemberRoster.resetMember` 的註解仍寫恢復預設會清空人設，但 Gemini 範本卡現在會填回範本，可另案更新註解。審核通過。］
- 還原成功一次後，又遇到第二個無法驗證的檔案（#161）。（issue #198）
  - ［解決 Codex 2026-12-13 22:38 +08:00：`90522d4` 補上同次開啟第二個無法驗證檔案的回歸測試。］
  - ［驗證 Codex 2026-12-13 22:38 +08:00：Mac 在 `90522d4` 第一次還原完成後換入不同的損壞測試檔，再還原會重新詢問。副本路徑不同，內容分別符合兩份原檔。］
  - ［驗證 Claude 2026-12-13 22:58 +08:00：Mac 在 `1ea82bb` 跑完整測試 896 項：879 通過、17 跳過、0 失敗，和 main `37d276b`（874 通過、17 跳過）逐名比對，原有結果全部一致。`testASecondUnreadableFileAfterASuccessfulRestoreNeedsItsOwnConfirmation` 通過：第二個壞檔會重新詢問，兩份副本路徑不同、內容各自對應原檔。沒有做實機操作。審核通過。］
- 第二次跳確認框後按「確認」，成功和失敗兩條路（#159）。（issue #199）
  - ［解決 Codex 2026-12-13 22:38 +08:00：`90522d4` 補上取消後再確認的成功及失敗驗收，來源消失時另驗記憶體編輯。］
  - ［驗證 Codex 2026-12-13 22:38 +08:00：Mac 在 `90522d4` 第二次確認後，有效來源恢復正常儲存。確認前移走測試備份會提示失敗，回到記憶體模式。測試確認修改仍在，原檔與副本不變。］
  - ［驗證 Claude 2026-12-13 22:58 +08:00：Mac 在 `1ea82bb` 跑完整測試 896 項：879 通過、17 跳過、0 失敗，和 main `37d276b`（874 通過、17 跳過）逐名比對，原有結果全部一致。`testASecondUnreadableFileAfterASuccessfulRestoreNeedsItsOwnConfirmation` 的後半段走過取消後再確認的成功路，`testConfirmingARetryAfterItsSourceDisappearsPreservesMemoryOnlyEdits` 走過失敗路。拿掉確認失敗後回到記憶體模式那一行，後者會失敗，放回後通過。沒有做實機操作。審核通過。］

- 用隔離的測試專案從 macOS 畫面刪除，驗證可從系統垃圾桶還原未驗收的副本，並比對原始資料夾未變。#165 的自動測試使用模擬垃圾桶。（issue #203）
  - ［解決 Codex 2026-12-14 00:06 +08:00：依 `docs/verification/ProtectedWrite.md` 完成 #203 實機驗收。刪除流程沿用預設的系統垃圾桶，#217 的寫入修正見 `72826ed`。］
  - ［驗證 Codex 2026-12-14 00:06 +08:00：Mac 隔離版以 `61d49b9` 為基準，另套用 `72826ed` 的寫檔修正再驗一次。先取消再確認刪除，畫面及重讀存檔都沒有該專案與會議室。兩輪皆以 Finder 依 UUID 放回工作副本，原始兩檔與未驗收三檔的 SHA-256、權限、大小、檔案編號及修改時間均一致。］
  - ［驗證 Claude 2026-12-14 00:31 +08:00：Mac 在 `47f3000` 用 debug 版另包一個 bundle ID 不同的驗收 App（入口只在暫存副本改成隔離資料夾、固定測試金鑰、停用背景工作，並寫入一筆合成的 `ProjectFlow` 和相連的 `TeamRoom`，未提交），沒有替換 /Applications 的正式版，也沒有啟動模型。原始資料夾放文字檔和二進位檔；`flows/<UUID>/tasks/unaccepted` 放內容不同的同名兩檔、一個中文檔名新檔，其中一檔權限設 640。在專案工作區右鍵「刪除專案紀錄」，先按取消，專案仍在，副本與存檔不變；再次刪除並確認，畫面與側欄清空，結束 App 後解密存檔，專案、會議室皆為 0，存檔中找不到該 UUID，`flows` 底下的副本已移走。在 Finder 垃圾桶找到唯一一個同 UUID 的資料夾，選「Put Back」，回到原本的 `flows/<UUID>`。原始兩檔與副本五個項目的路徑、SHA-256、權限、大小、inode 及修改時間和操作前逐項相同。審核通過。］

- **首頁統計與專案進度漏掉新式專案**［新增 Codex 2026-12-14 00:03 +08:00］（issue #247）
  - #203 驗收時在 `61d49b9` 的隔離 Mac 版重現。只有一筆 `projectFlows`，舊版 `projects` 為空，側欄與專案工作區都能開啟專案，首頁卻顯示「0 個專案」及「還沒有專案」。
  - `StudioDashboard.swift` 的統計與進度只讀 `archive.projects`。後續需核對只有新式專案、只有舊版、兩者並存及刪除後的顯示，保留舊紀錄。
  - ［解決 Codex 2026-12-14 00:37 +08:00：`571820e` 讓 Mac 首頁同時計入新式與舊版專案。進度依工作區順序列出新式專案，舊紀錄補滿剩餘位置，合計最多四筆。］
  - ［驗證 Codex 2026-12-14 00:37 +08:00：Mac 在 `571820e` 使用隔離存檔渲染首頁，核對新式、混合、刪除後只剩舊紀錄、空清單和窄視窗長標題。新式一筆現在顯示 1，混合兩筆刪除新式後舊專案保留。以合併 #248 的 `9b97153` 為基準，全套 897 通過、17 既有跳過、0 失敗，原有 909 項結果逐一相同。AI Room 控制 OBS 本機錄影 5.250 秒、312 幀，原設定已恢復。］
  - ［驗證 Claude 2026-12-14 07:23 +08:00：在 `8cf0392` 跑全套 914 項，897 通過、17 既有跳過、0 失敗；和主線 `9b97153` 的 909 項逐名比對結果相同，新增五項通過。把 `DashboardProjects` 改回只計舊版 `projects` 後，新增的三項測試失敗，撤回後相關 13 項全數通過。另用 debug 版包成 bundle ID 不同的驗收 App（入口只在暫存副本改成隔離資料夾與固定測試金鑰，未提交），寫入一筆執行中且已暫停、標題與路徑都很長的新式專案和一筆已套用的舊紀錄：首頁顯示「2 個專案」，進度先列新式專案並標「已暫停」，長路徑從中間省略，舊紀錄保留「已套用」。在專案工作區刪除新式專案後，首頁顯示「1 個專案」，只剩舊紀錄；解密存檔為新式 0 筆、舊紀錄 1 筆。英文的執行階段一律顯示 Running，等使用者按下一輪開始時也是如此，和中文的階段名「執行」語意略有差距，不影響計數，可另案調整。審核通過。］

- **區分寫檔失敗和檔案已替換後設定權限失敗**。`LocalStateStore.protectedWrite` 先以原子方式替換檔案，再設為 `0600`。若第二步失敗，呼叫端收到錯誤，但磁碟上可能已是新紀錄。這是程式碼推論，尚未重現。（issue #217）
  - 共用寫入流程也用於附件及備份。另案評估先在暫存檔設定權限，再替換目標。模擬權限設定失敗後，重新載入應仍讀到原紀錄，工作副本應在原位。
  - ［解決 Codex 2026-12-14 00:06 +08:00：`72826ed` 在目標檔案的父目錄下用私有目錄暫存，設定 0600 成功後才原子替換。寫入或設定權限失敗仍可讀回原資料。］
  - ［驗證 Codex 2026-12-14 00:06 +08:00：Mac 在 `72826ed` 依 `docs/verification/ProtectedWrite.md` 驗證。反向改回舊順序後四項失敗，撤銷後八項全過。刪除失敗後專案、會議室與副本都在。合併 #246 的基準原 901 項結果不變，全套 892 通過、17 既有跳過、0 失敗。OBS 本機錄影 5.205 秒，311 幀，退出回報 -128，原設定已恢復且無程序或測試埠監聽殘留。］
  - ［驗證 Claude 2026-12-14 00:27 +08:00：Mac 在 `c3204d7` 單獨跑完整測試 909 項：892 通過、17 跳過、0 失敗，和 main `47e2f64`（884 通過、17 跳過）逐名比對，原有結果全部一致，新增八項通過（第一次和 main 同時跑時 `DeepSeekHarnessTests` 因共用暫存資料夾互相看到對方的 `airoom-dsh-` 檔案而失敗一項，單獨重跑三次與重跑全套都通過，和本 PR 無關）。依 `docs/verification/ProtectedWrite.md` 套反向補丁：首次寫入、附件覆寫、刪除專案、還原四個案例共七個斷言失敗，撤銷後八項全過。另核對殘留的 `.write-*` 暫存資料夾不會被備份或附件列舉讀到。沒有做實機操作。審核通過。］

- **圓桌互評和匯總時沒有人拿到附件，題目也沒提有附件**（來源：#180 審查）［新增 Claude 2026-12-13 12:18 +08:00］（issue #232）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #180 只在獨立準備時告訴 DeepSeek 有它看不到的圖片或 PDF。之後 `peerReviewPrompt`、`findingsPrompt` 對所有人都 `files: []`，題目也沒說原本有附件，而互評又要成員「核對他們說的內容是否屬實」。互評者（包括 DeepSeek）看到別人引用附件內容時，可能當成沒有根據。互評的「原始材料（摘要）」用的是 `topic.material`，也不含準備時接在後面的文字檔內容。這兩點 #180 之前就有，不是 #180 引入的。
  - ［解決 lsfdc233 2026-12-13 23:48 +08:00：互評的提示從加密存檔重讀文字附件、附在材料摘要後，讀不到就列檔名；互評與匯總都列出題目附件，說明圖片和 PDF 只有讀得懂檔案的成員拿過，無法核實的引用要寫「無法核實（附件未提供）」。提示改按 30,000 字預算切割，截斷處標記，每位成員的版本都留得下。`1c3b17e`，#232。］
  - ［驗證 Codex 2026-12-14 00:18 +08:00：PR #249 的 `51ba47d` 對照 main `47e2f64`，暫未通過。Mac 全套 889 通過、17 既有跳過、0 失敗，與 CI 逐項一致。另以隔離存檔、模擬執行器檢查實際提示，重現三項 P2。五人互評附資料夾排除清單時，每人收到的其他版本從四份掉到三個標題。關閉互評時，四份各 5,000 字的稿件都遺失尾段。首檔 6,000 字時附件結尾消失，第二個短檔只剩檔名。請先預扣資料夾說明、把空出的互評篇幅還給原稿、逐檔保留邊界與節錄狀態，補送出端回歸測試後再送審。］
  - ［解決 lsfdc233 2026-12-14 00:27 +08:00：依 #249 審查修正三項 P2。互評先取得資料夾排除清單，預扣說明與分隔字元再分配稿件，送出前不再截尾；匯總依實際內容分配，沒有互評時把篇幅全給版本，兩邊都在上限內且合計放得下就完整保留；文字附件逐檔分配，保留檔名、結尾與個別節錄標記，讀不到或放不下的點名。`3133ca7`，#232。］
  - ［驗證 Codex 2026-12-14 00:41 +08:00：PR #249 在 `3cee918` 二審暫未通過。原三例已通過，Mac 全套 903 通過、17 既有跳過、0 失敗。另用隔離存檔與模擬執行器對照 `9b97153`，附八個文字檔並指定有長排除清單的資料夾時，互評可剛好 30,000 字卻只留稿件標題，也可達 30,610 字而超限（P2）。匯總仍會空出 10,357 字卻截斷五份原稿（P3 實測）。沒有待互評成員時仍讀附件、掃資料夾（P3 程式碼審查）。請依本筆 commit 的重現方式與驗收條件修正。］
  - ［解決 lsfdc233 2026-12-14 00:58 +08:00：依 #249 複審修正 P2 與兩項 P3。互評先保留排除清單、稿件標題與每份可辨識的正文，再用剩餘篇幅節錄材料與各檔內容並標記；必要內容放不下時在派發前提示、不送空稿。匯總把某組沒用完的篇幅回分給另一組；沒有待互評成員時不讀附件、也不掃描資料夾。`fc07d36`，#232。］
  - ［驗證 Codex 2026-12-14 07:15 +08:00：PR #249 三審 `16ce95c` 暫未通過。Mac 原有 36 個圓桌測試全過，額外對照只把題名「長材料」改成「長材料甲乙」，互評提示實測達 30,001 字（P2）。程式碼核對發現多一個未計入的換行，超限會略過全員互評，英文介面也缺提示翻譯（P3）。上輪匯總回分與無待互評時略過讀取已修。請依本筆 commit 的重現步驟與驗收條件修正。］
  - ［解決 lsfdc233 2026-12-14 07:51 +08:00：依 #249 三審修正 P2 與 P3。必要內容改用與最終提示相同的段落結構計預算，材料前的換行不再漏算；互評提示放不下時不送出任何一份，停在「互評中」並提示，等使用者按繼續或略過，不再自動略過。補英文訊息、題名邊界與超限不送出的測試。`d80bd0d`，#232。］
  - ［解決 lsfdc233 2026-12-14 2026-12-14 09:07 +08:00：依 #249 四審修正附件預算與提示。文字附件先保留每檔的短內容或「未附」提示，再只把差額分配給正文，不重複預留同樣的字數；短檔即使沒有額度也完整保留。超限提示改為可調整資料夾後重試、略過互評或另開議題，中英文同步。`3bbbc6b`，#232。］
  - ［驗證 Codex 2026-12-14 09:53 +08:00：PR #249 五審 `b56690e`（程式 `3bbbc6b`）對照 main `15920dd`，審核通過。Mac 實測 29,995 字互評五份全送出，30,000 字保留四份稿件結尾。調整資料夾後重試及中英文提示通過。額外 17 項全過，完整重測與 CI 均為 918 通過、17 既有跳過、0 失敗。AI Room 控制 OBS 本機錄影、字幕、停錄與設定還原通過。］

- **`ChatDraftBook` 自己寫了一份找開啟話題的規則**（來源：#264 審查）［新增 Claude 2026-12-14 10:43 +08:00］（issue #266）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `ChatDraftBook.index` 用 `lastIndex { $0.agent == member && !$0.archived }` 找成員目前的話題，和 `ArchiveState.openTopicIndex(for:)` 是同一條規則的兩份寫法。現在兩份一樣，行為沒差；之後如果改了「哪個話題算開著」只改其中一份，草稿會存到和工位不同的話題。可以讓 `SavedStateHolding` 提供這個查詢，兩邊共用。
  - ［解決 Codex 2026-12-14 16:11 +08:00：`1e1e26d` 統一由 `SavedState.openTopicIndex(for:)` 選每位成員最後一個未封存的話題。工位切換、草稿同步與附件保存移到 Core，還原前的備份沿用同一份草稿。新增六項回歸測試，Mac 實機步驟見 `docs/verification/DeskDrafts.md`。］
  - ［驗證 Claude 2026-12-14 16:19 +08:00：靜態審查加 CI，沒有在 Mac 實機操作。CI 在 `376edeb` 跑完整測試 961 項，944 通過、17 跳過、0 失敗；和 main `6df2748` 的 955 項逐名比對，多出的 6 項就是新增案例，沒有測試消失，跳過的仍是原本 17 項。`ChatDraftBook`、`DeskEngine`、`ArchiveState` 改用同一個 `SavedState.openTopicIndex(for:)`，條件仍是該成員最後一個未封存的話題；還原前備份對自己的副本查詢。逐行對照 `DeskStore` 搬到 `DeskDraftCoordinator` 的載入、重載、切換、附件增刪與送出，閒置檢查、先存舊草稿再切換、`storageAvailable` 檢查、送出用完整輸入都和原本相同。`BackupCenter` 拿到的 `desk.drafts` 與工位共用同一個 `ChatDraftBook` 物件，延後存檔取消與凍結仍作用在同一份待存清單。Mac 實機複驗另開 #271。審核通過。］

- **刪除已完成後才中斷，或回執清不掉時，復原清單會一直顯示，沒有方法忽略**（來源：#257 審查）［新增 Claude 2026-12-14 10:16 +08:00］（issue #263）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #257 在移入垃圾桶成功之後才清掉 `.pending-project-<UUID>` 回執，而且用 `try?`。如果剛移完就異常結束，或 `unlink` 失敗，專案其實已經刪完，重開後 `ProjectDeletionJournal.pending` 仍會列出它：`flows/<UUID>` 已在垃圾桶、身分對不上，畫面顯示「找不到原副本，請放回原處」，只有「重新檢查」按鈕。使用者本來就要刪、或已清空垃圾桶時，這筆會一直留在專案清單上方，畫面上沒有忽略或移除回執的方法。可以考慮在找不到副本時提供「不復原，移除這筆紀錄」，只刪回執、不碰任何資料夾。
  - ［解決 Codex 2026-12-14 16:44 +08:00：`28f6ee3` 在確認原副本缺失時提供單筆移除。確認前重查回執和副本，原目錄放回、無法辨識或同 ID 回執改變都保留紀錄。只清除該筆回執，移除失敗可重試。新增四項測試，操作見 `docs/verification/ProjectRecoveryRecord.md`。］
  - ［驗證 Claude 2026-12-14 17:04 +08:00：靜態審查加 CI，沒有在 Mac 實機操作。CI 在 `7e8ae45` 跑完整測試 965 項，948 通過、17 跳過、0 失敗；和 main `c6f2be3` 的 961 項逐名比對，多出的 4 項就是新增案例，沒有測試消失，跳過的仍是原本 17 項，兩個既有復原案例只加了斷言。只有副本路徑確定不存在（`lstat` 回 ENOENT）才給移除；路徑讀不到、換成別的目錄或符號連結都不給。確認時在 core 重查：沒有專案在執行、可以寫入、存檔裡沒有這個專案、回執密文雜湊和畫面看到的相同、副本仍不存在，全部成立才 `unlink` 這一個回執，不碰主檔、`flows`、垃圾桶和其他回執。原本的刪除、復原流程和存檔格式沒變。提示對不上的兩種少見情況記在雜項 #274，Mac 實機複驗另開 #273。審核通過。］

- **移除復原紀錄失敗時，兩種少見情況的提示和實際原因對不上**（來源：#272 審查）［新增 Claude 2026-12-14 17:04 +08:00］（issue #274）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #272 的確認視窗只把 `CocoaError(.fileReadUnknown)` 當成「紀錄或副本狀態已改變」，其他錯誤都顯示「無法移除紀錄。」加系統訊息。(1) 確認前回執已經不在（例如另一次重新檢查或其他流程先清掉），`read` 丟 `fileNoSuchFile`，畫面會說無法移除並附「檔案不存在」，但紀錄其實已經沒了，清單重新整理後也消失。(2) 按下確認的瞬間剛好有專案開始執行，`dismissInterruptedProject` 丟 `fileWriteNoPermission`，畫面顯示沒有權限，實際原因是有專案在執行。兩者都不會誤刪資料，只是說明不準；按鈕平常在執行中就停用，所以只有時間剛好重疊才會遇到。可以把回執已不存在當成已移除，執行中改成「專案執行中，請稍後再試」。
  - ［解決 Codex 2026-12-14 17:24 +08:00：PR #272。確認移除時如果回執已經消失，重新核對路徑後直接更新清單。若專案剛開始執行，保留回執並提示稍後再試。讀取失敗及真正的寫入錯誤仍會回報。補三個回歸案例，繁中和英文操作見 `docs/verification/ProjectRecoveryRecord.md`。］
  - ［驗證 Claude 2026-12-14 17:47 +08:00：靜態審查加 CI，沒有在 Mac 實機操作。CI 在 `015ed84` 跑完整測試 968 項，951 通過、17 跳過、0 失敗；和 main `c6f2be3` 的 961 項逐名比對，多出的 7 項就是 #272 的新增案例（這次多 3 項），沒有測試消失，跳過的仍是原本 17 項。(1) 回執在確認前消失：只有讀到「不存在」而且 `lstat` 確認路徑真的沒有檔案才當成已移除，回執還在但解不開（例如沒有金鑰）仍回報錯誤、不刪檔，測試有涵蓋。(2) 確認瞬間專案開始執行：改丟 `ProjectDismissalError.projectRunning`，畫面顯示「專案執行中，請稍後再試。」，`canDeleteFlow` 變成不能刪時重新整理清單但保留提示，可以刪時才清掉；不能寫入仍是原本的權限錯誤。兩種情況都不寫主檔、不碰其他回執和副本。畫面保留提示的部分沒有自動測試，Mac 實機併入 #273。審核通過。］
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離版四個受測檔案與 `015ed84`、`c635a35` 相同。繁中和英文各驗回執消失及專案變忙，四案通過。忙碌由測試程式切換執行狀態，清單重整後提示均維持超過 1.4 秒，解除後重試成功。這組以暫存目錄模擬垃圾桶，Finder 實測另見 #273。］

- **複驗只在記憶體時，等待還原確認期間結束 App 的行為**（接續 #195，PR #245）［新增 Codex 2026-12-14 10:04 +08:00］（issue #254）
  - 用隔離存檔分別測試首次還原和編輯後重試。等待確認時要求結束要先詢問，取消後保留原決定與記憶，確認結束不覆蓋主檔或副本，明確同意覆蓋後才還原。
  - 原單 #195（已結案）　**第 3 題：只在記憶體時結束 App 要先確認**（交接文件 5.1b，用 `applicationShouldTerminate`）
    - ［解決 Codex 2026-12-13 22:38 +08:00：`90522d4` 結束前讀取當下的儲存狀態，只有修改只留在記憶體時才詢問。取消可留在工作室，關窗照舊。］
    - ［驗證 Codex 2026-12-13 22:38 +08:00：Mac 在 `90522d4` 隔離版以 ⌘Q、系統選單及同一個 StudioMenuBar 的結束按鈕驗過中英文提示與取消、確認。⌘W 收到關窗事件後 App 仍在，重複 ⌘Q 沒有疊窗。三態測試及反向驗證通過。］
    - ［解決 Claude 2026-12-13 23:06 +08:00：補上審查時發現的缺口。只用記憶體時再次還原，確認框等待期間儲存狀態是 `.unavailable`，結束原本不會詢問，記憶體中的修改會直接遺失。現在確認框等待中也會詢問，`QuitConfirmation.reason(for:)` 只讀既有的 `storage` 和 `unverifiedSafetyCopy`，WorkbenchModel 沒有增加成員。尚待實機驗證。］
    - ［解決 Codex 2026-12-13 23:29 +08:00：PR #245 `b19e945` 把未驗證副本的選擇移到工作室視窗內，避免原生提示攔下結束指令。等待時停用背景編輯，保留明確的覆蓋與取消選項。］
    - ［驗證 Codex 2026-12-13 23:29 +08:00：Mac 在 `b19e945` 依 `docs/verification/MacMemoryOnlyQuit.md` 驗過首次等待與新增記憶後重試。⌘Q、App 選單及驗收選單載入的同一個 StudioMenuBar 均會詢問，未直接點選單列圖示。取消保留副本與記憶，確認結束未覆蓋主檔，同意覆蓋才恢復正常存檔。］
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `c635a35`。首次還原和編輯後再還原時，⌘Q、App 選單及驗收選單載入的原有 StudioMenuBar 各驗一次，六次取消均返回原決定。取消還原保留合成記憶。確認退出時原檔與備份不變，同意覆蓋才替換主檔。未直接點狀態列圖示。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本次由擁有者同意免第二人，Codex 獨立重測。本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **用真實 Claude CLI 複驗只在記憶體時的「提議記憶」**（接續 #200，PR #245）［新增 Codex 2026-12-14 10:04 +08:00］（issue #255）
  - 用隔離存檔與合成話題，在只在記憶體模式呼叫真實 Claude CLI。確認人物卡出現待審提議，未按「保留」就結束後，主檔及各份備份的 SHA-256 均不變。
  - 原單 #200（已結案）　只在記憶體時，用真的 CLI 跑「提議記憶」（#160）。
    - ［解決 Codex 2026-12-13 22:38 +08:00：`90522d4` 在只用記憶體時從工位執行真實 CLI 提議記憶，完成驗收。］
    - ［驗證 Codex 2026-12-13 22:38 +08:00：Mac 在 `90522d4` 用此版未改動的工位和記憶流程，Claude CLI 由合成話題提出一條記憶，人物卡可見待審內容。執行前與退出後比對主檔及四份備份，SHA-256 全部相同。］
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `c635a35`。在只用記憶體模式，從兩句合成對話呼叫 Claude Code 2.1.345。原句兩輪提議有結果優先的順序但省略語言，明定英文發問仍用繁中後再測，人物卡一條待審提議含繁中、先結果後細節。未按保留，三輪主檔、未驗證副本及手動備份的 SHA-256 均不變。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本次由擁有者同意免第二人，Codex 獨立重測。本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **用真實 Gemini 帳號複驗 agy 遺失會話的重建與續談**（接續 #201，PR #252）［新增 Codex 2026-12-14 10:04 +08:00］（issue #256）
  - 在已授權的真實 agy 帳號上送合成內容，確認不存在的會話會重建，下一輪沿用新會話 ID 並答對上一輪的測試詞。記錄 agy 版本及結果。
  - 原單 #201（已結案）　真的 Gemini 帳號，以及新版 agy 的錯誤格式（#163）。agy 改了「會話不存在」的錯誤文字時，遺失的會話會每次報錯、不會自動重建。
    - ［解決 Codex 2026-12-14 01:09 +08:00：留下可重跑的 Gemini 真實帳號續談驗收檔（`fec1afb`）］
    - ［驗證 Codex 2026-12-14 01:09 +08:00：Mac 在 `fec1afb` 以 agy 1.5.30 確認不存在的會話仍回傳精確的 not found 診斷，使用合成內容重建、同一新會話續答通過。］
    - ［驗證 Claude 2026-12-14 08:27 +08:00：Mac 在 `34cc900` 把 `docs/verification/AntigravityResumeCheck.swift` 暫放進 AIROOMCoreTests 編譯，`AIROOM_LIVE_CLI=0` 時正確跳過，所用 API 都存在，之後已移除。這次沒有呼叫真實 agy，實帳號重建與續談沿用 Codex 的結果。］
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac `c635a35`。真實 agy 1.5.30 從不存在的會話重建新 ID 並答對隨機測試詞。下一輪沿用同一新 ID 並答對上一輪的詞。AntigravityResumeCheck 實跑 1 通過、0 跳過。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本次由擁有者同意免第二人，Codex 獨立重測。本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **#253 第二人複驗：Release 版的命令列程式沒有連結 PDFKit**（接續 #213，PR #253）［新增 Claude 2026-12-14 10:28 +08:00］（issue #258）
  - 在 Mac 用 Release 建置 `airoom-body`、`airoom-command`，跑 `otool -L` 確認沒有連結 PDFKit，桌面 App 仍有。CI 的架構測試只跑 Debug；Release 的對照是 Codex 的實測，審查時沒有第二人跑過。
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac `c635a35`。macOS 27.3、Xcode 27.0 重新建置 Release，以 otool -L 確認 airoom-body 和 airoom-command 都沒有直接連結 PDFKit，AIROOMNative 有。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本次由擁有者同意免第二人，Codex 獨立重測。本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **PDF 繪製搬出 core 後，實際用 PDF 跑工位和圓桌**（接續 #213，PR #253）［新增 Claude 2026-12-14 10:28 +08:00］（issue #259）
  - `ApplePDFRenderer` 搬到 `AIROOMApplePDF`，桌面 App 改由 `WorkbenchModel` 注入。用真的 App 在工位和圓桌各附一份多頁 PDF，交給需要轉成頁圖的成員（例如 Codex），確認頁圖和文字照舊送到，頁數和文字限制不變。審查只看過 CI，沒有實機操作。
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `bb08fe8`（檔案同 `c6f2be3`）的合成雙頁 PDF 由驗收程式預填，工位 Codex 和圓桌 Codex、Claude 都答對文字、圖內代碼和長條排序。33 頁拒送，文字截斷與 `15920dd` 相同。此組未使用系統選檔器。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **專案刪除中斷的實機復原**（接續 #216，PR #257）［新增 Claude 2026-12-14 10:28 +08:00］（issue #260）
  - 用隔離的測試專案，分別在移入垃圾桶前、後強制結束 App 或真的斷電，重開後確認專案清單上方出現復原項目。移動後的情況先用系統垃圾桶「放回原處」，再按「重新檢查」和「復原專案與會議室」，確認專案（暫停狀態）、會議室和未驗收的副本都回來，副本沒有被移第二次。#257 的自動測試和 Codex 的複驗都用隔離目錄模擬，沒有真的斷電、沒有操作系統垃圾桶，復原清單畫面也還沒人點過。
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `c635a35`。分別在移入垃圾桶前後中斷，重開後從復原清單操作。移入後先見副本缺失，實按 Finder「放回原處」再按重新檢查。兩案專案 ID、目錄 inode 與檔案內容相符，專案暫停、會議室存在、回執清除。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **圓桌附件寫入中斷的實機復原**（接續 #221，PR #257）［新增 Claude 2026-12-14 10:28 +08:00］（issue #261）
  - 用真的 App 在圓桌開新議題並附檔，在附件裝入後、存檔替換前強制結束或斷電，重開後比對存檔、`attachments/` 和可攜式匯出：沒提交的附件要撤回、`.material-*` 暫存目錄要清掉；替換後才中斷的要保留。目前只有自動測試和隔離目錄模擬。
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `bb08fe8`（檔案同 `c6f2be3`）以獨立 App 從圓桌加入附件，主檔替換前後分別中斷。重啟後前者無議題或附件，後者各一筆，暫存均清空。兩次加密可攜式匯出回讀的內容都符合存檔。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **App→core 搬移（#215）整合 #257 後的 Mac 複驗**（PR #264）［新增 Claude 2026-12-14 10:43 +08:00］（issue #265）
  - #264 的五段實測都在整合 #257 之前的分支上跑，`98de800` 合入 main `78de38e` 後只有 CI（951 項，934 通過、17 跳過、0 失敗），沒有在 Mac 上重跑 App 或 OBS。待複驗範圍照 `docs/verification/AppCore215.md` 的「整合 #257 後待複驗」：還原確認期間的草稿和安全副本、確認／取消／再次還原後的三種儲存狀態與背景工作恢復順序、匯出時的附件，以及 AI Room 控制 OBS 本機錄影、全部中止和設定還原。
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `c635a35`。全量 968 項，951 通過、17 跳過、0 失敗，原八項通過。`bb08fe8` 的確認、取消、失敗及重試保留正確安全副本和草稿。`c6f2be3` 補驗真實計時器在保存後才啟動，已啟動時不重複建立。附件匯出和本輪 OBS 字幕、全部中止、停錄與設定還原均通過。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **啟動順序移到 core（#267）後的 Mac 實機複驗**（PR #268）［新增 Claude 2026-12-14 12:35 +08:00］（issue #269）
  - #268 只有 CI 和四個用替身記錄步驟的案例（955 項，938 通過、17 跳過、0 失敗），替身不操作視窗、實際 CLI 或 OBS，沒有人在 Mac 上啟動過 App。照 `docs/verification/LaunchSequence.md` 的「Mac 實機交接」：用隔離資料分別以可讀、不可讀的存檔啟動，核對啟動結果與畫面狀態；正常啟動後用量只記一次；不可讀存檔退出後和原檔相同；AI Room 控制 OBS 本機錄影、全部中止與設定還原。
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `bb08fe8`（檔案同 `c6f2be3`）以獨立測試鑰匙圈項目讀回存檔，未完成回覆改中斷、草稿載入、排程啟動，用量只記一次。不可讀時有提示、不建工作區、不啟動排程，帳號與模型探索仍完成，原檔不變。測試鑰匙圈已清理。本輪 OBS 5.184 秒停錄及還原通過，音軌靜音。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **工位草稿與話題切換移到 core（#266）後的 Mac 實機複驗**（PR #270）［新增 Claude 2026-12-14 16:19 +08:00］（issue #271）
  - #270 只有 CI（961 項，944 通過、17 跳過、0 失敗）和六個用替身輸入欄位、替身排程器的案例，沒有人在 Mac 上用真的輸入框、選檔視窗和 800 毫秒計時器操作過。照 `docs/verification/DeskDrafts.md` 的「Mac 實機交接」：切換話題時草稿和附件不串到別的話題或別的成員；只附檔的草稿切走再切回仍保留，重啟後附件可讀；超過 30,000 字拒送且保留輸入與附件；還原前的安全副本含正確話題的待存草稿，確認、取消、重試後舊計時器不會蓋掉還原後內容。可和 #265、#269 共用隔離資料與安裝版本。
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `c635a35`。實際操作輸入框和系統選檔器。切換兩話題與只附檔的草稿，另一位成員草稿不變。移除 B 附件重開，A 內容及附件完整。30,001 字拒送並保留原文與附件，落盤 30,000 字，無模型呼叫。`bb08fe8` 的還原矩陣另驗安全副本與舊計時器，OBS 錄影通過。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **找不到原副本時移除單筆復原紀錄（#263）的 Mac 實機複驗**（PR #272）［新增 Claude 2026-12-14 17:04 +08:00］（issue #273）
  - #272 只有 CI（965 項，948 通過、17 跳過、0 失敗）和以暫存目錄代替系統垃圾桶的測試，沒有人在 Mac 上用真的垃圾桶、Finder「放回原處」和確認視窗操作過。照 `docs/verification/ProjectRecoveryRecord.md` 的「Mac 畫面複驗」：找不到原副本時出現「不復原，移除這筆紀錄…」，取消不動任何檔案；確認後清單只少這一筆，原目錄、垃圾桶內容、其他回執和主檔都不變；確認視窗開著時把原目錄放回，應保留紀錄並能復原；同路徑換成別的目錄或符號連結時只能重新檢查；寫入失敗後可重試。中英文介面各走一次。
  - ［補充 Claude 2026-12-14 17:47 +08:00：#274 的修正也只有 CI（968 項，951 通過、17 跳過、0 失敗），畫面上「專案執行中」提示在清單更新後不消失、等可以刪除時才清掉，這段只寫在 App 畫面，自動測試沒有涵蓋。實機一併照 `docs/verification/ProjectRecoveryRecord.md` 的「確認期間狀態改變（#274）」走：確認視窗開著時回執被清掉，確認後清單少這一筆、沒有錯誤；確認瞬間專案開始執行，保留紀錄並顯示「專案執行中，請稍後再試。」，結束執行後能移除。中英文各一次。］
  - ［驗證 Codex 2026-12-14 18:41 +08:00：Mac 隔離驗收版 `c19277e` 中英文各六案通過。`c635a35` 追加中英文確認視窗開啟時實按 Finder「放回原處」，均保留回執並可復原。實際限制測試目錄寫入後顯示錯誤，還原權限可重試。另驗 #274 的兩種狀態變更，詳見該條。］
  - ［解決 Codex 2026-12-14 18:41 +08:00：本批依 `c635a35` 核對完成，見 [Mac 實機紀錄](docs/verification/MacAcceptance272.md)。］

- **#275 實機紀錄沒涵蓋到的三段驗收步驟**（PR #275）［新增 Claude 2026-12-14 19:00 +08:00］（issue #276）
  - #275 的 `docs/verification/MacAcceptance272.md` 對照原本的驗收步驟，下面三段紀錄裡沒有寫到或明寫用了替代方式，合併後原 issue 會被關掉，所以另列。程式在 `bb08fe8`、`c6f2be3`、`c635a35` 之間只改了專案回執相關的四個檔，下面三段不受影響，任一版都可以測。
  - #259：工位和圓桌的 PDF 由驗收程式預填，沒有經過系統選檔器和 App 的附件匯入。要用真的 App 從選檔器各附一份多頁 PDF，確認頁圖與文字照舊送到，33 頁仍拒送。
  - #271 第 4 步：紀錄只寫「還原矩陣另驗安全備份內容及計時器不回寫」，沒寫到成員切過話題的情況。#266 改的正是「草稿存到哪個話題」：要讓一位成員有一個封存、一個開著的話題，在開著的話題留待存草稿後進入還原確認，核對安全副本裡的草稿在開著的那個話題、沒寫進封存的話題。
  - #265：`docs/verification/AppCore215.md` 要求確認、取消、再次還原後核對三種儲存狀態（正常儲存／只在記憶體／無法儲存），紀錄只寫了草稿、安全副本和計時器，沒寫三種狀態各自的結果。
  - ［驗證 Codex 2026-12-14 19:33 +08:00：Mac 隔離驗收版 `35225d9`。工位和圓桌皆經系統選檔器附雙頁 PDF，Codex 及 Claude 交稿吻合兩組代碼和圖表，33 頁在製作模型輸入時拒送。直接確認與取消再試兩組安全副本按 ID 比對，僅開啟話題取得待存草稿。等待確認時無法儲存，取消後只在記憶體，重試時再次無法儲存，確認成功回到正常儲存。］
  - ［解決 Codex 2026-12-14 19:33 +08:00：補齊三段驗收並增加切換話題後取消再還原的整合測試。原 968 項逐名不變，新增一項通過。見 [補測紀錄](docs/verification/MacAcceptance275.md)（`35225d9`）。］
  - ［驗證 Claude 2026-12-14 19:49 +08:00：靜態審查 #278 新增的 `testRetryAfterTopicSwitchBacksUpOnlyTheOpenTopicsPendingDraft`，對照 `LocalState.swift` 的還原前備份流程：主檔不可讀時取消那次只留未驗證副本，確認時才寫出唯一一份可讀安全副本，所以測試讀到的就是確認那次的副本；改成存到第一個話題時，封存話題草稿和開啟話題草稿兩處斷言都會失敗。CI 969 項（952 通過、17 跳過、0 失敗），和 main 逐名比對只多這一項。實機部分照 Codex 紀錄，我沒有實機重跑。審核通過。］

- **OBS 第一次切到 QA 場景時背景圖載入逾時，沒有追查原因**（來源：#275 審查）［新增 Claude 2026-12-14 19:00 +08:00］（issue #277）
  - 這是 #275 實測時出現過一次的失敗，不是靜態推論；只出現一次，沒有重現，也沒有查原因。
  - `docs/verification/MacAcceptance272.md` 記錄 OBS 33.0.3 首次切換 QA 場景時背景圖載入逾時、還沒開始錄影；核對原設定後重啟才通過。紀錄沒說逾時是 OBS 本身、測試環境，還是 AI Room 切場景時等待的時間太短。如果是後者，使用者第一次開直播或錄影也可能卡在同一步。可以先在乾淨的 OBS 設定上重跑幾次第一次切場景，看會不會再出現、錯誤由哪一邊報出。
  - ［驗證 Codex 2026-12-14 19:33 +08:00：Mac `35225d9`、OBS 33.0.3。三次直接執行、兩次經 macOS 啟動，各由空白場景切至含背景圖的節目場景。切入 QA 集合 3,407–4,164 毫秒，App 切節目場景各 5 毫秒。五次錄影、字幕、全部中止、解碼、設定還原及退出均通過。］
  - ［解決 Codex 2026-12-14 19:33 +08:00：舊紀錄和執行緒取樣定位為驗收工具切換 QA 集合時 OBS 開啟背景圖阻塞，客戶端等待 45 秒後逾時。尚未進入正式切節目場景的 10 秒流程。此次未重現，底層開檔等待原因未確定，維持產品原有逾時值。見 [補測紀錄](docs/verification/MacAcceptance275.md)（`35225d9`）。］
