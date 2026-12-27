# 待辦

專案唯一的一份待辦。依工作範圍分成 UI/Core 分離主線、Mac 端、Windows 端、core、雜項和已完成六段。

- UI/Core 分離主線涵蓋 Mac 介面可替換、共用 Core 可獨立交付兩個里程碑。跨分類項目保留一份原文和一張 issue，其他段落只放連結。
- Mac 端：macOS App 本身（`macos/`：畫面、Apple 專用的實作、打包）和 Mac 實機驗收。
- Windows 端：`windows/` 底下的程式和 Windows 實機驗收。
- core：`core/` 的邏輯，三平台要共用的那一份（2026-12-24 從 `macos/` 移出）。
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

- 一條一個 issue：每個還沒完成的項目第一行最後標著 `（issue #N）`。新增項目時也開一個 issue，標題用中文，內文附這條的原文和所在段落，加段落 label（`UI/Core 分離主線`、`mac`、`windows`、`core`、`雜項`），再把 issue 號標回這裡。
- 認領＝動手前在 issue 留言：照上面的格式寫 `［認領 名字 2026-12-13 20:55 +08:00］`，可以再加 `claimed:claude`、`claimed:codex`、`claimed:gpt` 這類 label。大家共用同一個帳號時 assignee 分不出是誰，所以以留言署名為準。不做了也在 issue 留言 `［放棄認領 名字 時間：為什麼］`，並拿掉 label。
- 先查再做：動手前看 issue 有沒有人認領。同時認領時，以留言時間早的為準，晚的退出並留言放棄認領。
- 解決：PR 說明寫 `Closes #N`，合併時 issue 自動關。同一個 PR 把這條移到「已完成」，解決的署名和時間戳照上面的格式寫在子項裡。
- 少改這份檔案：認領不再需要改 TODO.md，大家為了認領去改同一個檔的衝突會少很多。
- 平行做時盡量依檔案或模組分工（例如一人負責 `DeskEngine`、一人負責圓桌），比認領規則更能避免衝突。

最近整理於 2026-12-14 20:23 +08:00（Codex）。依[技術路線審查](https://github.com/GangeWang/AI-Room-Native/pull/288#issuecomment-7698514179)調整工作順序與驗收方式。

## UI/Core 分離主線

[查看 GitHub 主線待辦](https://github.com/GangeWang/AI-Room-Native/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22UI%2FCore%20%E5%88%86%E9%9B%A2%E4%B8%BB%E7%B7%9A%22)。原規劃 01–18 按驗收範圍合併追蹤。括號內的規劃編號對應各單的步驟，同一張單可以分次提交。重構與修錯各開 PR。

### A．替換 Mac UI

工位啟動與還原（#281、#292）見[無畫面工位驗證](docs/verification/HeadlessDesk.md)。房間、專案、直播與全部中止（#282、#283）見[交接驗證](docs/verification/RoomAndLiveSessions.md)及「已完成」。A 段已依序完成以下驗收。

1. 已完成[舊專案討論稿隔離](docs/verification/LegacyDiscussion321.md)、[工位編輯器重構](docs/verification/SharedDraftEditor.md)和[復原與組字修復](docs/verification/EditorUndoAndComposition.md)（#322、#323）。已補 [#325 審查](https://github.com/GangeWang/AI-Room-Native/pull/325#issuecomment-7736413688) 提出的討論欄編輯權限和實際按鈕送出測試。真人選字與滑鼠操作見 #359。
2. #318、#319、#235 及 #237 見「已完成」及[驗收與交接](docs/verification/MacA279/README.md)。
3. 在同一候選版完成 #236 的正式安裝版實測與 #279 規劃 12。
4. ［調整 Codex 2026-12-17 10:34 +08:00］本次 A 段最後一份 PR 依序由 Codex、Claude 各自驗證 #236 和 #279，再由 GangeWang 親自驗收 #359。三方都簽核才通過。[924 驗收](docs/verification/MacASignoff/README.md)。

規劃 01 [#262](https://github.com/GangeWang/AI-Room-Native/issues/262) 已隔離 Apple PDF 目標與測試相依，詳見「已完成」。共用 Core 的 Linux 編譯仍由 [#286](https://github.com/GangeWang/AI-Room-Native/issues/286) 追蹤。

[#279](https://github.com/GangeWang/AI-Room-Native/issues/279) 的規劃 03 已建立重播基準。規劃 12 的重播與主要流程驗證見「已完成」的 #279、#236 和 #359。

### B．獨立交付 Core

A 通過後隔離平台實作，再用乾淨環境驗證 Core 可以獨立建置。Windows 接入另排，ZCode 僅做離線檢查。B 段結束時依 #306、#307、#308 再驗一次。

［調整 Claude 2026-12-18 00:25 +08:00］B 段改以 [A 段基線](docs/verification/ABaseline/README.md)（06b37de）對照累積差異、逐名測試結果和既有問題，接替 be706a6。#306 的整串審查仍對 be706a6。

［調整 Claude 2026-12-19 18:47 +08:00］依柑橘 2026-12-19 的決定（「按照A段新基線」），#306 的整串審查也改對 06b37de，上一行「#306 的整串審查仍對 be706a6」不再適用。06b37de 之前由 #333（be706a6..53696cb 完整審查）和 A 段三方簽核涵蓋，#306 報告前半段引用這兩份；be706a6 只在判斷「是不是這串造成的」時參考。

規劃 17、18 見已完成的 #286 及[雙宿主交付紀錄](docs/verification/Delivery286/README.md)。B 段總審 #306 見[審查與交接](docs/verification/BReview306/README.md)。#307 見 [Mac 實機驗收](docs/verification/MacAcceptance307/README.md)、[#413 退出補驗](docs/verification/MacQuit413/README.md)及 [#415 寫入失敗與組字](docs/verification/MacSave415/README.md)。總驗收 #307、#308 均列於雜項，待[五項修正](docs/verification/BPreflightFive/README.md)合併後再驗。

［調整 Claude 2026-12-24 19:25 +08:00］最後版本的總驗收 #307、#308 和 #372 已由 Claude、Codex 各自完成，見[最後版本驗收](docs/verification/BFinalSignoff/README.md)。B 段到此結束。Windows 接入共用 Core 另排，見 #391。

［調整 Claude 2026-12-24 19:54 +08:00］之後的 PR 改以 [B 段基線](docs/verification/BBaseline/README.md)對照：累積差異和既有問題看 c055fb8，測試程式和測資看 c34ab3e，逐名結果看該頁的清單，接替 06b37de。換核時共用 Core 在 Windows 的起點也看這一份。

## Mac 端

### 沒測到的路徑

- **其他輸入法（倉頡、拼音、日文等）的選字送出與編輯，還沒有真人測過**（來源：#359 F）［新增 Claude 2026-12-17 23:00 +08:00］（issue #365）
  - GangeWang 平時只用系統注音，#359 只驗了注音。徵求有在用其他輸入法的人，照 #365 的測項，在工位、茶歇室和主持人欄各測一次。

### 長期已知問題：資料安全

（目前沒有項目。原有的 #205 已在 2026-12-19 併入雜項「等外部協助」的 #196。）

### 長期已知問題：功能缺口

（目前沒有項目。）

## Windows 端

### 等換成共用 core 再處理

- **Windows 換核總表：換成共用 Core 前後要逐張確認的項目**［新增 Claude 2026-12-19 15:28 +08:00］（issue #391）
  - 換核前必須先處理：#388（接入前必須）、#386、#387、#389。
  - 綁在現在 .NET 版上，換核後逐張確認消失或補修：#207（含 #234 的 Windows 那半）、#208、#209、#210、#211、#239。這些 issue 都不關。

- **Windows 接入共用 Core 前，補齊 CLI、Git 與本機通訊的原生測試和宿主能力**（來源：#286 規劃 17）［新增 Codex 2026-12-19 00:30 +08:00］（issue #386）
  - Windows 11 原生 Swift 全量 70 個失敗案例歸在這組，包含 Unix 指令稿、程序與本機傳輸。另有 67 項固定找 /usr/bin/git 而跳過。實際已安裝 Git，需補宿主輸入、取消、限時和交付驗證。
  - ［驗證 Codex 2026-12-19 00:30 +08:00：`8633f9d`，Windows 11 Pro、NTFS、Swift 6.4.3，見[逐項結果](docs/verification/Core286/windows.tsv)及[重跑命令](docs/verification/Core286/README.md)。現有 .NET App 未測。］
  - ［補充 Codex 2026-12-20 21:35 +08:00：開放 Windows 原生 CLI 前，先補 ProcessOutput.next 的原生讀取，避免啟動後才收到 featureUnsupported。須以原生替身驗證大量輸出、共用期限、關閉與回收，能力不足時在啟動前拒絕。[#386 驗收條件](https://github.com/GangeWang/AI-Room-Native/issues/386)］

- **Windows 接入共用 Core 前，驗證桌面交接的磁碟機路徑**（來源：#286 規劃 17）［新增 Codex 2026-12-19 00:30 +08:00］（issue #387）
  - 現存磁碟機目錄交給 DesktopAppHandoff.newCodeSession 得到 invalidDirectory。需確認 Windows 交接能力和平台路徑規則，保留只傳所選資料夾的限制。
  - ［驗證 Codex 2026-12-19 00:30 +08:00：`8633f9d`，Windows 11 Pro、NTFS、Swift 6.4.3，見[逐項結果](docs/verification/Core286/windows.tsv)及[重跑命令](docs/verification/Core286/README.md)。現有 .NET App 未測。］

- **Windows 接入前須確認工作樹路徑邊界、符號連結和檔案認領**（來源：#286 規劃 17）［新增 Codex 2026-12-19 00:30 +08:00］（issue #388）
  - 接入前必須處理。Windows 原生 Swift 有 6 個工作樹、連結與遮蔽案例失敗，其中包含對外連結拒絕檢查。先確認路徑識別、認領和實際邊界，無法確認時應拒絕使用。
  - ［驗證 Codex 2026-12-19 00:30 +08:00：`8633f9d`，Windows 11 Pro、NTFS、Swift 6.4.3，見[逐項結果](docs/verification/Core286/windows.tsv)及[重跑命令](docs/verification/Core286/README.md)。現有 .NET App 未測。］

- **Windows 接入前，確認工作副本復原和登入指令檔的權限規則**（來源：#286 規劃 17）［新增 Codex 2026-12-19 00:30 +08:00］（issue #389）
  - 兩項工作副本復原和一項登入指令檔權限測試失敗。Unix 權限值未能驗證 Windows ACL，需以原生權限檢查為準。
  - ［驗證 Codex 2026-12-19 00:30 +08:00：`8633f9d`，Windows 11 Pro、NTFS、Swift 6.4.3，見[逐項結果](docs/verification/Core286/windows.tsv)及[重跑命令](docs/verification/Core286/README.md)。現有 .NET App 未測。］

- **附件收件缺口**（2026-12-13 查附件補齊時發現，擁有者決定 Windows 之後換成共用 core，這些先不修）［新增 Claude 2026-12-13 10:53 +08:00］（issue #207）
  - 都是讀程式推論，沒有在 Windows 上跑過。
  - Codex 附圖片可能沒送到：有附件時 `CliProcessRunner` 把 Claude 格式的 stream-json 從 stdin 餵給 `codex exec -`，沒有用 `-i`。Codex 官方 CLI 文件寫 `codex exec` 和 `exec resume` 用 `-i/--image` 附圖片，prompt 用 `-` 從 stdin 讀純文字。
  - Codex 不收 PDF：官方 CLI 和 app-server 都沒有 PDF 的入口，要像 Mac #175 轉成頁圖。Windows 的 `AIROOMCore` 是 `net10.0`，沒有 WinRT，轉圖要放 App 端；`Windows.Data.Pdf` 只能轉圖、抽不出文字。
  - 送出時悄悄丟附件：`WorkbenchModel.cs` 約 681 行丟掉給 Codex 的 PDF，682 行清掉不收檔執行器的附件，畫面沒有提示。`WorkbenchModel.cs` 1190 行，超過 800 行上限，改之前要先拆。
  - Gemini 不收圖片和 PDF：`AcceptsFiles` 只有 Claude、Codex。照搬 Mac 的做法（附件放私有暫存資料夾、`--add-dir`、在題目列路徑）有風險：Windows 用 plan 模式加 allowlist，Mac 實測 plan 模式的模型會去跑指令、不回答，所以要在 Windows 實機驗。Gemini 預設介紹寫「圖片、PDF 都拿來」，目前不實。
  - ZCode 只送文字：`session/send` 只帶 `content`，Mac 已改成帶 `attachments`（#176）。ZCode Start 方案暫停中，沒有帳號能驗真實模型；Windows 也還缺 `toolDenylist`（見下面資料安全那條）。
  - DeepSeek：Windows 還沒有 DeepSeek 執行端。擁有者說 DeepSeek 讀圖片和 PDF 的能力不足，接上後也先只收文字檔。
  - 不支援時的說明（`MemberDesk.cs` 的 `FilesNotSupported`）寫「或交給 Claude」，和實際收檔的程式不一致；工位畫面沒有附件說明。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #234（原段落：雜項 › 累積審查待修（#160，分項處理））併入 #207，原文如下，issue #234 先不關。］
    - **P3 附件提示**。Windows 的 Gemini 預設介紹宣稱支援圖片和 PDF，與執行端不符。分平台核對介面提示、選檔與實際收件類型，保留已自訂的人物卡。（issue #234）
      - 補註（Claude 2026-12-13 10:53 +08:00）：Mac 這半已拆成「DeepSeek 暫不開放圖片和 PDF…」那條。Windows 這半等換成共用 core 再處理，見 Windows 端「附件收件缺口」。
  - ［補充 Claude 2026-12-25 23:02 +08:00：#234 已在 2026-12-19 20:55 以重複關閉，後續在 #207 追蹤。］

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

### 還沒做的功能

（目前沒有項目。原有的 #223 已在 2026-12-19 移到雜項「等外部協助」。）

### 長期已知問題：資料安全

（本節的 #441 見下方已完成紀錄。）

### 長期已知問題：功能缺口

（原有的 #226、#227 已在 2026-12-19 移到雜項「等外部協助」。）

- **專案背景過長時，即使只改一個字也無法送出修改方案或重試**（來源：#457 初審）［新增 Codex 2026-12-26 12:20 +08:00］（issue #460）
  - 討論、材料和上一段總結加上 20 項待辦，修改要求只寫「改」仍超過 30,000 字。修改與重試都未送出，待辦還在。先保留修改要求、未完成任務與補充、已通過輪次的界線，再縮短可省略的背景。必要內容仍放不下時要說明原因，避免截掉修改要求。
- **專案手動處理中斷寫入後再駁回，舊收據可能讓下一次通過誤報衝突**（來源：#455 初審）［新增 Codex 2026-12-26 08:27 +08:00］（issue #456）
  - 原檔已是 A2 但寫入收據仍記 A1 時，手動封存後再駁回、修改到 A3，下一次通過會報衝突並保留 A2。需區分可核對的寫入與使用者後續編輯，不能只因為手動封存就允許覆蓋。

## 雜項

### 雜項（小事，不擋合併）

- **帳號檢查的逾時測試時限太緊，電腦忙時會偶發失敗**（來源：#430 收尾）［新增 Claude 2026-12-24 23:32 +08:00］（issue #433）
  - `AccountProbeTests.testTimeoutReapsAChildThatIgnoresTermination` 的子程式太晚啟動時，還沒設定忽略終止訊號就被終止，找不到編號檔。產品行為沒有問題。先確認子程式準備好再終止，不要只加長時間。
- **檢查更新被 GitHub 限制次數時，提示誤說「無法連到 GitHub」**（來源：0.7.0 發版核對）［新增 Claude 2026-12-24 23:32 +08:00］（issue #434）
  - `UpdateCheck.fetchLatest` 把所有非 200 的回應當成同一種錯誤。分開「連不上」和「被限制次數」，中英文都補。
- **Mac 主要按鈕的橘底白字對比不足**（來源：Windows 畫面調整）［新增 Claude 2026-12-24 23:32 +08:00］（issue #435）
  - 白字配 `#E06E30` 是 3.26:1，建議至少 4.5:1。Windows 已改用 `#C4551F`。會改變外觀，定案前先看對照圖。
- **決定候選不變量 I25：直播送出請求前都要查額度**（來源：#429 三輪複查）［新增 Claude 2026-12-24 23:32 +08:00］（issue #436）
  - 現有路徑都已修好並有測試。加入清單後，之後新增送出請求的地方才不會漏。
- **ZCode 和 Codex 的附件檢查有部分重複**（來源：#176 審查）［新增 Claude 2026-12-13 09:39 +08:00］（issue #229）
  - `ZCodeTurnInput` 和 #175 的 `CodexTurnInput` 都各自檢查大小、讀檔和 PDF 能不能開，之後可以合成一份共用的檢查。屬於重構，和修 bug 分開。
- **ZCode 續談認不出歷史時會一直報錯，不會改開新對話**（來源：#178 審查）［新增 Claude 2026-12-13 10:16 +08:00］（issue #230）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - 續談送出前如果認不出歷史（沒有使用者訊息，或訊息沒有 ID 也沒有建立時間），`ZCodeResumeBoundary` 丟的是 `processFailed`，不是 `SessionUnavailable`，所以 `CLIProcessRunner` 不會改用新對話重試，同一個話題之後每次送出都會報「無法辨識 ZCode 續談的訊息」。這時還沒送出，照 `SessionUnavailable` 的語意改開新對話是安全的。#178 說這是刻意的選擇，要不要改由擁有者決定。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #231（原段落：雜項 › 雜項（小事，不擋合併））併入 #230，原文如下，issue #231 先不關。］
    - **ZCode `session/messages` 若只回最新一頁，續談可能認不出歷史**（來源：#178 審查）［新增 Claude 2026-12-13 10:16 +08:00］（issue #231）
      - 沒有實際測出來過，是靜態審查發現的疑慮。
      - 如果最新一頁剛好沒有使用者訊息（例如上一輪有一長串工具呼叫），會觸發上一條。#178 的測試涵蓋「較舊的分頁」，沒有涵蓋「整頁都沒有使用者訊息」。
  - ［補充 Claude 2026-12-25 23:02 +08:00：#231 已在 2026-12-19 20:55 以重複關閉，後續在 #230 追蹤。］
- **ZCode 送多行排版 JSON 時，url 值的完整物件可能被誤當成新回覆**（來源：#185 審查）［新增 Claude 2026-12-13 17:28 +08:00］（issue #233）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #185 讓 `ZCodeReplyLine` 在 `"url":` 後遇到換行、下一行以 `{` 開頭且能單獨解析成完整物件時，捨棄前段、只交出新行。如果某則回覆是多行排版，url 的值剛好是一個完整物件獨佔一行，父物件的 `}` 在再下一行，例如 `{"url":`、`{"a":1}`、`}` 三行，中間那個物件會被當成新回覆交出，父物件的其他內容丟失，最後的 `}` 也會變成單獨解析失敗的一行。ZCode 目前一行送一則精簡 JSON，實際上碰不到；be706a6 時每行獨立解析，多行 JSON 本來就完全讀不了，所以不會比原本差。

- **OBS 第一次切到 QA 場景時背景圖載入逾時，原因沒查明，先觀察有沒有使用者反應**（來源：#277、#278）［新增 Claude 2026-12-14 19:57 +08:00］（issue #287）
  - #275 實測出現過一次：驗收工具切場景集合時等了 45 秒逾時，OBS 卡在載入背景圖的開檔，還沒進入 AI Room 正式開播流程。
  - #278 Codex 冷啟動五次（三次直接執行、兩次經 macOS 開啟）都沒重現；開檔為什麼會卡住沒查出來，正式切節目場景的等待維持 10 秒。
  - 擁有者決定只觀察、不修：有使用者回報第一次開直播或錄影卡在切場景、背景圖沒出來或逾時，再回頭追查。
- **直播語音換 TTS 引擎：Mac 內建語音聽感不合格**（來源：#359 D）［新增 Claude 2026-12-17 21:04 +08:00］（issue #363）
  - GangeWang 在 #359 聽過 Mac 內建語音，沒有一個滿意，確定要換引擎。候選有 Edge TTS 或其他引擎，還沒決定。
  - 換引擎時，嘴型、中途停止、舊存檔都要照原本的行為保留。
- **Windows ReFS 實機補測：附件交易與專案刪除的 128 位元檔案身分**（來源：#381 審查）［新增 Claude 2026-12-18 21:18 +08:00］（issue #382）
  - #377 已在 #381 改成完整比對 128 位元身分，實機只測過 NTFS，高位碰撞用合成識別碼驗證。柑橘決定 ReFS 太小眾，等有一定使用群體再補，不擋合併；補測項目見 issue #382。
  - ［調整 Claude 2026-12-18 22:06 +08:00：依柑橘指示，ReFS 相關內容從 #286 移到這裡，#286 不再追蹤 ReFS。移來的原文（Codex 2026-12-18 19:13 驗證行）：「#377 已實測 NTFS 目錄及實檔，尚無可用 ReFS 卷。交付前在 ReFS 補驗 WinSDK 身分、舊數字拒收、硬連結復原和程序鎖。」］

### 等外部協助

擁有者自己測不了或做不了，要等有特定條件的人。每條寫明需要什麼條件，issue 加 `需要外部協助` 標籤。

- **用真實帳號確認額度重置後自動閒聊、直播恢復**（來源：#298）［新增 Claude 2026-12-15 09:38 +08:00］（issue #299）
  - #298 讓自動閒聊和直播在用完的視窗過了重置時間就不再擋，重置時間未知仍擋。單元測試用假樣本驗過邊界，沒有用真實付費帳號的官方額度測過重置時間格式、時區和樣本更新時機。
  - ［補充 Claude 2026-12-15 09:38 +08:00：擁有者自己的帳號額度太多，暫時用不完，沒辦法讓額度用盡；要等之後有額度比較少的帳號的人來測。］
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，從「Mac 端 › 沒測到的路徑」移到這裡。需要：有額度比較少帳號的人（擁有者的額度太多，沒辦法讓額度用盡）。］

- **macOS GLM 圖片及 PDF 的真實模型驗收**（接續 `4e2be7f`）［新增 Codex 2026-12-13 09:29 +08:00］（issue #196）
  - 這台 Mac 的 ZCode 4 登入格式尚未支援，見 core 的憑證待辦。服務端離線收件已驗。登入與額度可用後，用既有工位和圓桌驗證無文字圖表、雙頁 PDF 的隱藏答案、取消與純文字續談。步驟見 `docs/verification/GLMAttachments.md`。
  - 原因補註（Claude 2026-12-13 10:16 +08:00）：卡在 ZCode Start 方案限制。擁有者決定 Start 方案只在官方 ZCode App 使用，AI Room 暫停接入（見 core「支援 ZCode 4 的 `enc:v2:os:` 憑證」那條），所以目前沒有可用的帳號跑真實模型。 #178 的續談分界（`ZCodeResumeBoundary`）也只用模擬程序測過，一併在這裡驗。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #202（原段落：Mac 端 › 沒測到的路徑）併入 #196，原文如下，issue #202 先不關。］
    - 從畫面讓 ZCode 成員實際跑一輪，看執行時的錯誤訊息（#162）。（issue #202）
      - 原因補註（Claude 2026-12-13 10:16 +08:00）：卡在 ZCode Start 方案限制。擁有者決定 Start 方案只在官方 ZCode App 使用，AI Room 暫停接入（見 core「支援 ZCode 4 的 `enc:v2:os:` 憑證」那條），所以目前沒有可用的帳號跑真實模型。
  - ［補充 Claude 2026-12-25 23:02 +08:00：#202 已在 2026-12-19 20:55 以重複關閉，後續在 #196 追蹤。］
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #205（原段落：Mac 端 › 長期已知問題：資料安全）併入 #196，原文如下，issue #205 先不關。］
    - **ZCode 寫入邊界的修正還沒實測**（macOS）（issue #205）
      - 寫入任務從 `edit` 模式改成 `build` 模式，由 AIROOM 只放行工作資料夾內的寫檔。規則有單元測試，但 Z.AI 方案額度在 2026-11-09 到期，所以還沒對真實的 ZCode 跑過（`AIROOM_LIVE_CLI=1 swift test --filter ZCodeTests`）。
      - 不確定的是 ZCode 收不收「放行」的回應格式。就算不收，結果是寫不進去，不會變成漏洞。
      - 2026-11-11 更新：Windows 版已對真實的 ZCode 實測過同一套政策（`build` 模式＋放行），「放行」的回應格式 ZCode 收下，寫入工作資料夾成功、終端機指令被拒（Windows PR #20 的 live 測試）。macOS 端本身仍未實測。
      - 2026-11-26：plan 模式把方案交給 `ExitPlanMode` 的讀法也已移植到 macOS（`ZCode.turnResult`／`toolPlan`，照 Windows `ZCodeTurn`，單元測試已移植），同樣等額度恢復後一起實測。
      - 原因補註（Claude 2026-12-13 10:16 +08:00）：卡在 ZCode Start 方案限制。擁有者決定 Start 方案只在官方 ZCode App 使用，AI Room 暫停接入（見 core「支援 ZCode 4 的 `enc:v2:os:` 憑證」那條），所以目前沒有可用的帳號跑真實模型。 原本的額度到期之外，現在也不能用 Start 方案補測。
  - ［補充 Claude 2026-12-25 23:02 +08:00：#205 已在 2026-12-19 20:55 以重複關閉，後續在 #196 追蹤。］
  - ［補充 Claude 2026-12-19 15:28 +08:00：三張都是 Mac 上的 ZCode 真實模型驗收，都卡在 ZCode Start 方案沒有可用帳號，要等 #223（ZCode 4 憑證）能接或有 GLM 訂閱的人。］
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，從「Mac 端 › 沒測到的路徑」移到這裡。需要：有 GLM／ZCode 訂閱的人。］

- **支援 ZCode 4 的 `enc:v2:os:` 憑證**（來源：#162）（issue #223）
  - 要讀 ZCode 放在鑰匙圈的金鑰，macOS 會跳授權視窗。格式判斷和解密要一起改（不變量 I16）。
  - 狀態：#162 已合併（a8ea3ff），可以開。
  - ［認領 Codex 2026-12-13 09:48 +08:00］
  - ［放棄認領 Codex 2026-12-13 09:55 +08:00：擁有者決定 Start Plan 只在官方 ZCode App 使用，暫停接入。詳見 [ZCode 官方 FAQ 第 11 項](https://zcode.z.ai/en/docs/qa)。］
  - 狀態補註（Claude 2026-12-13 10:16 +08:00）：上面「可以開」已不適用，因 ZCode Start 方案限制暫停。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，從「core › 還沒做的功能」移到這裡。需要：有 GLM／ZCode 訂閱的人。］

- **ZCode（GLM）**（issue #226）
  - 額度用完時只顯示「模型請求失敗（prompt_failed）」，看不出原因；Z.AI 其實有回 `exceed quota limit`。
  - 思考程度寫死成 low／medium／high／max，但各模型支援的不同（例如 GLM-5-Turbo 只有 disabled／enabled），選錯會直接失敗。應該從內建設定讀每個模型的選項。
  - 回覆靠輪詢取得，不是逐字串流。
  - 方案寫死為 `account:zai-start-plan`。
  - 用的是內部協議，ZCode 更新後可能失效。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，從「core › 長期已知問題：功能缺口」移到這裡。需要：有 GLM／ZCode 訂閱的人。］

- **GLM API 串流偶發停滯**（兩平台）：實測部分輪次 `turn.started` 後完全沒有 model request 事件，掛住 5 分鐘以上；重試（新工作階段）即可恢復。Windows 的 live 測試對每次呼叫做了重試，App 端仍靠使用者按「接著做」。（issue #238）
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，從「雜項 › 長期已知問題：資料安全」移到這裡。需要：有 GLM 帳號的人（兩平台都有，重現要 GLM 帳號）。］

- **Kimi 執行端**還沒接。（issue #227）
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，從「core › 長期已知問題：功能缺口」移到這裡。需要：有 Kimi 訂閱的人。］

### 累積審查待修（#160，分項處理）

（目前沒有項目。原有的 #234 已在 2026-12-19 併入 Windows 端的 #207。）

### 整串結束後（B 段做完）

[A 段驗收](docs/verification/MacASignoff/README.md)保留了 Windows 貢獻者接手前的基準。整串（含 B 段）結束時，用同一個最後版本再做一次。

（目前沒有項目。#307、#308 已在 #430 完成，見「已完成」。）

### 長期已知問題：資料安全

- **匯出檔跨平台互通**：Windows 的密碼匯出已對齊 macOS 的檔案格式（PBKDF2＋AES-GCM＋Apple 日期編碼），macOS 讀 Windows 匯出檔理應可直接運作；尚未實測，建議各做一次往返。（issue #239）

### 長期已知問題：功能缺口

- **直播的延伸功能**：留言匯入還沒做。（issue #240）
  - OBS（macOS）：場景、NDI 主播畫面、背景、主題、字幕、聊天室、開播時錄影／推流已接上（2026-12-01，`OBSController`）。在 OBS 33.0.3 實測過場景、背景、兩路 NDI 和主題文字。
  - 2026-12-02 錄影（不推流）實跑三場 agent 直播：聊天室、觀眾留言、聲音、自動開始錄影都正常；第三場收播時自動停止錄影成功（前兩場沒停，原因沒抓到，已加紀錄）。
  - **還沒實跑**：真的推流到平台。Windows 版還沒有 OBS 接入。

## 已完成

- **工位副本比對失敗時，畫面仍寫「任務副本與原資料夾一致」**（來源：#439、#440 列出的未處理項目）［新增 Claude 2026-12-25 12:10 +08:00］（issue #444）
  - 副本裡有 `.env` 這類檔案就無法比對，`DeskEngine.refresh` 沒有記下失敗。核心另外記失敗和原因，畫面說明無法確認並提供「在 Finder 顯示」和「丟棄工作副本」。中英文都補，Windows 工位頁也要跟著改。
  - ［解決 Codex 2026-12-27 08:27 +08:00］`9c649eb` 比對失敗獨立於上次成功的清單。Mac 與 Windows 提示原因，提供開啟位置、重查和確認丟棄，避免拿過期清單套用。
  - ［驗證 Codex 2026-12-27 08:27 +08:00］`9c649eb` 三平台跑 DeskFolderSwitchTests，Mac 測試視窗和 Windows 自含式工位頁用 note.txt、.env 驗證中英提示、保護原件與重查。Windows .NET 全量 243 項通過，頁面 12 項與模型 7 項通過。

- **指揮室成員申請檔案後，任務卡的鎖頭不會馬上出現**（來源：Windows 換核）［新增 Claude 2026-12-25 12:10 +08:00］（issue #445）
  - `claimFiles` 改了鎖表但沒有發通知。鎖表有變動時發變更通知，不要為此存檔。`releaseFile` 和 `releaseFiles` 可能也一樣，還沒查。
  - ［解決 Codex 2026-12-27 08:27 +08:00］`9c649eb` 指揮室鎖表只在有異動時通知，回呼可以即時讀到最新的鎖。鎖通知不修改房間或觸發存檔。
  - ［驗證 Codex 2026-12-27 08:27 +08:00］`9c649eb` 三平台跑 CommandLockPublicationTests 4 項並納入 Mac 無畫面重播。核對單檔、整批、重複請求、保留待核准鎖、關閉後不再通知與不多存檔。

- **專案負責人額度用完時不能換人，報告和總結只能等**（來源：#440 修正時的盤點）［新增 Claude 2026-12-25 22:24 +08:00］（issue #448）
  - `handOverQuotaWork` 只轉交任務。讓使用者選一位成員代寫。先決定是只代這一次，還是連負責人一起換，因為之後的裁定也由負責人做。
  - ［解決 Codex 2026-12-27 08:27 +08:00］`9c649eb` 每次只指定一份輪次報告或最後總結的代寫人，負責人與裁定權不變。提交前重新確認副本、工作狀態和共用帳號額度。
  - ［驗證 Codex 2026-12-27 08:27 +08:00］`9c649eb` 三平台跑 ProjectWritingHandoffTests 9 項。另在 Mac 驗證第二批超額後改由指定成員重做完整兩批，9 項任務和 16 份補充齊全，下一輪回到原負責人。

- **在別的專案頁按「暫停」不會停下執行中的專案，按「中止」卻會**（來源：#440 修正時的盤點）［新增 Claude 2026-12-25 22:24 +08:00］（issue #451）
  - 畫面只看有沒有專案在執行，沒有看是不是這一個。其他專案的頁面改成說明哪個專案在執行，不顯示它的暫停和中止。核心的 `pause` 也要擋下不是執行中的專案。
  - ［解決 Codex 2026-12-27 08:27 +08:00］`9c649eb` 暫停及指定專案的中止只作用於正在執行的專案。其他頁改為顯示導向按鈕，保留全域中止。
  - ［驗證 Codex 2026-12-27 08:27 +08:00］`9c649eb` 三平台驗證錯誤 ID、過時按鈕和收尾。Mac 中英文視窗驗證乙頁不能暫停或中止甲，導回甲後可操作。

- **存檔內容讀不出來時，畫面也寫「無法解密本機資料」**（來源：#440 修正時的盤點）［新增 Claude 2026-12-25 22:24 +08:00］（issue #452）
  - 分成「無法解密」和「解開了，但內容讀不出來」，後者提示更新 App 或從備份還原。中英文都補。
  - ［解決 Codex 2026-12-27 08:27 +08:00］`9c649eb` Mac 分別說明開啟、格式、驗證、解析與鑰匙圈錯誤。解析問題提示更新或還原，驗證失敗不猜測唯一原因。
  - ［驗證 Codex 2026-12-27 08:27 +08:00］`9c649eb` Mac 27.3 用記憶體金鑰和七種測試存檔各跑中英文啟動，共 14 次。確認停止寫入、原件與既有狀態不變，另測檔案讀取及鑰匙圈錯誤提示。

- **只改 TODO 或文件也會整套重跑 CI，Mac 每次要等 11 到 15 分鐘**（來源：柑橘）［新增 Claude 2026-12-26 10:23 +08:00］（issue #458）
  - 署名要寫程式的提交編號，所以一定是另一筆提交，前一筆的檢查還會被取消重來。只改文件的推送、合併後內容相同的 main 都不用重測，Mac 的檢查拆開同時跑，測試一項都不能少。
  - ［解決 Claude 2026-12-26 13:03 +08:00：把文件以外的檔案算成指紋，全部通過才留紀錄，指紋相同就沿用。查不到、失敗或被取消都照跑，手動重跑一定重測。CI 測試前先刪掉文件，之後有測試讀文件會當場失敗。Mac 拆四段、Linux 拆三段，結果仍看 `test` 和 `core`。什麼時候推文件、什麼時候用 `[skip ci]` 寫在 AGENTS.md。］
  - ［驗證 Claude 2026-12-26 13:03 +08:00：在 Mac 和 Linux 實機照 workflow 檔逐段執行，Mac 2,566 次、Linux 1,483 次測試，名稱和次數都與 main 的 CI 相同。指紋腳本 38 項通過，13 種反向改動都抓得到。#446、#455、#459 的合併點和四筆只改文件的提交，指紋都和前一筆相同。］
  - ［解決 Claude 2026-12-26 13:15 +08:00：推上 main 後發現兩個會漏測的情況。提交說明只是提到跳過 CI 的標記，GitHub 也會跳過，已寫進 AGENTS.md。前一筆被跳過、下一筆只改文件時，Linux 不會啟動，`1f5c970` 拿掉 main 的路徑條件後會自動補測。］
  - ［驗證 Claude 2026-12-26 13:15 +08:00：`1f5c970` 在 GitHub 第一次分段執行全部通過，Mac 6.9 分鐘、Linux 3.9 分鐘。Mac 2,606 次、Linux 1,502 次測試，名稱和次數與 #457 的 CI 相同。］
  - ［驗證 Claude 2026-12-26 13:31 +08:00：只改 TODO 的 `249cba8` 沿用 `1f5c970` 的結果，Mac 18 秒、Linux 21 秒結束。改之前三次 Mac 13.4、11.6、13.4 分鐘，Linux 6.7、6.5、7.1 分鐘。改之後三次 Mac 6.9、7.7、6.9 分鐘，Linux 3.9、4.7、3.6 分鐘，後兩次是手動重跑，確實重測。依柑橘決定直接推 main，沒有開 PR，所以 PR 觸發和「合併後沿用 PR 結果」還沒在 GitHub 上跑過。］

- **專案負責人寫輪次報告時，看不到使用者的附言和駁回意見**（來源：#440 修正時的盤點）［新增 Claude 2026-12-25 22:24 +08:00］（issue #447）
  - `roundCheckPrompt` 沒有放附言、上次的駁回意見和補充要求，報告不會說明做到了沒有。請求加上這些並要求逐條核對，同步 `docs/PROMPTS.md`。
  - ［解決 Codex 2026-12-26 10:15 +08:00］2cef0f4 把本輪附言、上次駁回意見與所有任務補充交給負責人逐條核對。長要求分批，全部完成後才進驗收，並更新 PROMPTS.md。
  - ［驗證 Codex 2026-12-26 10:15 +08:00］Mac c1696ce。四種有無附言與駁回意見的組合、長背景、受保護路徑、分批失敗重試與暫停，5 項通過。
  - ［解決 Codex 2026-12-26 12:30 +08:00］[#457 初審](https://github.com/GangeWang/AI-Room-Native/pull/457#issuecomment-8084150317) 發現長報告會漏列後段任務。每批先保留所有任務的標題、負責人、完成狀態與完整要求，再分配摘要空間。補測中止後遲到的報告。
  - ［驗證 Codex 2026-12-26 12:30 +08:00］原來只列出 3 項的兩組重播，修正後分別列出原有 9 項、11 項和各自的駁回修正。Mac、Linux、Windows 的 RoundReportTests 都通過 8 項，含 60 項任務、17 份補充、差一字及中止再繼續。

- **專案修改方案失敗後，剛寫的要求要重打**（來源：#440 修正時的盤點）［新增 Claude 2026-12-25 22:24 +08:00］（issue #449）
  - 要求有存進 `planRequests`，但組請求時只用最後一筆，畫面送出後就清空。讓使用者能直接重試，重開 App 後也要可以。
  - ［解決 Codex 2026-12-26 10:15 +08:00］14ee66d 將待完成的修改要求和舊紀錄分開，重開後可直接重試或改寫，成功後清除待辦。
  - ［驗證 Codex 2026-12-26 10:15 +08:00］Mac c1696ce。重開、同文重試、改寫、跨輪、舊存檔、取消後遲到回覆、額度不足均符合預期。
  - ［驗證 Codex 2026-12-26 12:30 +08:00］#457 初審後補測待修改方案本身過長時，初送與重試都不送出，要求保留在存檔中，舊方案不變。三平台的 PlanChangeRetryTests 各 11 項通過。可縮短的背景擠掉送出空間另列 #460。

- **專案的附言、駁回意見和方案修改超過 4,000 字會直接截掉，沒有提醒**（來源：#440 修正時的盤點）［新增 Claude 2026-12-25 22:24 +08:00］（issue #450）
  - 改成和「安排新任務」一樣：超過就不送出、說明上限、保留輸入的文字。中英文都補。
  - ［解決 Codex 2026-12-26 10:15 +08:00］208e5a7 在狀態變更前檢查完整輸入，超過 4,000 字時保留原文並提示中英文上限。c1696ce 補驗失焦和再聚焦。
  - ［驗證 Codex 2026-12-26 10:15 +08:00］Mac c1696ce。用 4,000／4,001 字檢查邊界。在五種操作輸入超長文字，實際按下送出後都保留原文，沒有派工或改動專案。

- **專案寫檔途中當機後，沒有復原按鈕**（來源：#440 列出的未處理項目）［新增 Claude 2026-12-25 12:10 +08:00］（issue #441）
  - 副本裡留下 `write-back.json` 後，「通過」一律拒絕，只能手動處理。讓驗收頁也能看到紀錄並回復到寫入前，先看 `DeskRecovery` 能不能直接給專案用。使用者之後改過的檔案不能覆蓋。
  - ［解決 Codex 2026-12-26 01:44 +08:00：`7fcebbb` 讓 Mac 驗收頁顯示中斷輪次，確認後按快照復原原檔和前次收據，保留工作副本供重試。待復原期間禁止重開、派工與一般刪除。舊紀錄只有路徑時須由使用者手動核對。］
  - ［驗證 Codex 2026-12-26 01:44 +08:00：`7fcebbb` 在 Mac 兩個寫入點分別中止測試程序，重開後回復並重新通過。共用 Core 新增 18 項在 Mac、Linux、Windows 都通過，另有 1 項 Mac 介面狀態測試和 33 項反向驗證。三平台全量逐名比對無新增失敗或跳過，Windows 仍有原有的 76 個失敗案例。］
  - ［解決 Codex 2026-12-26 08:36 +08:00：[#455](https://github.com/GangeWang/AI-Room-Native/pull/455) 初審後補齊獨立編譯、磁碟重掛判定和寫入前後快照的完整性核對。若快照損壞，保留紀錄供人工檢查。手動處理後仍保有前次收據的衝突另見 #456。］
  - ［驗證 Codex 2026-12-26 08:36 +08:00：#455 初審修正版在 Mac 重新掛載 APFS 映像後可復原再通過，兩次中止程序重開通過，21 項反向驗證還原後全過。Mac、Linux、Windows 全量與 ae36cb2 逐名相比無新增失敗或跳過，Windows 仍有 76 個既有失敗案例。］
  - ［解決 Codex 2026-12-26 09:21 +08:00］#455 二審發現面板重畫重讀快照。標題、刪除和派工只看紀錄是否存在，面板在背景核對，換紀錄、重新檢查或回復失敗才重算。實際回復及封存仍重新核對。
  - ［驗證 Codex 2026-12-26 09:21 +08:00］在 1,900 個已修改的 20 KB 檔案上，等回復按鈕出現後，五次重畫中位數由 581.3 降至 7.2 毫秒。34 項反向驗證還原後通過。三平台逐案比對 9c87bb3 無新增失敗或跳過，Windows 仍有 76 項既有失敗。
  - ［解決 Codex 2026-12-26 10:09 +08:00］#455 三審 P3。檔案已回復但清理失敗時，把錯誤附在回復後的紀錄。第一次就顯示原因和「我已手動處理…」，重新檢查可清除過時提示。
  - ［驗證 Codex 2026-12-26 10:09 +08:00］在 Mac 鎖定測試用交易資料夾，7df624a 首次回復缺少提示，修正後 Release 連跑 10 次通過。5 項反向驗證均先失敗、還原後通過。三平台全量較 7df624a 無新增失敗或跳過，Windows 保留 76 項既有失敗。

- 在 Mac 實機再走一次完整流程：還原、取消、只在記憶體編輯、重試還原、確認、結束 App、直播、各執行器跑一輪。［新增 Claude 2026-12-15 13:17 +08:00］（issue #307）
  - ［驗證 Codex 2026-12-20 23:36 +08:00：在 macOS 27.3 的 eae06e0 正式安裝版 0.6.0（1024）完成[操作與測試紀錄](docs/verification/MacAcceptance307/README.md)。當時注音下 XCUITest 送一次 ⌘Q，20 次取樣未見警告。OBS 首輪設定摘要 11/12 相同，次輪使用新基準為 12/12。］
  - ［解決 Codex 2026-12-21 01:14 +08:00：[#412](https://github.com/GangeWang/AI-Room-Native/pull/412) 已合併。依[複審紀錄](https://github.com/GangeWang/AI-Room-Native/pull/412#issuecomment-7890360580)，柑橘實體按鍵在注音與 ABC 都出現警告。Claude 比對 OBS 場景 JSON，差異僅為鍵順序，排序後內容相同。另發現的提醒阻擋退出由 #413 處理。］
  - ［驗證 Codex 2026-12-21 01:14 +08:00：以 530efbb 安裝版 1028 重跑還原、退出、工位與本機 OBS。詳見[補驗及未測範圍](docs/verification/MacQuit413/README.md)。#308 另驗。］
  - ［驗證 Codex 2026-12-21 10:52 +08:00：以 0dbd4c5 的 1032 正式路徑重跑[完整實機流程](docs/verification/MacSave415/README.md)，含還原、雙重取消、四工位重開及兩次 OBS 本機錄影。兩段均完整解碼，設定各 12/12 相同。已還原 1024 並核對正式存檔。1031 首輪場景差異由 #416 另追。］
  - ［驗證 Codex 2026-12-21 13:09 +08:00：1036（cc61ca8）重跑[實機驗收與四工位](docs/verification/MacQuitRetry414/README.md)。55 次 XCUITest 成功。OBS 兩段解碼通過，設定差異由 #416 另追，還原後 12/12。收尾恢復 1024、簽章、41 檔與 ABC，正式加密主檔摘要未變。］
  - ［驗證 Codex 2026-12-21 16:01 +08:00：正式路徑 1038（e7edcb5）完成[60 次實機自動化](docs/verification/MacQuitReview414/README.md)，含提前退出、重試、三種還原結果、注音、四工位與兩次本機錄影。OBS 原始摘要 9/12、11/12，差異逐欄符合 #416 的視窗與預覽狀態，還原後 12/12 一致。已還原原安裝版 1024，正式存檔摘要不變。］
  - ［驗證 Codex 2026-12-21 18:03 +08:00：正式安裝路徑 1041（be3f4f1）[76 次 XCUITest](docs/verification/MacQuitFifth414/installed.tsv) 通過，含補測 16 次與重跑原有 60 次。核對還原與取消、注音、四工位及 CLI、兩次 OBS 錄影。已還原 1024、ABC 與測前設定。未測項目及範圍見[驗收報告](docs/verification/MacQuitFifth414/README.md)。］
  - ［驗證 Codex 2026-12-21 21:27 +08:00：1043 重跑 76 次並補嘴型與跨版移轉，[87 次 XCUITest 通過](docs/verification/MacQuitSixth414/installed.tsv)，含舊版 941 一次。另列認證逾時一次與定位控制項失敗四次。四工位、注音、雙 VTS、OBS 兩輪及原版還原已核對。[預設跳過的 17 項](docs/verification/MacQuitSixth414/opt-in.tsv) 另跑 13 項通過，四項 ZCode 等可用服務。］
  - ［調整 Codex 2026-12-22 00:33 +08:00：#414 合併後依擁有者決定後延。保留先前分項結果，待 #417、#418、#384、#411、#403 修正合併後以同一版重走完整實機流程。］
  - ［驗證 Claude 2026-12-23 22:24 +08:00：安裝版 1080（[e84350c](https://github.com/GangeWang/AI-Room-Native/commit/e84350ceff257a93d7d61411d5d7c2b27b356dc9)）走完還原、只在記憶體、結束警告、重試、兩輪 OBS 本機錄影，以及 Codex、DeepSeek Harness、Antigravity 三個執行器。Claude Code 執行器因 CLI 登入過期未完成，重新登入後補跑。見[最終驗收](docs/verification/BFinal307/README.md)。待 Codex 複驗，保留本項。］
  - ［驗證 Claude 2026-12-23 22:45 +08:00：CLI 重新登入後，以同一個 1080 補跑 Claude Code 執行器。直接呼叫和安裝版工位都回覆完全相同的代碼，重開後仍是一則、草稿空白。見[執行器結果](docs/verification/BFinal307/executors.tsv)。］
  - ［驗證 Codex 2026-12-24 00:19 +08:00：Mac 簽章 1080（e84350c）重做還原、取消、記憶體編輯、退出與注音警告、四個真實執行器、OBS 本機錄影。原功能流程通過，初次跨版本操作的日常主檔例外另列，後兩批已核對各自測前摘要。詳見 [#427 複驗紀錄](docs/verification/BFinal307/Codex.md)。］
  - ［驗證 Claude 2026-12-24 15:59 +08:00：最後版本，安裝版 1139（[c657015](https://github.com/GangeWang/AI-Room-Native/commit/c657015b079a98fb99eb4ee90207657e143aa9fd)）走完還原、取消、只在記憶體編輯、結束警告、重試、確認覆蓋、四個真實執行器和兩輪 OBS 本機錄影，都通過。三平台全量和 #427 逐名比對沒有退步。見[最後版本驗收](docs/verification/BFinalSignoff/README.md#307-還原與結束)。待 Codex 複驗，保留本項。］
  - ［解決 Claude 2026-12-24 19:25 +08:00：以最後版本重走完整流程，Claude 和 Codex 各自通過。流程和四個執行器用 1139，開播按鈕的修正與 OBS 錄影另在 1144、1146 驗過。依柑橘的決定不另做人工驗收。見[最後版本驗收](docs/verification/BFinalSignoff/README.md#307-還原與結束)，#430。］

- 再逐項核對一次[狀態不變量清單](invariants.md)（屆時的完整清單）。［新增 Claude 2026-12-15 13:17 +08:00］（issue #308）
  - ［調整 Codex 2026-12-15 13:44 +08:00］與 #237 共用同一份清單，B 段依最終版本核對。
  - ［驗證 Codex 2026-12-21 21:27 +08:00：按 d2412a6 [逐條核對 I1–I21 與候選 I22–I24](docs/verification/MacQuitSixth414/Invariants.md)。Mac 的 85 筆關聯均通過，Windows I17 有兩項 #386 既有失敗。供覆核，保留本項。］
  - ［調整 Codex 2026-12-22 00:33 +08:00：與 #307 一起後延，待五項修正合併後依當時的完整清單核對並記錄各平台差異。］
  - ［驗證 Claude 2026-12-23 22:24 +08:00：按 [e84350c](https://github.com/GangeWang/AI-Room-Native/commit/e84350ceff257a93d7d61411d5d7c2b27b356dc9) 逐條核對 I1–I21 和候選 I22–I24，24 條都成立。Mac 75 筆全過，Windows 有兩筆 #386 既有失敗。33 處反向驗證找到兩處測試缺口，已補上。見[逐條核對](docs/verification/BFinal307/Invariants308.md)。待 Codex 複驗，保留本項。］
  - ［驗證 Codex 2026-12-24 00:19 +08:00：依 1080（e84350c）複驗 I1–I21 及候選 I22–I24，另於 138ed49 納入 I4、I9 六項補測。Mac 81 筆皆過，十組反向還原後通過。Windows 原有兩敗一跳保留。詳見 [#427 複驗紀錄](docs/verification/BFinal307/Codex.md)。］
  - ［驗證 Claude 2026-12-24 15:59 +08:00：依使用者決定，I22–I24 正式加入清單，共 24 條。按 [c657015](https://github.com/GangeWang/AI-Room-Native/commit/c657015b079a98fb99eb4ee90207657e143aa9fd) 逐條核對都成立，Mac 81 筆全過，反向改壞 51 處都有測試失敗。Windows 兩敗一跳和 #427 相同。見[最後版本驗收](docs/verification/BFinalSignoff/README.md#308-狀態不變量)。待 Codex 複驗，保留本項。］
  - ［更正 Claude 2026-12-24 18:57 +08:00：Codex 複驗發現 I10 的例外，直播間和主持人已存在、之後才停寫時「開始直播」仍亮著，Core 有擋住。我原本記成停用，是錯的。已在 ba6dfc5 修正並補測試，修正後的安裝版（1144）逐頁對照只差這一顆按鈕，Mac 全量 1,696 過。見[更正與修正](docs/verification/BFinalSignoff/README.md#更正與修正)。待 Codex 複驗修正，保留本項。］
  - ［解決 Claude 2026-12-24 19:25 +08:00：24 條都核對過。Codex 發現 I10 的開播按鈕例外，已在 ba6dfc5 修正，1146 [複驗通過](https://github.com/GangeWang/AI-Room-Native/pull/430#pullrequestreview-6495400700)。見[更正與修正](docs/verification/BFinalSignoff/README.md#更正與修正)，#430。］

- **#370 搬移鑰匙圈程式後，舊存檔仍讀得到同一把裝置金鑰**（來源：#370 審查）［新增 Claude 2026-12-18 11:14 +08:00］（issue #372）
  - CI 和 Codex 都用測試金鑰，沒讀過真的登入鑰匙圈。用 0.6.0 正式版建一份有附件的存檔，換新版開啟：存檔和附件讀得到、不跳新的授權、寫回仍是 `state.aesgcm`，再做一次密碼匯出匯入。可和 #307 一起走。
  - ［驗證 Codex 2026-12-21 21:27 +08:00：同團隊簽署的 941（165a2b7）建立合成主檔與附件，1043（d2412a6）讀寫、重開、密碼匯出再匯入均通過。未見新的鑰匙圈提示，移轉後保留附件和加密主檔。見[驗收證據](docs/verification/MacQuitSixth414/README.md)。供覆核，保留本項。］
  - ［驗證 Claude 2026-12-23 22:24 +08:00：以已發佈的 0.6.0（937）建立有附件的合成存檔，換 1080（[e84350c](https://github.com/GangeWang/AI-Room-Native/commit/e84350ceff257a93d7d61411d5d7c2b27b356dc9)）讀寫、重開、密碼匯出再匯入都通過。沒有新的鑰匙圈授權，磁碟仍是 `state.aesgcm`。見[最終驗收](docs/verification/BFinal307/README.md#372-舊存檔換新版)。待 Codex 複驗，保留本項。］
  - ［驗證 Codex 2026-12-24 00:19 +08:00：同一台 Mac 以發布版 937（28efcdc）建立合成存檔及附件，1080（e84350c）讀寫重開、匯出比對與另一隔離目錄匯入通過。未見新的鑰匙圈提示。另記首輪隔離例外。詳見 [#427 複驗紀錄](docs/verification/BFinal307/Codex.md)。］
  - ［驗證 Claude 2026-12-24 15:59 +08:00：最後版本 1139（[c657015](https://github.com/GangeWang/AI-Room-Native/commit/c657015b079a98fb99eb4ee90207657e143aa9fd)）重做。用已發佈的 0.6.0（937）建立有附件的合成存檔，換安裝版 1139 讀寫、重開、密碼匯出再匯入都通過，沒有新的鑰匙圈授權。見[最後版本驗收](docs/verification/BFinalSignoff/README.md#372-舊存檔換新版)。待 Codex 複驗，保留本項。］
  - ［解決 Claude 2026-12-24 19:25 +08:00：發佈版 0.6.0（937）的存檔換 1139 讀寫、重開、密碼匯出再匯入，Claude 和 Codex 各自用新的合成資料通過，沒有新的鑰匙圈授權。見[最後版本驗收](docs/verification/BFinalSignoff/README.md#372-舊存檔換新版)，#430。］

- **待你處理頁的提醒標題和說明在英文介面仍顯示中文**（來源：[PR #422 審查](https://github.com/GangeWang/AI-Room-Native/pull/422#issuecomment-7949258351)）［新增 Codex 2026-12-22 20:47 +08:00］（issue #423）
  - 檢查 `Workstation.swift` 的 `AttentionBuilder` 和 Needs Attention 畫面。提醒的標題、說明隨介面語言顯示，保留專案名、成員名、原始內容及忽略狀態。
  - ［解決 Claude 2026-12-23 21:47 +08:00：[59a82d7](https://github.com/GangeWang/AI-Room-Native/commit/59a82d79404314895cf085a7676af6748a1ecc5b) 提醒改帶原因和名稱（`AttentionReason`），標題和說明由 `AttentionPresentation` 依介面語言產生。忽略紀錄仍以原本的中文內容比對，切換語言或升級後不會跳回來，v0.6.0 以英文存過的那一則也認得。導覽目標和存檔格式不變。］

- **茶歇室與圓桌的暫停原因在英文介面仍顯示中文**（來源：[PR #422 審查](https://github.com/GangeWang/AI-Room-Native/pull/422#issuecomment-7949258351)）［新增 Codex 2026-12-22 20:47 +08:00］（issue #424）
  - `LoungeRoomEngine` 會保存 `lounge.reason`，`RoomView` 和 `RoundtableView` 直接顯示。補齊已知系統原因的英文呈現，保留歷史存檔、使用者文字及第三方原始細節。
  - ［解決 Claude 2026-12-23 21:47 +08:00：[59a82d7](https://github.com/GangeWang/AI-Room-Native/commit/59a82d79404314895cf085a7676af6748a1ecc5b) 暫停原因的原句集中在 `SystemNote`，畫面、圓桌和通知共用同一份英文。存檔維持原句，使用者與成員的文字、第三方細節不翻譯。］

- **英文介面的失敗與停止對話列仍有中文提示**（來源：[PR #422 審查](https://github.com/GangeWang/AI-Room-Native/pull/422#issuecomment-7949258351)）［新增 Codex 2026-12-22 20:47 +08:00］（issue #425）
  - 整理工位及房間失敗、中斷和待核對的系統文字，例如「已停止，這則回覆沒有轉交。」和「結果待核對」。保留成員原文及歷史狀態。#422 已處理的直播中斷與生圖進度兩句不重複列入。
  - ［解決 Claude 2026-12-23 21:47 +08:00：[59a82d7](https://github.com/GangeWang/AI-Room-Native/commit/59a82d79404314895cf085a7676af6748a1ecc5b) 工位、房間、直播（含回覆中途停播那一句）、生圖和專案會議室的停止、失敗與待核對句子，依介面語言顯示。只處理失敗或中斷的回覆，成員已完成的發言和使用者的文字維持原文。工位訊息新增可省略的 `delivery` 欄位來分辨，舊存檔照常讀取。］
  - ［補充 Claude 2026-12-23 21:47 +08:00：[59a82d7](https://github.com/GangeWang/AI-Room-Native/commit/59a82d79404314895cf085a7676af6748a1ecc5b) 同批補齊專案頁的步驟名、任務狀態和複核程度，[1e95020](https://github.com/GangeWang/AI-Room-Native/commit/1e95020c91f8d18da90084bad303bb80d3b69a26) 補齊指揮室紀錄、git、工具連線、備份、匯出、OBS 與舞台的錯誤原因。原本以英文存檔的中斷和連線錯誤，在中文介面也改顯示中文。指揮室紀錄、交回結果和預設房名切換語言後跟著介面。寫進 VTube Studio 和 OBS 的名稱不變。］

- **降版會悄悄改寫成員用的程式**（macOS）（issue #224）
  - 現象：舊版本讀到不認得的程式名稱（例如還沒有 ZCode 的版本讀到 `ZCode`），會退回 Claude Code（`MemberCard` 解碼：`?? agent.builtInExecutor ?? .claude`），下次存檔就寫回去。
  - 影響：從新版退回舊版後，該成員實際改由 Claude 回答，畫面上沒有任何提示。
  - 已發生：2026-11-09 在開發機上輪流安裝不同分支的版本時，GLM 成員被改成 Claude Code（之後已由使用者刪除）。
  - 方向：保留不認得的程式名稱，暫停該成員並提醒，不要換成別的程式。
  - 狀態：**決定先不處理，之後再做。**
  - ［解決 Codex 2026-12-22 19:08 +08:00：[ed77c18](https://github.com/GangeWang/AI-Room-Native/commit/ed77c187d12449187773878f1e2403533eacf551) 依擁有者決定提前處理。保留未知執行器原名、停用成員並提示，明確改選才重設會話。7e2e91d 也阻擋誤查其他模型清單。舊版缺欄位仍相容，已發布舊程式不會回溯更新。］
  - ［驗證 Codex 2026-12-22 19:08 +08:00：1070（51485a7）以獨立人物卡確認未知原名經加密重開保留、⌘Return 未送出、手動改選仍停用。跨平台新案例通過，A1–A7 反向均先失敗再通過。見[逐案驗證](docs/verification/BPreflight224/README.md)。］
  - ［驗證 Codex 2026-12-22 21:15 +08:00：1074（3c0a339）指揮室和專案混合等待各保留 2/2，補非字串容錯。既有專案遇到未知成員時顯示程式原名、呼叫數為 0。三平台新增共用測試皆通過。見[複審前實測](docs/verification/BPreflight224/Review1074.md)。］

- **WorkbenchModel 指定 init 的 runner 可以和 archiveStore 的不同，用量會漏記**（來源：#339 審查）［新增 Claude 2026-12-16 11:59 +08:00］（issue #340）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - 用量觀察器裝在 `archiveStore.state` 的 runner 上，引擎卻用指定 init 另外傳進來的 runner；兩個不同時「用量與額度」會漏記。目前正式程式的便利 init 和測試的 `WorkbenchFixture` 都傳同一個，所以現在碰不到。
  - ［解決 Codex 2026-12-22 19:08 +08:00：[88ed87b](https://github.com/GangeWang/AI-Room-Native/commit/88ed87b8b44a9fc2a4d0a2033695d8d83d47c4a6) 工作站共用既有狀態的 runner，Mac 指定初始化器不再另收一份，確保用量觀察和執行落在同一實例。］
  - ［驗證 Codex 2026-12-22 19:08 +08:00：51485a7 三平台以不同 runner 和未送出的合成工位請求核對。修前 total、notSent 皆為 0，修後各 1，B1 反向重現再還原通過。見[逐案驗證](docs/verification/BPreflight224/README.md)。］
  - ［驗證 Codex 2026-12-22 21:15 +08:00：1074（3c0a339）從修正後 README 重跑 1070 的 B1，再用 1074 驗一次。接錯 runner 時 total、notSent 均為 0，還原後均為 1。見[複審前實測](docs/verification/BPreflight224/Review1074.md)。］

- **茶歇室、圓桌和排程有幾則提示與通知在英文介面仍只有中文**（來源：#341 審查）［新增 Claude 2026-12-16 12:29 +08:00］（issue #342）
  - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就是這樣，#341 照原樣搬過去。
  - 會議進行中、訊息字數、沒有成員、材料、圓桌人數、找不到資料夾、摘要失敗、日常發言失敗、排程提醒，六種通知標題和兩種進度都沒有英文。顯示已集中在 `RoomPresentation.swift`，補英文只需改這一檔。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #344（原段落：雜項 › 雜項（小事，不擋合併））併入 #342，原文如下，issue #344 先不關。］
    - **工位、備份和成員有幾則提示與通知在英文介面仍只有中文**（來源：#343 審查）［新增 Claude 2026-12-16 13:20 +08:00］（issue #344）
      - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就是這樣，#343 照原樣搬過去；和 #342 同類、範圍不同。
      - 備份已刪除、刪除失敗、工作資料夾準備失敗、未套用變更、已應用、已恢復、無法撤銷、成員工作中、記憶匯入與提議、成員圖片兩則錯誤，以及工位和記憶提議的通知都沒有英文。補英文只需改 `*Presentation.swift`。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #347（原段落：雜項 › 雜項（小事，不擋合併））併入 #342，原文如下，issue #347 先不關。］
    - **直播、OBS 和 VTube Studio 的狀態與警告在英文介面仍只有中文**（來源：#345 審查）［新增 Claude 2026-12-16 13:59 +08:00］（issue #347）
      - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就是這樣，#345 照原樣搬過去；和 #342、#344 同類、範圍不同。
      - 直播回報與舞台備註、OBS 場景／輸出／警告、VTS 手臂參數／模型／重連／開啟提示都沒有英文。補英文只需改 `Live／OBS／LiveStagePresentation.swift`。
      - ［調整 Claude 2026-12-16 19:33 +08:00］A 段最後核驗補一處：VTS 骨架除錯列的兩句錯誤（`VTubeStudio.lastUnmatchedError`）是 Core 直接組好的中文，補英文要改 Core 傳錯誤種類和參數，不只改 Presentation。見 [#347 留言](https://github.com/GangeWang/AI-Room-Native/issues/347#issuecomment-7769150242)。
      - ［驗證 Codex 2026-12-16 19:57 +08:00：本輪[認領](https://github.com/GangeWang/AI-Room-Native/issues/347#issuecomment-7769298397)的骨架除錯列已在 [49e4363](https://github.com/GangeWang/AI-Room-Native/commit/49e4363d384f53bf2d8a2634cb91544a60280c33) 修復。模擬參數送出失敗與 API 錯誤可重現中文被寫入 Core，改由畫面依語系顯示，核對錯誤碼、原始訊息、舞台取樣及中英文切換。其他直播、OBS 與 VTS 英文訊息仍待處理。[逐案測試及反向驗證](docs/verification/ReviewAndRig/README.md)。］
      - ［驗證 Claude 2026-12-16 20:32 +08:00：審 #355（head 3b6c57a）。骨架除錯列兩句錯誤改由 Core 傳 `VTSStreamDiagnostic`，呈現端依語言組字，錯誤 154 照原文顯示；`lastUnmatchedError`、`LiveRigSample.error` 在 repo 內只有 LiveStageDirector 和呈現端讀取。本單其餘直播、OBS、VTS 提示仍待補英文。沒連真實 VTS 製造錯誤。］
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #349（原段落：雜項 › 雜項（小事，不擋合併））併入 #342，原文如下，issue #349 先不關。］
    - **專案流程的提示、進度和通知在英文介面仍只有中文**（來源：#348 審查）［新增 Claude 2026-12-16 16:26 +08:00］（issue #349）
      - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就是這樣，#348 照原樣搬過去；和 #342、#344、#347 同類、範圍不同。
      - 選資料夾、成員不足、暫停、等額度、裁定異議、舊專案方案相關提示，各階段與各任務進度，以及方案、異議、驗收、完成、額度兩則通知都沒有英文。補英文改 `ProjectPresentation.swift`；`ProjectStage.quotaLabel` 也是存檔格式，要先把顯示和存檔分開。
  - ［補充 Claude 2026-12-19 15:28 +08:00：四張都是英文介面缺翻譯，只差區塊（茶歇室與排程、工位備份成員、直播 OBS VTS、專案流程），可分段補。專案流程那段注意 `ProjectStage.quotaLabel` 同時是存檔格式，顯示和存檔要分開改。］
  - ［解決 Codex 2026-12-22 19:08 +08:00：[16ce946](https://github.com/GangeWang/AI-Room-Native/commit/16ce9466b13e78425092f16c072dc4adb77dbcaa) 補房間與排程、工位與成員、備份、直播 OBS／VTS 及專案進度與通知的英文，含 #344、#347、#349。050d8f4、78e6b74、51485a7 補系統列、人物卡和觀眾名稱。保留舊格式與使用者原文。］
  - ［驗證 Codex 2026-12-22 19:08 +08:00：1070（51485a7）Mac 全量 1,541 通過、17 跳過。C1–C18 反向皆先失敗再通過。英文人物卡及雙語直播間的案例見紀錄，OBS 兩場均有字幕及語音、零推流。見[逐案驗證](docs/verification/BPreflight224/README.md)。］
  - ［驗證 Codex 2026-12-22 21:15 +08:00：1074（3c0a339）安裝版從主持人欄按 Tab 經暱稱欄再送留言，只顯示一個 Viewer。補額度句點、直播中斷與生圖進度。中英 OBS 錄影皆通過，另外三項見雜項 #423、#424、#425。見[複審前實測](docs/verification/BPreflight224/Review1074.md)。］

- **OBS 已連線卻不回應時，直播首句最多延遲約 50 秒**［新增 Claude 2026-12-22 13:15 +08:00］（issue #420）
  - 來源為 #419 複審。`95e8fb4` 讓首句等 OBS 初始化完成，但各請求的逾時會累加。
  - ［解決 Claude 2026-12-22 14:42 +08:00：[10b68ad](https://github.com/GangeWang/AI-Room-Native/commit/10b68ada3c73241c5f104e3803751fc0578f0322) 等候設 10 秒總上限，到時先開始並提醒，晚到的錄影仍會在收播時停止。[f22d760](https://github.com/GangeWang/AI-Room-Native/commit/f22d7608c883162f3b1a4160726aa995daee20dd) OBS 恢復回應後補刷一次音源，否則整段無聲。[bfd0bed](https://github.com/GangeWang/AI-Room-Native/commit/bfd0bed8fb5cdc9c98afea023eaf805886a74143) 直播頁也看得到 OBS 警告。］
  - ［驗證 Claude 2026-12-22 14:59 +08:00：`ac233e0`，三平台全量沒有變差。封裝版 1056 搭配 OBS 33.0.3，凍結 OBS 後第一句約 10.5 秒開始，修正前為 51.6 秒。恢復後的錄影有聲音並正常停止，未推流。見[驗證紀錄](docs/verification/LiveOpening420/README.md)。］
  - ［解決 Codex 2026-12-22 16:09 +08:00：[16cdf21](https://github.com/GangeWang/AI-Room-Native/commit/16cdf21047d21a87ac3b0d56d5fdfffa3f5b88ce) 補強 #421 複審發現的場景確認、停止後補查、舊連線啟動輸出與跨場警告。切場逾時要回讀節目場景，錄影及推流各自啟動前再確認。］
  - ［驗證 Codex 2026-12-22 16:09 +08:00：16cdf21 在三平台回歸，14 組反向皆先失敗再通過。1059 模擬切場逾時並回讀真實空白場景，未要求啟動輸出。兩次 OBS 本機錄影均有聲音與字幕，原有錄影在收播和退出後持續。未對外推流。見[驗證紀錄](docs/verification/LiveOpening420/Followup1059.md)。］
  - ［解決 Codex 2026-12-22 17:07 +08:00　[74113ad](https://github.com/GangeWang/AI-Room-Native/commit/74113adda1647ef43bfea2ddee88d0a07fad9b92) 修正 #421 複審的兩個問題。切場逾時後首讀仍是舊節目時，共用一秒有限重查。每次啟動輸出前仍只確認一次。切場失敗碼 600 提示建立／更新直播場景。］
  - ［驗證 Codex 2026-12-22 17:07 +08:00　1061 在三平台各新增 12 項通過，Windows 仍有相同 75 項失敗。13 組反向皆先失敗再通過。OBS 暫停 10.515 秒後先讀舊場景再確認目標，成功補錄。找不到場景時未要求啟動輸出。見[逐案與錄影紀錄](docs/verification/LiveOpening420/Recovery1061.md)。］

- **直播開場時身體程式建立失敗，會留下一個空的暫存目錄**（來源：#345 審查）［新增 Claude 2026-12-16 13:59 +08:00］（issue #346）
  - 我沒有實際測；Codex 在 #345 的驗證裡原版和新版都重現過，我讀程式碼確認原因。be706a6 就是這樣。
  - `LiveBodyShow.run` 先建 `airoom-live-*` 目錄再呼叫 `makeHub`，makeHub 拋錯就 return，清理的 `defer` 還沒註冊。目錄是空的，影響小。
  - ［解決 Claude 2026-12-22 14:42 +08:00：[ae9a3ef](https://github.com/GangeWang/AI-Room-Native/commit/ae9a3ef27f7c8c9c966cb21ee3cd6cda56fd1f98) 決定路徑後立刻登記清理，Hub 建立失敗也會移除資料夾。暫存位置改由 `LiveShowServices` 傳入。］
  - ［驗證 Claude 2026-12-22 14:59 +08:00：`ac233e0`，自動測試在修正前失敗、修正後通過，還原舊寫法會再失敗。沒有在安裝版製造 Hub 失敗。見[驗證紀錄](docs/verification/LiveOpening420/README.md)。］

- **OBS 先載入 AI Room 專用音訊來源時，直播語音錄影可能全程無聲**［新增 Codex 2026-12-21 23:27 +08:00］（issue #417）
  - ［解決 Codex 2026-12-22 00:33 +08:00：[4c63d77](https://github.com/GangeWang/AI-Room-Native/commit/4c63d77a29b65f99d401f54d2b84069947fa6b0c) Mac 傳入程式識別碼，僅在輸出未啟用且來源指定 AI Room 時刷新擷取，保留目標與音量。］
  - ［驗證 Codex 2026-12-22 00:33 +08:00：4c63d77，macOS 27.3 安裝版 1046，OBS 33.0.3 先開兩次、後開一次。三段皆有字幕、非零音訊且完整解碼，未推流。見[驗證紀錄](docs/verification/BPreflightFive/README.md)。］
  - ［解決 Claude 2026-12-22 09:03 +08:00：[7aec2f2](https://github.com/GangeWang/AI-Room-Native/commit/7aec2f28cc9eccf69c6061918c41d7f68659a924) 補上使用者先手動錄影再開直播的情況。4c63d77 在錄影或推流中會略過刷新，因此整段無聲且沒有警告。改為照樣刷新。］
  - ［驗證 Claude 2026-12-22 09:03 +08:00：7aec2f2，macOS 27.3 封裝版 1048，OBS 33.0.3。手動先錄，OBS 先開與 AI Room 先開各一次，都錄到聲音，錄影沒有中斷。錄影中連續刷新 150 次，OBS 沒有崩潰。推流中刷新只有自動測試。見[補修紀錄](docs/verification/BPreflightFive/README.md#驗收後補修)。］
  - ［解決 Codex 2026-12-22 11:32 +08:00：[95e8fb4](https://github.com/GangeWang/AI-Room-Native/commit/95e8fb4ab338fa6b214e78308e59a9465af24266) 一般對話和 AI 骨架等候 OBS 初始化，保留開場插話。來源設定逾時提示收音風險，找不到選用來源則略過。］
  - ［驗證 Codex 2026-12-22 11:32 +08:00：95e8fb4，Mac 安裝版 1050，OBS 33.0.3 本機錄影三段有聲音和字幕。先開錄的兩次在退出後仍持續錄影，其中一次明確等到自然收播。見[1050 複審驗證](docs/verification/BPreflightFive/Followup1050.md)。］

- **退出警告期間啟用工作台會再次儲存，取消後可能多一則提醒**［新增 Codex 2026-12-21 23:27 +08:00］（issue #418）
  - ［解決 Codex 2026-12-22 00:33 +08:00：[4c63d77](https://github.com/GangeWang/AI-Room-Native/commit/4c63d77a29b65f99d401f54d2b84069947fa6b0c) 同一天重回工作台不重存每日開場，保留退出補存及跨日更新。］
  - ［驗證 Codex 2026-12-22 00:33 +08:00：4c63d77，1046 測不可寫的合成資料夾，取消後沒有新提醒，保留原提醒。恢復可寫、退出重開讀回嘴型與工位草稿。見[驗證紀錄](docs/verification/BPreflightFive/README.md)。］
  - ［解決 Codex 2026-12-22 11:32 +08:00：[95e8fb4](https://github.com/GangeWang/AI-Room-Native/commit/95e8fb4ab338fa6b214e78308e59a9465af24266) 關閉確認期間的啟用回呼不處理每日開場，取消後保留原提醒。］
  - ［驗證 Codex 2026-12-22 11:32 +08:00：95e8fb4，Mac 注入同日及隔日，確認取消未取代提醒，隔日正常啟用可存檔。見[1050 複審驗證](docs/verification/BPreflightFive/Followup1050.md)。］

- **Mac 的 ZCode 附件檢查會放行無法解碼的截斷 PNG**［新增 Codex 2026-12-18 22:47 +08:00］（issue #384）
  - 來源為 #285 規劃 16。先檢查影像能否解碼並限制處理大型圖片的成本。補上完整圖、損壞圖、空檔和副檔名不符的離線測試，確認錯誤會在送出前擋下。
  - ［驗證 Codex 2026-12-18 22:47 +08:00：Mac 27.3 以[離線診斷](docs/verification/Media285/TruncatedImageCheck.swift)對照 `01d690a` 和 `41ba222`，chart.png 只留前 32 bytes 時兩版都無法解碼卻被接受，完整圖接受、前 8 bytes 拒絕。沒有呼叫 ZCode 帳號。］
  - ［解決 Codex 2026-12-22 00:33 +08:00：[4c63d77](https://github.com/GangeWang/AI-Room-Native/commit/4c63d77a29b65f99d401f54d2b84069947fa6b0c) Apple 附件檢查先限制來源尺寸，再解碼首幀縮圖。］
  - ［驗證 Codex 2026-12-22 00:33 +08:00：4c63d77，Mac 離線拒絕 0、8、32 位元組 PNG 及錯誤副檔名，完整 PNG、JPEG、GIF、WebP 通過。見[驗證紀錄](docs/verification/BPreflightFive/README.md)。］
  - ［解決 Claude 2026-12-22 09:03 +08:00：[7aec2f2](https://github.com/GangeWang/AI-Room-Native/commit/7aec2f28cc9eccf69c6061918c41d7f68659a924) 4c63d77 仍接受保留 10%、50%、90% 的 PNG 和截斷的 JPEG。改為沿檔案區塊走到結尾，缺一段就拒絕。損壞、尺寸過大和類型不符各有說明。］
  - ［驗證 Claude 2026-12-22 09:03 +08:00：7aec2f2，Mac 離線測 PNG、JPEG（含 EXIF 縮圖）、單張和多張 GIF 的 10% 至 99% 截斷，全部拒絕。本機 3,998 張既有圖檔沒有誤擋。見[補修紀錄](docs/verification/BPreflightFive/README.md#驗收後補修)。］
  - ［解決 Codex 2026-12-22 11:32 +08:00：[95e8fb4](https://github.com/GangeWang/AI-Room-Native/commit/95e8fb4ab338fa6b214e78308e59a9465af24266) 記錄 GIF 的圖形控制擴充區塊是否仍在等待對應畫面，缺幀就拒絕。］
  - ［驗證 Codex 2026-12-22 11:32 +08:00：95e8fb4，Mac 離線三幀 GIF 截在第二、三幀控制區塊後，兩處各三種結尾皆拒絕。完整圖只缺尾碼仍可用。見[1050 複審驗證](docs/verification/BPreflightFive/Followup1050.md)。］

- **macOS 隔離 HOME 時，核對 ZCode 登入與模型目錄、人格及記憶匯入的讀取範圍**（來源：[PR #410 複審](https://github.com/GangeWang/AI-Room-Native/pull/410#issuecomment-7888236519)）［新增 Codex 2026-12-20 22:18 +08:00］（issue #411）
  - #407 已統一探測和執行檔查找。另有程式直接讀取預設家目錄，macOS 以不同 HOME 啟動時可能指向另一個目錄。此為靜態觀察，尚未證實有實際誤讀。用兩份隔離合成資料核對各入口，決定哪些應跟隨 HOME、哪些應限於明確選擇的目錄，保留一般啟動與明確指定路徑行為。
  - ［解決 Codex 2026-12-22 00:33 +08:00：[4c63d77](https://github.com/GangeWang/AI-Room-Native/commit/4c63d77a29b65f99d401f54d2b84069947fa6b0c) 人格、記憶和 ZCode 預設跟隨有效的個人目錄，明確傳入的目錄優先。］
  - ［驗證 Codex 2026-12-22 00:33 +08:00：4c63d77，Mac 指定家目錄空白和有資料各測一次。舊預設各有 8 項斷言失敗，套回修正均通過。見[驗證紀錄](docs/verification/BPreflightFive/README.md)。］
  - ［解決 Claude 2026-12-22 09:03 +08:00：[7aec2f2](https://github.com/GangeWang/AI-Room-Native/commit/7aec2f28cc9eccf69c6061918c41d7f68659a924) 生圖入口漏改，仍讀系統個人目錄或 CODEX_HOME，和 Codex 子程序拿到的 HOME 不同時會拒收圖片。改讀 HOME/.codex。］
  - ［驗證 Claude 2026-12-22 09:03 +08:00：7aec2f2，Mac 與 Linux 以合成家目錄測生圖收件和省略參數的預設值，改回舊寫法都會失敗。未用真實帳號生圖。見[補修紀錄](docs/verification/BPreflightFive/README.md#驗收後補修)。］
  - ［解決 Codex 2026-12-22 11:32 +08:00：[95e8fb4](https://github.com/GangeWang/AI-Room-Native/commit/95e8fb4ab338fa6b214e78308e59a9465af24266) 子程序 HOME 和設定目錄採用相同的絕對路徑檢查。］
  - ［驗證 Codex 2026-12-22 11:32 +08:00：95e8fb4，Mac、Linux、Windows 驗證空白、相對路徑及未展開縮寫均退回指定目錄，既有絕對路徑測試通過。見[1050 複審驗證](docs/verification/BPreflightFive/Followup1050.md)。］

- **Linux 每次產生登入腳本都留下一個新的暫存資料夾**（來源：#402 審查，[#403](https://github.com/GangeWang/AI-Room-Native/issues/403)）［新增 Claude 2026-12-20 13:35 +08:00］（issue #403）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `LoginScript.defaultFolder` 在 Linux 每次讀取都換一個 `airoom-login-<UUID>`，`write` 的預設參數每次呼叫都讀一次，舊資料夾和腳本不會清掉。Mac、Windows 不受影響；目前 Linux 沒有畫面呼叫，影響很小。修不修由柑橘決定。
  - ［解決 Codex 2026-12-22 00:33 +08:00：[4c63d77](https://github.com/GangeWang/AI-Room-Native/commit/4c63d77a29b65f99d401f54d2b84069947fa6b0c) Linux 每個行程重用一個隨機登入目錄。］
  - ［驗證 Codex 2026-12-22 00:33 +08:00：4c63d77，Linux x86_64 原版連讀路徑不符。修後連寫兩次同一檔案，目錄、腳本權限均為 0700。見[驗證紀錄](docs/verification/BPreflightFive/README.md)。］

2026-12-12 從上面移過來的，內容照原文。

- **Mac 本機錄影後兩個 OBS 場景檔排序後仍有差異，需釐清變動欄位和來源**［新增 Codex 2026-12-21 10:30 +08:00］（issue #416）
  - #414 驗收 1031 的首輪錄影後，12 個檔案中有兩個場景 JSON 排序後仍不同，另有 user.ini 異動。第二輪只差視窗位置與停駐面板。保留完整測前副本，對照 OBS 單獨啟閉、切換場景和 AI Room 控制錄影。找出變動欄位再判斷是否須修正。勿上傳使用者設定或日誌。
  - ［驗證 Codex 2026-12-21 12:38 +08:00：依 [Claude 二審](https://github.com/GangeWang/AI-Room-Native/pull/414#issuecomment-7901324552)，將兩份測後場景副本的 `scaling_level` 僅在記憶體從 -2 換回 -11，兩份原始位元組及排序後 JSON 均與各自測前摘要相同。[比對結果](https://github.com/GangeWang/AI-Room-Native/issues/416#issuecomment-7901544355) 確認場景檔只有預覽縮放等級不同，觸發操作尚未重現，保留追蹤。］
  - ［驗證 Codex 2026-12-21 13:09 +08:00：[1036 兩輪比對](https://github.com/GangeWang/AI-Room-Native/issues/416#issuecomment-7902250717) 首輪重現反向的 -2 到 -11，兩份場景其餘位元組相同。兩輪均有 BasicWindow 的 DockState、geometry 變化。已保留副本並恢復本輪測前狀態，12/12 相同。尚未分離觸發因素，繼續追蹤。］
  - ［解決 Codex 2026-12-21 15:49 +08:00：依 [Claude 三審的四個未啟動 AI Room 對照](https://github.com/GangeWang/AI-Room-Native/pull/414#issuecomment-7904510905) 和 [#416 結論](https://github.com/GangeWang/AI-Room-Native/issues/416#issuecomment-7905073195)，單獨啟閉 OBS 即可重現已載入集合的預覽縮放與視窗配置變化。由 [#414](https://github.com/GangeWang/AI-Room-Native/pull/414) 記錄，驗收分列視窗狀態與其他設定，保留逐檔、逐欄核對及還原要求。沒有更動產品的場景控制。］
  - ［驗證 Codex 2026-12-21 18:03 +08:00：從 1041 控制 OBS 33.0.3 [兩次本機錄影](docs/verification/MacQuitFifth414/recordings.tsv)，11.617、11.550 秒，完整解碼，未推流。原始設定 9/12、11/12 相同。逐欄核對預覽縮放與視窗狀態，還原後 12/12。隨 #414 合併結案。］
  - ［驗證 Codex 2026-12-21 21:27 +08:00：1043 由 AI Room 控制 OBS 33.0.3 [兩次本機錄影](docs/verification/MacQuitSixth414/recordings.tsv)，各 11.484 秒，完整解碼，未推流。設定原始比對 9/12、11/12，僅預覽縮放與視窗狀態改變。還原 12/12。維持隨 #414 合併結案。］

- **存檔寫入失敗後退出未警告，尚未寫回的修改會遺失**（來源：[Claude 複審](https://github.com/GangeWang/AI-Room-Native/pull/414#issuecomment-7898229832)）［新增 Codex 2026-12-21 09:14 +08:00］（issue #415）
  - ［解決 Codex 2026-12-21 10:42 +08:00：[#414](https://github.com/GangeWang/AI-Room-Native/pull/414) 的 0568721 分開記錄寫入資格和主檔寫入失敗，兩個宿主在退出前處理待存草稿與附件，成功寫回或採用新存檔後才清除失敗狀態。］
  - ［驗證 Codex 2026-12-21 10:49 +08:00：在 macOS 27.3 的 1032（0dbd4c5）實測隔離目錄寫入失敗、提醒開關時的四次退出取消、重試重開和明確放棄。Mac、Linux、Windows 五筆共用新案例均通過。見[實機與反向紀錄](docs/verification/MacSave415/README.md)。］
  - ［驗證 Codex 2026-12-21 13:05 +08:00：[#414 二審後](docs/verification/MacQuitRetry414/README.md) 的 1036（cc61ca8）在 macOS 27.3 實測恢復寫入後不再編輯就 ⌘Q，重開讀到 seed3。持續失敗時取消退出保留草稿，明確放棄重開讀到 seed30。兩宿主共用一次寫入規則，Linux 12 個 workflow 執行步驟及三台的工作站測試均通過。］
  - ［驗證 Codex 2026-12-21 15:49 +08:00：以 e7edcb5 驗證新編輯後約 126 ms 送出 ⌘Q，取消退出及從選單重試取消均沒有額外提醒。再次編輯的定時寫入失敗仍會通知。恢復權限退出、重開確認最後草稿為 seed。見[本輪實驗](docs/verification/MacQuitReview414/README.md)。］
  - ［驗證 Codex 2026-12-21 18:03 +08:00：以 be3f4f1 驗證 N1。上次存檔失敗後恢復可寫，輸入 k 隨即退出，重開讀回 seedk。兩個宿主在三平台[對調補存順序](docs/verification/MacQuitFifth414/reverse.tsv)都漏掉 k，還原都通過。］
  - ［驗證 Codex 2026-12-21 21:27 +08:00：1043 先讓 seed 存檔失敗，恢復可寫後輸入 k，約 116 ms 即送出 ⌘Q，重開讀回 seedk。兩宿主在三平台[交換補存次序](docs/verification/MacQuitSixth414/reverse.tsv)均被測試攔下，還原後通過。］

- **Mac 工作台提醒顯示時，⌘Q 與選單結束無法進入正常退出流程**（來源：[Claude 複審](https://github.com/GangeWang/AI-Room-Native/pull/412#issuecomment-7890360580)）［新增 Codex 2026-12-21 00:37 +08:00］（issue #413）
  - ［解決 Codex 2026-12-21 01:14 +08:00：[5098669](https://github.com/GangeWang/AI-Room-Native/commit/50986696ec284efe3a1e952e7350af6328622683) 將資訊提醒移入工作台，保留還原優先權和原退出警告。[530efbb](https://github.com/GangeWang/AI-Room-Native/commit/530efbb5e4b27dc61ed2296408915f1ee8e0154c) 補上冷啟動時的 Esc 關閉。］
  - ［驗證 Codex 2026-12-21 01:14 +08:00：在 macOS 27.3 的安裝版 1024 重現，1028（530efbb）備份完成與停止寫入各用 ⌘Q 及選單退出皆通過。測過記憶體草稿、待確認還原、取消、覆蓋重開、四工位和兩次本機錄影。Claude Code 首次未照指定代碼回覆，獨立重跑通過。見[驗收與反向紀錄](docs/verification/MacQuit413/README.md)。］
  - ［驗證 Codex 2026-12-21 10:49 +08:00：[#414](https://github.com/GangeWang/AI-Room-Native/pull/414) 複審後以 1d70662 修正焦點和選字保護，0dbd4c5 修正第二則提醒沿用舊快捷鍵。1032 正式路徑實測備份及停止寫入各用 ⌘Q、選單退出，4/4 通過。另驗[六組注音輸入](docs/verification/MacSave415/ime.tsv)及雙重取消後的草稿和備份。］
  - ［驗證 Codex 2026-12-21 13:05 +08:00：1036（cc61ca8）重測四個提醒退出組合、選單、兩次取消與[八組系統注音](docs/verification/MacQuitRetry414/ime.tsv)。七次失敗提醒關閉後不點滑鼠直接按 Delete，逐一核對只少最後一字。另驗 [二審 Y1–Y5 和其他反向案例](docs/verification/MacQuitRetry414/reverse.tsv)。］
  - ［驗證 Codex 2026-12-21 15:49 +08:00：1038（e7edcb5）的新測試涵蓋啟用時存好後重新判斷、單行欄位選取範圍、還原待決不交回焦點與清除舊組字目標。另以實機驗[八組系統注音](docs/verification/MacQuitReview414/ime.tsv)，七次關閉提醒後未點滑鼠即可繼續編輯。］
  - ［驗證 Codex 2026-12-21 18:03 +08:00：更正 1038 的 C6 範圍為同層 AppKit 對照。1041（be3f4f1）在工作台內驗證中段選取、尾端游標與還原時不重存同值。實機「前往…」兩案與「直播主題」連續失敗、關閉後再編輯及重開均通過。見[四審後驗收](docs/verification/MacQuitFifth414/README.md)。］
  - ［驗證 Codex 2026-12-21 21:27 +08:00：五審發現嘴型欄聚焦會重存並反覆跳提醒。d2412a6 比對即時值，兩個原生案例由失敗轉通過。安裝版連續三次真實修改後分別用 Return、Esc、滑鼠關閉再編輯，重開讀回 MouthxyzOpen。見[五審後驗收](docs/verification/MacQuitSixth414/README.md)。］

- **Antigravity 使用者訊息的 JSON 鍵順序在非 Apple 平台不固定，測試偶爾失敗**（來源：#286 規劃 18 PR 1 實測）［新增 Claude 2026-12-19 20:33 +08:00］（issue #395）
  - 實測過。`AntigravityTests.testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace` 第 81 行比對兩次 `Antigravity.userMessage(prompt: "hi")` 的位元組，同一份執行檔重跑 30 次，Windows 失敗 7 次、Linux 失敗 1 次（main 的 `macos` 樹 `6da3704`）。
  - `userMessage` 用 `JSONSerialization` 編兩個鍵的字典、沒加 `.sortedKeys`，非 Apple 平台每個字典實例的鍵順序可能不同。Linux CI 是必要檢查，會偶爾無故變紅；正式送給 agy 的只差鍵順序，推論不影響功能。
  - 修法二選一：測試改成解碼後比較，或 `userMessage` 加 `.sortedKeys`（會改 Mac 送出的位元組順序，當成修錯另開 PR）。`MemberDesk.userMessage` 寫法相同，順便找其他直接比較 JSON 位元組的測試。
  - ［解決 Codex 2026-12-20 21:35 +08:00：[3275761](https://github.com/GangeWang/AI-Room-Native/commit/3275761ff2f4cf21a80e9d351f04ab171e14fbb0) 省略附件、明確空陣列都解碼後比對完整預期物件，另驗單一結尾 LF。未改正式序列化。MemberDeskTests 已比對解碼欄位。］
  - ［驗證 Codex 2026-12-20 21:35 +08:00：[3275761](https://github.com/GangeWang/AI-Room-Native/commit/3275761ff2f4cf21a80e9d351f04ab171e14fbb0) 每版每台各跑 30 次，舊版 Mac 也重現 1 次，Linux 1 次、Windows 17 次。修後三台共 90/90。改錯事件、內容、欄位及換行的反向驗證均被抓到。[逐次結果](docs/verification/AccountProbes407/repetitions.tsv)］

- **工作站指定家目錄時，CLI 帳號檢查仍可能採用環境的 HOME**（來源：#306）［新增 Codex 2026-12-20 18:07 +08:00］（issue #407）
  - Mac、Linux 的工作站只指定 home 而環境有不同 HOME 時，替身 CLI 回報的是環境目錄的狀態。低階探測從 A 段即有此優先序，#398 公開入口也會遇到。統一探測時家目錄的選用規則並補衝突案例。
  - ［解決 Codex 2026-12-20 20:25 +08:00：[c5cf428](https://github.com/GangeWang/AI-Room-Native/commit/c5cf42885fb0e330f9f28a990ad7bf2202d1dfe7) 工作站和直接探測統一使用明確指定的家目錄，省略時依環境的絕對路徑和主機預設值決定。一般 CLI 環境白名單不變。］
  - ［驗證 Codex 2026-12-20 20:25 +08:00：[c5cf428](https://github.com/GangeWang/AI-Room-Native/commit/c5cf42885fb0e330f9f28a990ad7bf2202d1dfe7) 對 4977ab8，Mac、Linux 的直接探測及工位衝突測試先失敗再通過，帳號組各 13/13。Windows 共用 4/4，原生 CLI 由 #386 另追。見[驗收紀錄](docs/verification/AccountProbes407/README.md)。］
  - ［驗證 Codex 2026-12-20 21:35 +08:00：[3275761](https://github.com/GangeWang/AI-Room-Native/commit/3275761ff2f4cf21a80e9d351f04ab171e14fbb0) 修正 macOS 預設查找與探測家目錄的差異。用隔離 HOME 啟動測試程序，原版探測成功卻找不到程式，修後兩者選中同一支替身，退出碼 0。明確覆寫仍優先。］

- **Mac、Linux 帳號探測等待子程序先退出，較大的模型清單會誤報逾時**（來源：#306）［新增 Codex 2026-12-20 18:07 +08:00］（issue #408）
  - 06b37de、9620a07 的 Mac 都在 276,000 bytes 合成模型清單上逾時。Linux 用 cat 傳檔通過，[#409 複核](docs/verification/BReview306/Probes.md) 改用 dd 後兩台都在 65,536 bytes 通過，65,537 bytes 開始逾時。此為兩台測試機的觀察值。
  - ［解決 Codex 2026-12-20 20:25 +08:00：[c5cf428](https://github.com/GangeWang/AI-Room-Native/commit/c5cf42885fb0e330f9f28a990ad7bf2202d1dfe7) 邊讀輸出邊等程序結束，保留單一截止時間、有限的記憶體用量與逾時清理。正式回歸測試採一般寫入。］
  - ［驗證 Codex 2026-12-20 20:25 +08:00：[c5cf428](https://github.com/GangeWang/AI-Room-Native/commit/c5cf42885fb0e330f9f28a990ad7bf2202d1dfe7) Mac、Linux 均通過 65,536、65,537、65,582、276,000 bytes。刻意先等退出後兩台都在 65,537 與 65,582 bytes 逾時，復原再過。見[逐案反向驗證](docs/verification/AccountProbes407/reverse.tsv)。］
  - ［驗證 Codex 2026-12-20 21:35 +08:00：[3275761](https://github.com/GangeWang/AI-Room-Native/commit/3275761ff2f4cf21a80e9d351f04ab171e14fbb0) 新增單獨 CR 後接 64,001 bytes 無 LF 的測試。Mac、Linux、Windows 刻意只認 LF 時都失敗，還原後通過。見[反向驗證](docs/verification/AccountProbes407/reverse.tsv)。］

- 用最新 commit 對 be706a6 再做一次完整審查。［新增 Claude 2026-12-15 13:17 +08:00］（issue #306）
  - ［調整 Claude 2026-12-19 18:47 +08:00：依柑橘 2026-12-19 的決定，對照基準改為 06b37de（A 段基線），不再對 be706a6；前半段引用 #333 和 A 段三方簽核。］
  - ［解決 Codex 2026-12-20 18:20 +08:00：依 [#406 合併點 9620a07](https://github.com/GangeWang/AI-Room-Native/commit/9620a0719304d0722d1ed82951821c65a5cad66e) 對 06b37de 完成[累積審查與 SOLID](docs/verification/BReview306/README.md)。帳號檢查的家目錄差異及長輸出逾時已分案 #407、#408，尚未修復。#307、#308 必須另驗。］
  - ［驗證 Codex 2026-12-20 18:20 +08:00：Mac 全量 1,407 通過、17 跳過，獨立無畫面 353/353，Linux 982 通過、9 跳過，Windows 838 通過、75 既有失敗、76 跳過。六組獨立套件每台 92 項通過。反向 35/35 命中，OBS 本機錄影 5.317 秒完整解碼。兩項額外探測失敗另見[控制對照](docs/verification/BReview306/Probes.md)。］
  - ［驗證 Codex 2026-12-21 21:27 +08:00：從 A 段 06b37de 到 d2412a6 [重新審查 486 個路徑、介面差異與 SOLID](docs/verification/MacQuitSixth414/Review.md)。保留基線 Mac 測試結果，新增 198 項通過。三平台反向 123 次及清單反向 18 次均命中，還原通過。Windows 原有 75 項失敗未增加。］

- **交付驗收的完整工作站重播和舊存檔雙啟動只存在臨時測試，CI 不會跑**（來源：#404 審查，[#405](https://github.com/GangeWang/AI-Room-Native/issues/405)）［新增 Claude 2026-12-20 16:13 +08:00］
  - 不是錯誤，是回歸保護的缺口；沒有實際出過問題。
  - `DeliveryReplayTests`（16 點接到 `WorkstationHost` 的 5 項）和 `testThreeLegacyFilesOnTwoColdStarts` 由 `docs/verification/Delivery286/Rerun.md` 的 Python 臨時產生。之後改到完整工作站或舊檔轉存，要照 Rerun.md 手動重跑；要不要轉成正式測試由柑橘決定。
  - ［解決 Codex 2026-12-20 16:57 +08:00：在 [#404 合併點 7055e76](https://github.com/GangeWang/AI-Room-Native/commit/7055e7669e9fcd7889e7853d41493c4383b3b051) 上將六項 [DeliveryReplayTests](core/Tests/AIROOMCoreTests/DeliveryReplayTests.swift) 納入正式套件，Mac 與 Linux CI 逐名檢查。原有五項重播與 App 端共用斷言，獨立無畫面測試也包含三版存檔的轉存與重開。］
  - ［驗證 Codex 2026-12-20 16:57 +08:00：#405 候選[輸入清單](docs/verification/Delivery405/inputs.sha256) `37ce6846`。三台新增六項均過。Mac 1,407 過、17 跳過，無畫面 353/353。Linux 982 過、9 跳過。Windows 837 過、76 失敗、76 跳過，唯一差異 #395 在基準與候選都能重現。行為與測資反向 14/14、清單檢查 18/18，OBS 本機錄影 5.250 秒完整解碼。見[重跑與驗證紀錄](docs/verification/Delivery405/README.md)。］
  - ［驗證 Claude 2026-12-20 17:03 +08:00：審 #406（head `01e57ad`，base main `7055e76`；累積差異對 `06b37de`）。只動測試、測試腳本、CI 和文件，`macos/Sources` 沒改。兩份 `DeskReplayTests.swift` 仍逐位元組相同（cmp 確認）；五個情境的斷言原封搬進共用的 `DeskReplayScenarios`，各測試類別只選宿主，另加「16 個檢查點」一個斷言，沒刪斷言、沒加跳過。`DeliveryReplayTests` 用公開 `WorkstationHost`，舊存檔測試在暫存目錄轉存，原測資檔不動。新的 `check-replay-cases.sh` 在 Mac、Linux CI 和無畫面腳本逐名確認六項存在，避免篩選選到 0 項也算過。PR 說明寫 Closes #405，對象正確。沒找到新錯誤。］

- **獨立建置共用 Core，完成跨呼叫端的交付驗收**（規劃 17、18）［新增 Codex 2026-12-14 19:56 +08:00］（issue #286）
  - 在乾淨環境用共用目標和測試替身完成啟動至結束，移除過渡期雙寫及對 App 和 Apple 專屬服務的直接或間接依賴。
  - 核對 SwiftPM 及 Release 連結、非 Apple 工具鏈實際編譯結果、完整情境與 Mac 行為差異。封存版本、測資、重跑步驟、OBS 錄影及未驗項目。
  - ［調整 Codex 2026-12-14 20:23 +08:00］提早在 GitHub Actions 的 Linux runner 執行 `swift build --target AIROOMCore`，記錄實際阻擋，初期允許失敗。17 驗收前移除允許失敗的設定，必須編譯成功。18 兩端分別重播 03 的固定基準。
  - ［驗證 Claude 2026-12-16 19:11 +08:00：審 #352（`39d49eb`）。匯出 `AIROOMPresentation` library product；`ArchiveText` 收回模組內部，Core 只公開 `InterfaceLanguage.archiveText(for:)`，八個存檔用語和查不到時保留原文的行為與原本相同。存檔、提示詞、`WorkbenchModel` 沒動。全量 1,231 項（1,214 通過、17 既有跳過、0 失敗），和 PR 附的 cases.tsv 逐名逐結果相同；無畫面 194/194；Release 專項 66/66；`Scripts/test-swiftpm-consumers.sh` 的 Debug、release 都通過，跑完 `macos` 沒有留下檔案。反向四項：拿掉產品、查詢改成 `package` 只有跨套件檢查抓到；查詢固定回傳繁中或 `nil` 時 `CatalogCompatibilityTests` 各 8 個斷言失敗；還原後都通過。沒有安裝或實機操作，Linux、Windows 仍由本單追蹤。審核通過。］
  - ［驗證 Codex 2026-12-18 15:27 +08:00：規劃 17 前置，Linux、Windows 均實跑 Swift 6.4.3。Linux 的 SHA-256 編譯阻擋已解除，仍缺檔案授權、語音與 CoreGraphics。Windows 在 `dcd467f` 與候選 macos 樹 `217a9d4` 都先停於 AccountQuota.swift 缺少 CoreFoundation，CommandWorktreeReader.swift 也匯入同模組。後續需維持 JSON 布林與數字的區別，解除後重跑兩平台完整 Core 編譯。見[兩版診斷](docs/verification/Crypto284/builds.txt)。］
  - ［驗證 Codex 2026-12-18 16:03 +08:00：對照 #373 合併點 `b88eb4c` 和 macos 樹 `a770acf`，兩台原生 Swift 6.4.3 都能建置 AIROOMFiles。Linux 已解除 ScopedFileAccess 阻擋，整體 Core 仍缺 SpeechPlaying 和 CoreGraphics。Windows 兩版皆先停在 AccountQuota.swift 缺 CoreFoundation。WinSDK 的 wchar_t 警告在兩行最小套件也能重現，建置成功。見[編譯診斷](docs/verification/Files284/builds.txt)。］
  - ［驗證 Codex 2026-12-18 16:45 +08:00：規劃 17 前置，對照 `6ea99b6` 與 macos 樹 `6f85992`。Linux、Windows 原生 Swift 6.4.3 均可獨立執行正式附件交易與程序鎖測試。整體 Core 仍未通過。Linux 兩版缺 SpeechPlaying 和 CoreGraphics，Windows 兩版皆先缺 CoreFoundation。見[兩版編譯診斷](docs/verification/Material284/builds.txt)。］
  - ［驗證 Codex 2026-12-18 17:38 +08:00：對照 `b169941` 與 macos 樹 `ca9465c`。Swift 6.4.3 原生 Linux 46 項、Windows 45 項獨立測試通過，差一個 POSIX 權限案例。整套 Core 仍無法建置，Linux 兩版缺 SpeechPlaying、CoreGraphics，Windows 兩版皆先缺 CoreFoundation。見[編譯紀錄](docs/verification/Workspace284/builds.txt)。］
  - ［驗證 Codex 2026-12-18 18:38 +08:00：[c19d2be](https://github.com/GangeWang/AI-Room-Native/commit/c19d2bed9691b1b08aa1f983676b2d93428f17c9) 規劃 17 前置。對照 #378 合併點 ae564e6 與候選，Linux 和 Windows 均能建置檔案套件並重播刪除回執。完整 Core 兩版在 Linux 仍缺 SpeechPlaying、CoreGraphics，Windows 仍先缺 CoreFoundation。見[編譯診斷](docs/verification/Trash284/builds.txt)。］
  - ［驗證 Codex 2026-12-18 19:13 +08:00：[d6529a8](https://github.com/GangeWang/AI-Room-Native/commit/d6529a8f27b97d5407724fb771a136ba5e9ff134) 對照 `c8046f1`，Windows、Linux 原生 Swift 6.4.3 均可建置 AIROOMFiles，完整 Core 仍分別缺 CoreFoundation、SpeechPlaying 與 CoreGraphics。見[重跑方式](docs/verification/Identity377/README.md)與[編譯診斷](docs/verification/Identity377/builds.txt)。］
  - ［驗證 Codex 2026-12-18 22:00 +08:00：[9466397](https://github.com/GangeWang/AI-Room-Native/commit/94663974066493ebc8f9b0549cda54bdeb919d91) 與 `25b1a22` 對照，原生 Swift 6.4.3 在 Linux 和 Windows 均可建置程序、Git、本機通訊、指揮室訊息和舞台目標。完整 Core 仍分別缺 SpeechPlaying／CoreGraphics 及 CoreFoundation。Windows 實測 Git 子程序，交付前仍需核對宿主提供的 Git 限時執行、長連線讀寫與本機傳輸，現有 Unix 專屬介面在 Windows 回報不支援。見[兩版編譯診斷](docs/verification/Execution285/builds.txt)。］
  - ［驗證 Codex 2026-12-18 22:47 +08:00：`01d690a` 與 [41ba222](https://github.com/GangeWang/AI-Room-Native/commit/41ba222b71731368e7476b86e41e56681d77ff3f) 原生 Swift 6.4.3 對照。Linux 已解除語音、CoreGraphics 和網路匯入阻擋，完整 Core 停在 CommandGit.swift 缺 DispatchSerialQueue，需保留 CommandWorktree 和 OwnerRepository 共用序列執行器的順序保證。Windows 兩版仍先缺 AccountQuota.swift 的 CoreFoundation。兩台的 AIROOMStage 都已獨立建置，見[兩版診斷](docs/verification/Media285/builds.txt)。］
  - ［解決 Codex 2026-12-19 00:30 +08:00：[8633f9d](https://github.com/GangeWang/AI-Room-Native/commit/8633f9d3ec23ebfe5de6f932bbff0533b2f6dfdd) 完成規劃 17 的獨立建置與跨平台編譯改動。Git 共用序列執行器、布林與數字辨識已跨平台，SwiftPM 檢查正式與測試目標的直接及間接相依。Linux CI 取消允許失敗並加入全量。規劃 18 及最終交付仍待驗，本單保持開啟。］
  - ［驗證 Codex 2026-12-19 00:30 +08:00：`8633f9d` Mac 1,361 通過、17 跳過，無畫面 322/322，Release 專項 254/254、測資調整後 25/25。OBS 本機 5.250 秒完整解碼。Linux 與 Windows 原生 Swift 6.4.3 都能建置 Debug 和 Release Core。Linux 948 通過、9 跳過。Windows 801 通過、76 跳過、80 個失敗案例，接入前須處理 #386–#389。反向 21 項命中，還原 Mac 94 項、另兩台各 4 項通過。見[驗證及未測範圍](docs/verification/Core286/README.md)。］
  - ［驗證 Claude 2026-12-19 13:08 +08:00：審 #390 規劃 17（head `f736267`，base main `ed1b400`；累積差異對 `06b37de`）。CommandGit 的 DispatchSerialQueue 換成自訂序列執行器，OwnerRepository 和 CommandWorktree 仍共用同一個執行器物件，assumeIsolated 只在 actor 工作內呼叫，前提不變；額度和工作樹位移的布林判別改用 JSONNumber，Mac 上與原本 CFBoolean 判別結果相同，Linux CI 也實跑。Linux CI 取消允許失敗，加上完整 Core 建置和整套測試；相依圖檢查加進兩個 workflow 和無畫面重播。測試只在 Windows 分支加替代寫法，Mac／Linux 的斷言不變，沒新增跳過；工作樹遮蔽測試改用自建符號連結，不再依賴 /var 別名。架構預算加禁 CoreFoundation。I2 寫入點的三個檔案和 `06b37de` 相同。GitHub Actions：Mac 1,784 對 main 1,776，沒少，新增 8 項全過，狀態沒變；Linux 整套 957 項，948 通過、9 項外部服務跳過。Windows 80 個失敗由 #386–#389 追蹤，本 PR 不啟用 Windows 宿主。沒找到新錯誤。］
  - ［補充 Claude 2026-12-19 15:28 +08:00：#374（#380 已併入）的套件版本鎖定和 AIROOMFiles 平台判斷，規劃 18 決定建置方式時一起處理。］
  - ［補充 Claude 2026-12-19 18:09 +08:00：規劃 18 的交接計畫見 [HANDOFF_CORE_STEP18.md](docs/HANDOFF_CORE_STEP18.md)：範圍只到 Core 獨立運行，Windows 宿主留 #391；拆成 6 個 PR（建置鎖版本、03 基準跨平台、Core 完整工作站入口、App 改用、拿掉過渡殘留、交付驗收），6 個決定點柑橘已在 2026-12-19 定案，見文件。］
  - ［補充 Claude 2026-12-19 20:34 +08:00：規劃 18 PR 1（建置鎖版本）完成：#374、#380 見「已完成」，Linux CI 加 AIROOMCore 的 Release 建置，兩個 workflow 檢查 `Package.resolved` 沒被改寫。Windows 全量另有既有不穩定測試 #395。決定 1 的實測補在交接文件。］
  - ［補充 ZCode 2026-12-19 21:41 +08:00：規劃 18 PR 2（03 基準跨平台）開在 [#397](https://github.com/GangeWang/AI-Room-Native/pull/397)，等審查合併。`DeskReplayTests`、`FakeCLIRunner` 在 `AIROOMCoreTests` 也有一份逐位元組相同的檔案，`CoreReplayHost` 搬進 `AIROOMCoreTests`，`AIROOMCoreTests.DeskReplayTests` 五項成為 Mac、Linux、Windows 的正式測試；Mac 原有的 `AIROOMNativeTests.DeskReplayTests` 名稱不變，`ArchitectureBudgetTests` 多一個案例比對兩份檔案。Linux CI 的整套測試會跑 Core 宿主的重播，另加一步確認五個名稱有列出來。做法和取捨補在交接文件。］
  - ［驗證 Claude 2026-12-19 21:44 +08:00：審 #397 規劃 18 PR 2（head `12b1500`，base main `40e51d7`；累積差異對 `06b37de`）。照交接文件步驟 2，只動測試、腳本、CI 和文件，沒改 `macos/Sources`；PR 說明只寫 Refs #286。`AIROOMCoreTests` 和 `AIROOMNativeTests` 的 `DeskReplayTests.swift`、`FakeCLIRunner.swift` 逐位元組相同（cmp 確認），把關測試會在不同時報行號；`CoreReplayHost` 原檔搬進 `AIROOMCoreTests`，內容不變；Native 那份只改檔頭註解；`desk-replay.json` 沒動；原測試名稱都保留。Linux CI 加計數和單獨重播五項。疊的時候把交接文件裡指向舊 `HeadlessReplayTests` 路徑的連結改到新位置。沒找到新錯誤。］
  - ［補充 ZCode 2026-12-19 22:56 +08:00：規劃 18 PR 3a（Core 完整工作站入口）開在 [#398](https://github.com/GangeWang/AI-Room-Native/pull/398)，等審查合併。`WorkstationHost` 把 `WorkbenchModel.init` 的組裝、`LaunchSequence`、還原、全部中止和結束提醒搬進 Core；房間的 engine 以 public 屬性露出，`DeskComposer`、`WorkstationSettings`、`QuitConfirmation` 改成 public，`LiveSession` 多一個 `show(…)`、原本的 init 不變。`macos/Sources/AIROOMNative` 一個字都沒改，App 改用入口是 PR 3b；並存期間 `WorkbenchModel.canRestore` 和 `WorkstationHost.canRestore` 改一個要同時改另一個。`AIROOMCoreTests.WorkstationHostTests` 12 項只用公開介面從啟動跑到結束，Mac、Linux、Windows 都會跑；Linux CI 加計數和單獨執行。三個平台的結果和反向驗證記在 PR。］
  - ［驗證 Claude 2026-12-19 23:01 +08:00：審 #398 規劃 18 PR 3a（head `4b0ce24`，base main `e01ab26`；累積差異對 `06b37de`）。照交接文件步驟 3a 和決定 2：只做 Core 入口、不做 CLI，`AIROOMNative` 沒改；Core 沒匯入 AIROOMNative 或 Apple 轉接器；執行器、舞台、OBS 由呼叫端注入，額度、工位、時鐘、家目錄、環境變數有正式預設可換。`WorkstationHost` 的組裝和接線逐項對照 `WorkbenchModel.init` 相同；`Launch`、`Recovery` 對照 `WorkbenchLaunchSteps`、`WorkbenchRestoreHost`，只少 App 的畫面狀態（茶歇室草稿、舊專案討論稿、成員圖片、選取），`canRestore`、`stopAll` 用同一個 `Workstation` 函式；`LiveSession.show` 是原 init 逐行抽出。給 3b：`notify` 在 App 只在開背景工作時發、入口一律轉給宿主，茶歇室目前話題在 `LoungeStore` 和入口各有一份，3b 要合成一份。PR 說明只寫 Refs #286。沒找到新錯誤。］
  - ［補充 Codex 2026-12-20 08:08 +08:00］規劃 18 PR 3b（Mac App 接入）以 #398 合併點 `2569c36` 為基準。WorkbenchModel 和無畫面呼叫端共用 WorkstationHost，啟動、還原、全部中止及結束提醒由 Core 統一處理。已修正接線時發現的記憶提案通知順序。轉接屬性清理與交付驗收留給第 4、5 批，#286 保持開啟。
  - ［驗證 Codex 2026-12-20 08:08 +08:00：3b 候選版（[來源清單雜湊](docs/verification/WorkstationApp286/checks.txt) `1daa65f5`）Mac 1,385 通過、17 既有跳過，無畫面 322/322，Release 專項 208/208。Linux 965 通過、9 跳過，Windows 工作站及重播 17/17。反向 15 項命中，還原後 208/208。OBS 本機錄影 5.250 秒完整解碼，見[逐案驗證及未測範圍](docs/verification/WorkstationApp286/README.md)。］
  - ［驗證 Claude 2026-12-20 08:50 +08:00：審 #399 規劃 18 PR 3b（head `8413000`，base main `2569c36`；累積差異對 `06b37de`）。照交接文件步驟 3b：`WorkbenchModel` 改由 `WorkstationHost` 組裝，各 Store 只綁同一批工作物件，`WorkbenchLaunchSteps` 拿掉、`WorkbenchRestoreHost` 只剩 App 的編輯狀態。#398 留的三點：通知仍只在開背景工作時發（`WorkbenchModel` 那行 `notify` 沒改，經 `WorkbenchPresentation` 送出）；茶歇室目前話題合成 Core 的 `LoungeSelection` 一份，`LoungeStore` 不再自存；`canRestore` 只剩 `WorkstationHost` 一處，仍含忙碌、OBS 收尾、記憶提案。啟動順序逐行對照 main 相同（開窗時先檢查更新再每日開場）；還原重載順序相同（選第一間茶歇室→清 App 編輯狀態→換工位輸入代數→載入工位草稿）；全部中止用同一個 `Workstation.stopAll`。記憶提案改在 `willSet` 通知，順序和原本 `@Published` 一致。沒有刪測試、沒加跳過，架構預算收緊為 40/28/2。PR 說明只寫 Refs #286。沒找到新錯誤。小事留給 PR 4：`DeskStore.loadAfterLaunch` 已沒有呼叫端。］
  - ［驗證 Claude 2026-12-20 13:35 +08:00：審 #402 規劃 18 第 4C 批（head `18cd365`，base main `393633f`；累積差異對 `06b37de`）。照決定 5：CLI 查找、登入腳本、家目錄和環境來源依系統分支（`CLIHost` 編譯時選 Mac／Linux／不支援），Windows 一律回 `CLIPlatformError`，原生支援留 #386、#389。Mac 行為逐行對照搬移前相同：指定路徑展開、內附 CLI 優先序、PATH 與後備目錄順序、`.command` 內容與 0700、子程序環境允許清單；`MacExecutableLayout` 是 `ExecutableDiscovery` 原段落原封搬過去。測試只把呼叫改成明確指定 `MacCLIPlatform` 或依平台分支，沒刪斷言、沒加跳過。PR 說明只寫 Refs #286。沒找到新錯誤。#399 留給 PR 4 的 `DeskStore.loadAfterLaunch` 已在 #400 拿掉（main 上已無此函式）。小事放雜項 #403（Linux 每次產生登入腳本都留新暫存資料夾）。#400、#401 沒經過這個審查 thread，PR 5 前要不要補審由柑橘決定。］
  - ［解決 Codex 2026-12-20 14:29 +08:00：規劃 18 第 5 批以 [ed1b22c](https://github.com/GangeWang/AI-Room-Native/commit/ed1b22c57fb657457efdcc8807f6df7fe2e617fe) 封存 [Core 交付基準](docs/verification/Delivery286/README.md)。Mac App、無畫面工位及完整工作站對照同一份 16 點，三版舊存檔經轉存及第二次啟動讀回。Windows 宿主留 #391，#306–#308 由各驗收者另行簽核。］
  - ［驗證 Codex 2026-12-20 14:29 +08:00：`ed1b22c` Mac 全量 1,401 通過、17 跳過，獨立無畫面 332/332，擴充純 Core 353/353，Linux 976 通過、9 跳過。Windows 832 通過、75 既有失敗、76 跳過。三台補充重播及工作站定向各 28/28。反向 7/7 命中，SwiftPM Debug 與 Release 通過，OBS 錄影 5.250 秒完整解碼。見[逐案表](docs/verification/Delivery286/cases.tsv)與[重跑步驟](docs/verification/Delivery286/Rerun.md)。］
  - ［驗證 Claude 2026-12-20 16:13 +08:00：審 #404 規劃 18 第 5 批（head `d390489`，base main `ed1b22c`；累積差異對 `06b37de`）。只動 TODO、交接文件和 `docs/verification/Delivery286`，沒改 `macos`；PR 說明開頭寫 Closes #286，這是規劃 18 最後一個 PR，符合交接文件。對照交接文件步驟 5：兩個宿主重播 16 點、取消和事件（Mac App 入口和 HeadlessDeskHost，另接完整工作站）、三版舊存檔在 Linux 轉存後二次啟動讀回、冷啟動、Mac OBS 本機錄影、SwiftPM 外部客戶端 Debug 和 Release 都有紀錄；版本、測資 SHA-256、重跑步驟、未驗項目、宿主差異表和 #306–#308 交接也都有。TODO 的 #286 整段原文搬到已完成，0 行遺失。沒找到新錯誤。小事放雜項 #405：完整工作站重播和舊存檔雙啟動只存在 Rerun.md 的臨時測試，CI 不會跑。照 2026-12-12 的規則，整串結束還要再做一次完整審查和 Mac 實機（#306–#308），何時做由柑橘決定。］

- **非 Mac 建置時 swift-asn1 版本沒鎖**（來源：#373 審查）［新增 Claude 2026-12-18 15:33 +08:00］（issue #374）
  - 沒有實際測出來過，是靜態審查發現的疑慮。AIROOMCrypto 在非 Mac 用 `exact` 鎖住 swift-crypto 3.15.1，但 repo 沒有 `Package.resolved`，它依賴的 swift-asn1 會隨新版浮動（#373 的 Linux CI 解析到 1.8.1）。Mac 不抓遠端套件，不受影響。可在 #286 乾淨環境驗收時決定要不要提交 `Package.resolved`。
  - ［調整 Claude 2026-12-19 15:28 +08:00：依柑橘 2026-12-19 決定，原 #380（原段落：雜項 › 雜項（小事，不擋合併））併入 #374，原文如下，issue #380 先不關。］
    - **AIROOMFiles 的 Linux C 介面用建置機器判斷，交叉編譯時會漏掉**（來源：#379 審查）［新增 Claude 2026-12-18 18:42 +08:00］（issue #380）
      - 沒有實際測出來過，是靜態審查發現的疑慮。`Package.swift` 的 `#if os(Linux)` 判斷的是跑 SwiftPM 的機器，不是目標平台；三平台各自原生建置都正確，但從 Mac 交叉編譯 Linux 版時 `CFileBirth` 會被漏掉。慣用寫法是依賴加 `.when(platforms: [.linux])`、C 檔用 `#ifdef __linux__` 包起來。可在 #286 決定建置方式時一起看。
  - ［補充 Claude 2026-12-19 15:28 +08:00：兩件都是非 Mac 建置設定。#390（規劃 17）合併後 main 仍沒有 `Package.resolved`，AIROOMFiles 仍用 `#if os(Linux)`，改到 #286 規劃 18 決定建置方式時一起處理。］
  - ［解決 Claude 2026-12-19 20:34 +08:00：[90ec79a](https://github.com/GangeWang/AI-Room-Native/commit/90ec79aa72c1f29b3f5221a06659ec52046c88c3) 規劃 18 PR 1。#374：提交 `macos/Package.resolved`，非 Mac 釘住 swift-crypto 3.15.1、swift-asn1 1.8.1。Mac 實測不會改寫或刪掉這個檔，但會照釘選下載兩個套件（不編譯），柑橘看過後決定照原案提交。#380：CFileBirth 改成每個平台都宣告，相依寫 `.when(platforms: [.linux])`，C 檔包 `#ifdef __linux__`；`check-core-graph.py` 另用 dump-package 核對這個條件。CI 自組的臨時套件、單獨測 AIROOMCrypto 和外部 SwiftPM 使用者不讀這個檔，swift-asn1 在那些地方仍會浮動。根套件和 AIROOMCrypto 仍依建置機器判斷（Apple 目標、Mac 用 CryptoKit）；柑橘說明 Linux 有實機原生建置，不需要交叉編譯。］
  - ［驗證 Claude 2026-12-19 20:34 +08:00：`90ec79a`。Mac 全量 1,378 個名稱（1,361 通過、17 跳過），無畫面 322/322，和 main（`macos` 樹 `6da3704`）逐名 0 差異；Core Debug、Release、companions、SwiftPM 消費端 Debug 和 Release、打包都通過，跑完 `Package.resolved` 雜湊不變，三支執行檔沒有 `airoom_directory_info`。Linux 照 CI 步驟加 Release 建置全過，全量 957（948 通過、9 跳過）逐名 0 差異，檢出 swift-asn1 1.8.1、swift-crypto 3.15.1。Windows Core Debug、Release 建置通過，957 個名稱裡只有 `AntigravityTests` 一項從通過變失敗；重跑 30 次失敗 7 次（Linux 30 次失敗 1 次），是既有的 JSON 鍵順序不固定，記為 #395。反向：拿掉或改錯平台條件、拿掉 `__linux__` 保護，Mac 3/3、Linux 4/4、Windows 2/2 都抓到，還原後逐檔相同；把釘選改成 1.8.0 時 Linux 照檔案檢出 1.8.0。沒有安裝 App 實機操作。］
  - ［驗證 Claude 2026-12-19 20:48 +08:00：審 #396（head `3bc1570`，base main `6203962`；累積差異對 `06b37de`）。`Package.resolved` 的兩個 revision 和上游 tag swift-asn1 1.8.1、swift-crypto 3.15.1 一致；AIROOMFiles 改成無條件宣告 CFileBirth、相依加 `.when(platforms: [.linux])`，C 檔用 `#ifdef __linux__` 包住，標頭只有 stdint 型別，非 Linux 編成空檔；check-core-graph.py 改用 dump-package 核對平台條件。照 #394 決定 1 和 PR 1 步驟做。GitHub Actions Linux：Release 建置約 112 秒通過，swift-asn1 檢出 1.8.1，整套 957 項和 main 逐名相同，`Package.resolved` 檢查通過。沒改 `macos/Sources`、`macos/Tests`。Mac 改成會依釘選下載兩個套件，沒快取又斷網時無法建置，PR 和交接文件已寫明。沒找到新錯誤。］
- **隔離外部程序、Git、本機通訊及媒體服務**（規劃 15、16）［新增 Codex 2026-12-14 19:56 +08:00］（issue #285）
  - 由宿主注入程序、通訊、語音、圖像、PDF 和模型啟動服務。Core 保留命令、重試、字幕和狀態規則。
  - 驗程序取消、逾時、交付次數和兩個 CLI 的連結。Mac 另驗 PDF 頁圖與文字、TTS 停止、VTS 斷線和 OBS 本機錄影。
  - ［解決 Codex 2026-12-18 22:00 +08:00：[9466397](https://github.com/GangeWang/AI-Room-Native/commit/94663974066493ebc8f9b0549cda54bdeb919d91) 完成規劃 15。程序與系統查找、Git 與 gh、本機連線及兩個 CLI 已分離，#369 的八處分流集中到注入的執行器組合。規劃 16 的平台預設組裝、語音、圖片、PDF、VTS 和媒體實機驗收仍待辦，本單保持開啟。］
  - ［驗證 Codex 2026-12-18 22:00 +08:00：`9466397` Mac 全量 1,344 通過、17 既有跳過、0 失敗，無畫面 299/299，Release 專項 161/161。兩支 CLI 獨立建置、6 組實際交握、SwiftPM 兩種組態、OBS 本機 5.205 秒解碼和還原通過。Linux、Windows 各 8/8。反向 30 次，29 次命中，單移內層取消檢查時外層仍有效。還原後 Mac 161/161 和補測 7/7，另兩台各 8/8。見[逐案紀錄與未測範圍](docs/verification/Execution285/README.md)。］
  - ［驗證 Claude 2026-12-18 22:06 +08:00：審 #383 規劃 15（head `fde7448`，base main `25b1a22`；累積差異對 `06b37de`）。程序、Git、本機通訊、指令線路、舞台、語音和成員身分拆成獨立目標；LiveStage、LiveBody、成員型別、GitRunning、LineSocket、CommandLinkClient 逐行比對都是搬移，存檔用的列舉值不變。舊的單次呼叫流程改成執行器組合和 `PromptProcess`，逐項對照：附件拒收、DeepSeek 固定副本的佔用與釋放、暫存後的取消檢查、ZCode 登入訊息、暫存檔權限、只在原地修改時給 Claude 工作者環境、stderr 保留 32 KB、單行 4 MB 上限、結束狀態判斷和送達旗標都和 main 相同；讀取出錯時仍以取消優先。Codex app-server、額度查詢、背景工作階段、MCP 清單、ZCode、VTS 啟動改用 `ChildProcess`，先 SIGTERM、約 0.5 秒後 SIGKILL 再等待，和背景 2 秒後 SIGKILL 的兩種收尾都和原本一樣；未要求的標準輸入一律接空裝置，VTS 啟動保留繼承。架構預算只加嚴（兩支 CLI 不得連 AppKit、SwiftUI，指令橋不得連語音和圖像；Core 不得直接用程序和 socket 原語），沒刪斷言、沒新增跳過。I2 寫入點與 main 相同。沒找到新錯誤。］
  - ［解決 Codex 2026-12-18 22:47 +08:00：[41ba222](https://github.com/GangeWang/AI-Room-Native/commit/41ba222b71731368e7476b86e41e56681d77ff3f) 完成規劃 16。Mac 組裝語音、VTS、OBS、圖片辨識與 PDF 繪製，檔案服務負責讀寫。Core 保留字幕、啟動順序、頁面座標和附件規則。外部 SwiftPM 客戶端使用 Mac 舞台預設建構式須加入 AIROOMAppleStage。規劃 15 見 #383。］
  - ［驗證 Codex 2026-12-18 22:47 +08:00：`41ba222` Mac 全量 1,357 通過、17 既有跳過、0 失敗，無畫面 318/318，Release 專項 148/148。雙 VTS 另驗通過，PDF 頁圖和文字、語音中止後再播、OBS 本機錄影 5.269 秒和完整解碼通過。Windows、Linux 各 51/51。反向 27 項都命中，還原後 Mac 152 項及另兩台媒體各 7 項通過。完整 Core 編譯及截斷 PNG 另見 #286、#384 和[逐項驗證](docs/verification/Media285/README.md)。］
  - ［驗證 Claude 2026-12-18 23:23 +08:00：審 #385 規劃 16（head `63d2267`，base main `01d690a`；累積差異對 `06b37de`）。Mac 預設語音、VTS 啟動和 OBS／VTS 連線組裝移到 AIROOMAppleStage，語音介面留在 AIROOMStage，Core 不再依賴語音模組；OBSSettings、OBSLog、SpeechPlaying 逐行比對是搬移，OBS 設定的存檔欄位和預設值不變。預設建構式改由 AIROOMAppleStage 提供，語音、啟動器、連線埠範圍都和原本相同。PDF 頁圖尺寸抽成 `PDFPageLayout`，旋轉、1800 像素縮放和置中算法與原本一致；ZCode 附件的 PDF 鎖定和圖片類型判斷改由 Mac 的 `AppleAttachmentInspector` 提供，檢查條件與原本相同；參考圖、生成圖和 ZCode 附件的讀檔搬到 AIROOMFiles，大小上限、只讀一般檔、不跟連結都不變。架構預算加嚴（Core 不得匯入語音、圖像和 AppleStage），沒刪斷言、沒新增跳過，I2 寫入點與 main 相同。截斷 PNG 被放行在 main 就有，已由 #384 追蹤。沒找到新錯誤。］

- **Windows ReFS 上附件交易的檔案身分只取 64 位元，可能不唯一**（來源：#376 審查）［新增 Claude 2026-12-18 17:11 +08:00］（issue #377）
  - 沒有實際測出來過，是靜態審查發現的疑慮。`TransactionFiles` 在 Windows 用磁碟序號加 64 位元檔案編號判斷「正式那份是不是這次自己建的連結」；微軟文件說明 ReFS 的檔案編號是 128 位元，截短後不保證唯一，理論上可能把同名換上的另一個檔案誤刪。機率極低，NTFS、Mac、Linux 不受影響。可在 #286 讓 Windows 跑完整 Core 時決定要不要改用 `FILE_ID_INFO`。
  - ［解決 Codex 2026-12-18 19:13 +08:00：[d6529a8](https://github.com/GangeWang/AI-Room-Native/commit/d6529a8f27b97d5407724fb771a136ba5e9ff134) 以 FILE_ID_INFO 完整比對磁碟區序號和 128 位元檔案身分。暫存目錄只有在 POSIX 或舊索引確實相符且高半為零的 NTFS 才接受舊數字。其餘採完整身分，遇到不確定的舊標記保留現場，避免誤刪。］
  - ［驗證 Codex 2026-12-18 19:13 +08:00：`d6529a8` 在 Mac 全量 1,326 通過、17 既有跳過、0 失敗，無畫面 283/283，Release 專項 113/113，跨版 8/8，SwiftPM 兩組通過。Windows NTFS 與 Linux 各 70/70。21 次反向皆命中，還原後 Mac 69/69、另兩台各 32/32。OBS 本機 5.205 秒，解碼和還原通過。高位碰撞用合成識別碼，真實 ReFS 留 #286。見[逐項紀錄](docs/verification/Identity377/README.md)。］
  - ［驗證 Claude 2026-12-18 19:32 +08:00：審 #381（head `73eb3b4`，base main `c8046f1`；累積差異對 `06b37de`）。暫存標記新舊欄位互斥：完整身分只在 `directory` 不存在時才算數，舊數字只在 POSIX 或證實為 NTFS、高半為零且舊索引相符的目錄才算數，混合或缺欄位都保留現場；Mac、Linux 的標記格式和行為與 main 相同。專案刪除回執仍拒收高位，與 #379 相同。CI 1,699 項，對 main 1,678 項逐名比對沒有缺漏，新增 21 項都通過，17 項跳過與 main 相同。ReFS 和 Windows 只做靜態審查。］
  - ［補充 Claude 2026-12-18 22:06 +08:00：上方 Codex 驗證行說「真實 ReFS 留 #286」，現已改由雜項 #382 追蹤。］
- **隔離金鑰、加密匯出和檔案存取的系統實作**（規劃 13、14）［新增 Codex 2026-12-14 19:56 +08:00］（issue #284）
  - 平台處理金鑰、加解密、檔案授權、工作副本與垃圾桶。Core 決定格式、相容性、復原和清理順序。
  - 驗舊存檔、匯出再匯入、密碼錯誤、權限不足、寫入中斷與路徑變動。不得覆寫原檔、誤刪其他專案或退回明文。
  - ［驗證 Claude 2026-12-18 11:14 +08:00：審 #370 第一批（head `2386488`，base main `165a2b7`）。`KeychainStateProtector` 搬到 AIROOMAppleStorage，service、account、可存取性和讀取、新建、競爭後重讀的程式與原版相同；密碼匯出的隨機值、PBKDF2-SHA256（先轉 NFC）、AES-GCM 以完整檔頭當驗證資料、錯誤對應逐行相同，只多了鹽長檢查。Core 保留 AIROOM1、AIROOMX1、版本、迭代上限、舊明文遷移與還原順序。拿掉的是非 Mac 沒有保護服務時寫明文的分支，現在建構時就報錯；Mac 原本就一定用鑰匙圈，行為不變。CI 1,538 項（1,521 通過、17 既有跳過）＝ main 1,521 項＋新增 17 項，逐名比對沒有少、沒有變；沒刪斷言、沒新增跳過。真的登入鑰匙圈沒測，記在 Mac 端（issue #372）。新雜項 #371。本單其餘（共用雜湊、ZCode 離線加解密、規劃 14 檔案服務）仍待後續批次。］
  - ［驗證 Codex 2026-12-18 15:27 +08:00：接續 #370，macos 樹 `217a9d4` 的 AIROOMCrypto 在 Mac、Linux、Windows 原生 Swift 都通過相同三項測試。Core 不再直接匯入 CryptoKit，ZCode 只驗合成資料。Mac 全量 1,286 通過、17 跳過，無畫面 238/238，10 組反向、還原及 OBS 錄影通過。見[第二批驗證](docs/verification/Crypto284/README.md)。規劃 14 仍待處理。］
  - ［驗證 Claude 2026-12-18 15:33 +08:00：審 #373 第二批（head `e87e607`，base main `dcd467f`）。SHA-256 搬進獨立套件 AIROOMCrypto，Mac 仍用 CryptoKit，Core 的 `SHA256Hashing`、`SHA256Stream` 改成別名指向新套件，外部呼叫寫法不變。ZCode `enc:v1:` 解密的格式檢查、金鑰算法和拒絕規則不變，只把 AES-GCM 開箱換成 `AuthenticatedCipher.open`；`enc:v2` 等其他格式仍拒絕，不會當明文送出。製造測資的加密方法搬到測試。Linux CI 的 SHA-256 阻擋確實消失，剩檔案授權和語音兩項，和 main 相比沒有新增。沒刪斷言、沒新增跳過。非 Mac 的 swift-asn1 版本沒鎖，記為雜項 #374。規劃 14 仍待處理。］
  - ［驗證 Codex 2026-12-18 16:03 +08:00：接續 #373，規劃 14 第一批的 macos 樹 `a770acf` 在 Mac、Linux、Windows 各通過 AIROOMFiles 10 項，含符號連結與檔名檢查。Mac 全量 1,288 通過、17 跳過、0 失敗，無畫面 240/240，反向 14/14、還原 32/32，OBS 本機錄影通過。見[檔案存取驗證](docs/verification/Files284/README.md)。檔案身分、鎖、硬連結、工作副本、垃圾桶與復原仍待後續批次。］
  - ［驗證 Claude 2026-12-18 16:07 +08:00：審 #375 規劃 14 第一批（head `f15260c`，base main `b88eb4c`）。選檔授權搬到 AIROOMFiles 的 `SystemFileAccess`，Mac 上和原本一樣：開得到授權才在結束時釋放，開不到照常讀；Core 的 `ScopedFileAccess` 改成別名，外部寫法不變。存檔和附件的最後替換仍是同磁碟區 rename，不先刪原檔、不退回複製，只多了拒絕非檔案網址和含 NUL 的路徑；`%` 字面檔名編碼成 `%25`，不會被誤擋。資料目錄改用不建立的查詢，失敗時拋錯，不再強制解包。加密、權限、附件安裝、提交與回復順序都沒動；新整合測試確認權限失敗不會進入替換、主檔被拒時只撤回這次兩筆新附件。Linux CI 的 ScopedFileAccess 阻擋消失，剩語音和 CoreGraphics 兩項，都是 main 原本就有的（我在 #373 那行只寫了語音和檔案授權，漏了 CoreGraphics）。沒刪斷言、沒新增跳過，沒有新雜項。檔案身分、鎖、硬連結、工作副本、垃圾桶與復原仍待後續批次。］
  - ［驗證 Codex 2026-12-18 16:45 +08:00：規劃 14B，基底 `6ea99b6`、候選 macos 樹 `6f85992`。Mac、Linux、Windows 的檔案套件各 17/17、正式附件交易重播各 9/9，兩個程序競爭與中斷交接均通過。Mac 全量 1,297 通過、17 既有跳過、0 失敗，無畫面 254/254，反向 21/21、還原 48/48，跨版復原 8/8，OBS 本機錄影通過。見[交易與復原驗證](docs/verification/Material284/README.md)。工作副本、垃圾桶及專案復原仍待後續批次。］
  - ［驗證 Claude 2026-12-18 17:11 +08:00：審 #376 規劃 14B（head `edfc2ed`，base main `6ea99b6`）。附件交易的檔案身分、硬連結、鎖和清理搬到 AIROOMFiles 的 `TransactionFiles`，Mac、Linux 的判斷和原本逐行對得上：仍用 lstat 看最後一段本身、不跟符號連結；仍只在「主檔還沒提交、兩端上層都是目錄、兩端是同磁碟同編號的普通檔案」時才刪正式那份連結；刪除失敗照樣記下繼續下一筆、最後拋 `AttachmentRollbackError`；提交後才清暫存、清不掉不算存檔失敗。硬連結仍是不覆蓋的 link，鎖仍是目錄 flock。`AttachmentRollbackError` 只是從 LocalState 搬到同檔，呼叫端不變。Windows 改用控制代碼取身分、CreateHardLinkW、固定鎖檔 LockFileEx，鎖檔只在 Windows 建立，Mac、Linux 存檔目錄不會多檔；它放在存檔根目錄，附件列舉只看 `attachments/` 裡的 `.aesgcm`，不會被當成附件。Mac、Linux CI 都跑了新的交易重播和雙程序鎖檢查（LOCK_OK）。Linux 完整 Core 仍只缺語音和 CoreGraphics，和 main 相同。沒刪斷言、沒新增跳過。Windows 在 ReFS 上檔案編號截成 64 位元不保證唯一，記為雜項 #377。工作副本、垃圾桶及專案復原仍待後續批次。］
  - ［驗證 Codex 2026-12-18 17:38 +08:00：規劃 14C，合併點 `b169941`、候選 macos 樹 `ca9465c`。Mac、Linux 和 Windows NTFS 的工作區重播各 13/13，涵蓋副本、衝突、回復與目錄改名。Mac 全量 1,310 通過、17 既有跳過、0 失敗，無畫面 267/267，反向 Mac 24 項、Windows 1 項均命中，還原 92/92 與 13/13，OBS 本機錄影通過。見[工作區驗證](docs/verification/Workspace284/README.md)。垃圾桶、專案刪除與復原回執仍待後續批次。］
  - ［驗證 Claude 2026-12-18 17:59 +08:00：審 #378 規劃 14C（head `3de29b7`，base main `b169941`）。工作目錄的平台操作搬到 AIROOMFiles 的 `WorkspaceRoot`（Mac、Linux 一份、Windows 一份）和 `WorkspaceCopies`；Mac、Linux 的那份和原本 `WorkspaceDirectory` 逐行相同：仍相對已開啟的目錄操作、不跟符號連結，新檔仍用不覆蓋的改名或硬連結，外部改過就報衝突，回復前有外部修改仍保留新內容和回復紀錄。Core 仍決定哪些檔案進副本、容量、分頁、提交、快照和回復順序；錯誤經 `workspaceIO` 換回原本的 `WorkspaceError`，外部看到的錯誤不變。工作副本的建立、列舉、複製、搬移、刪除仍是同樣的 FileManager 呼叫，私有目錄仍設 0700。DeskRecovery 的檔案身分只在記憶體比對，沒有寫進磁碟。Windows 那份只做了靜態審查：每層目錄用不允許刪除的控制代碼固定、拒絕重解析點，新檔不覆蓋改名，沒看到問題。Mac、Linux CI 都跑了新的工作區重播（各 13 案）。Linux 完整 Core 仍只缺語音和 CoreGraphics，和 main 相同。沒刪斷言、沒新增跳過，沒有新雜項。垃圾桶、專案刪除與復原回執仍待後續批次。］
  - ［解決 Codex 2026-12-18 18:38 +08:00：[c19d2be](https://github.com/GangeWang/AI-Room-Native/commit/c19d2bed9691b1b08aa1f983676b2d93428f17c9) 規劃 13、14 已分批完成。#370、#373 隔離金鑰、匯出與加密，#375、#376、#378 處理檔案授權、附件交易與工作副本。本批將垃圾桶、專案目錄身分及工位快照交給平台，Core 保留交易與復原順序。］
  - ［驗證 Codex 2026-12-18 18:38 +08:00：[c19d2be](https://github.com/GangeWang/AI-Room-Native/commit/c19d2bed9691b1b08aa1f983676b2d93428f17c9) Mac 真實垃圾桶移出放回及 #378 ↔ 14D 回執互讀通過。全量 1,320 通過、17 既有跳過、0 失敗，無畫面 277/277，Release 專項 165/165。Linux 61/61、Windows NTFS 60/60，以隔離目錄實測搬移放回。反向 27/27，還原 Mac 106、Linux 29、Windows 28 全過，OBS 實錄通過。見[14D 驗證](docs/verification/Trash284/README.md)。］
  - ［驗證 Claude 2026-12-18 18:42 +08:00：審 #379 規劃 14D（head `b903f6f`，base main `ae564e6`）。專案、工位、指揮室的移到垃圾桶改用 AIROOMFiles 的 `SystemTrash`，Mac 上和原本一樣呼叫系統垃圾桶，非 Mac 沒有服務時直接拒絕，不會改成永久刪除。回執的四個欄位（磁碟、編號、建立時間秒與奈秒）在 Mac 上和原本同樣用 lstat 讀，舊回執照樣認得；Linux 用 statx、Windows 用 FILE_ID_INFO，拿不到建立時間或編號超過 64 位元時拒絕，不會誤清回執。工位人工復原、快照比對、undo 檔案列舉都是原本程式搬位置，錯誤對外不變；工位多開放一個可注入搬移的公開建構式。I18 先存檔再移動的順序沒動。沒刪斷言、沒新增跳過。`Package.swift` 用建置機器判斷要不要加 Linux C 介面，交叉編譯會漏掉，記為雜項 #380。］

- **ProjectDeletionJournal 的保護服務仍是 Optional，nil 分支已走不到**（來源：#370 審查）［新增 Claude 2026-12-18 11:14 +08:00］（issue #371）
  - 沒有實際測出來過，是靜態審查發現的疑慮。#370 之後 `LocalStateStore` 一定有裝置保護服務，`ProjectDeletionJournal.protector` 卻還是 Optional，兩個 `guard let protector` 分支走不到。行為沒錯，只是型別比實際寬；可在 #284 後續批次改成非 Optional。
  - ［解決 Codex 2026-12-18 18:38 +08:00：[c19d2be](https://github.com/GangeWang/AI-Room-Native/commit/c19d2bed9691b1b08aa1f983676b2d93428f17c9) ProjectDeletionJournal 改為必要的 StateProtector，移除兩個沒有保護服務的分支。］
  - ［驗證 Codex 2026-12-18 18:38 +08:00：[c19d2be](https://github.com/GangeWang/AI-Room-Native/commit/c19d2bed9691b1b08aa1f983676b2d93428f17c9) Mac 用拒絕解密的替身回報找不到金鑰，確認只嘗試一次、錯誤傳出，回執位元組及中斷清單不變。R13 略過回執存在檢查時指定案例失敗，還原後通過。見[14D 驗證](docs/verification/Trash284/README.md)。］
  - ［驗證 Claude 2026-12-18 18:42 +08:00：審 #379（head `b903f6f`）。`ProjectDeletionJournal` 的保護服務改成必填，兩個 `guard let protector` 分支拿掉；唯一的建立處 `LocalStateStore` 本來就傳非空的保護服務，行為不變。原本傳 nil 的測試改成真的呼叫一個拒絕解密的替身，多驗了錯誤種類、只嘗試一次和回執內容沒被改，沒刪斷言。］

- **每個執行器的輸出解析和會話拒絕判斷做成各自型別**（來源：#163 的 SOLID 檢查）（issue #214）
  - 現在 `CLIEventAccumulator.consume` 用 `switch agent` 分執行器，`CLIProcessRunner` 另有 9 處 `agent == .xxx`，加新執行器要改好幾個地方。be706a6 之前就是這樣，不是 #163 引入的。
  - 原排程接在 [Mac 交接](docs/HANDOFF_MAC.md) 的九項搬移之後。
  - ［歸類 Codex 2026-12-14 19:57 +08:00］規劃 02。保留共用取消、逾時和交付順序，逐家重播輸出、拒絕續談和重試。這一步不擋 03，外部程序的接線在 15 處理。
  - ［調整 Codex 2026-12-14 20:23 +08:00］移到 B，在 15 之前獨立完成。既有認領保留，不影響 A 的入口與驗收。
  - ［解決 Codex 2026-12-18 09:44 +08:00：[d6f276e](https://github.com/GangeWang/AI-Room-Native/commit/d6f276eab3c30d3d5ae3d2ac7a4e34ee07fd3085) 依執行器分開處理事件、拒絕續談與結果，保留共用取消、交付和重試順序。平台程序與環境接線由 #285 處理。］
  - ［驗證 Codex 2026-12-18 09:44 +08:00：[d6f276e](https://github.com/GangeWang/AI-Room-Native/commit/d6f276eab3c30d3d5ae3d2ac7a4e34ee07fd3085) 在 Mac 以 13 項新增測試對照拆分前後，預設全量 1,273 通過、17 跳過、零失敗，另補跑 7 項通過。無畫面 231、Release 重點 141、SwiftPM 兩種組態、16 組反向與還原、agy 實機續談及 OBS 錄影均通過。見[逐項紀錄與未測範圍](docs/verification/CLIEvents214/README.md)。］

- **Mac 按 ⌘＋數字鍵盤 Enter 只會確認選字，不會送出**（來源：#359 A-6）［新增 Claude 2026-12-17 20:56 +08:00］（issue #362）
  - 真人用實體鍵盤在工位、茶歇室、主持人欄都測過：左、右 Command 加數字鍵盤 Enter 只能確認選字，不能送出。改按主鍵盤 Return 就正常。主持人欄單按 Return 或數字鍵盤 Enter 都能送出，這是那一欄的設計。
  - 原因是讀程式推論的：選字保護把數字鍵盤 Enter 當成 Return，送出快捷鍵卻只認主鍵盤 Return。
  - 修之前要先決定數字鍵盤 Enter 算不算送出鍵。
  - ［解決 Codex 2026-12-17 23:53 +08:00：把三欄符合送出條件的 ⌘＋數字鍵盤 Enter 轉給原本的 ⌘Return 快捷鍵，保留組字、長按及焦點保護。見 [a9ad159](https://github.com/GangeWang/AI-Room-Native/commit/a9ad159cc58e5463ce9db320f33079359d435646)。］
  - ［驗證 Codex 2026-12-17 23:53 +08:00：[a9ad159](https://github.com/GangeWang/AI-Room-Native/commit/a9ad159cc58e5463ce9db320f33079359d435646) Mac 上以 U+0003 和鍵碼 76 驗工位、茶歇及主持人。基準三案漏送，修後第一下留稿、第二下各收一筆，已確認稿直接送一次。四組反向逐次還原後 20/20。全量與 OBS 本機錄影結果見[驗證紀錄](docs/verification/MacUI362-364/README.md)。尚無真人修後複驗。］
  - ［驗證 Claude 2026-12-18 00:06 +08:00：審 #366（`105727f`，`macos` 樹 `d5695eb`）。在乾淨的 worktree 重跑全量 1,258 通過、17 跳過、0 失敗，無畫面 231/231，Release 重點 80/80。換回 1677ede 的 `CompositionShortcut.swift` 後 7 項中 6 項失敗，還原後 7/7。另外補測筆電 fn＋Return 會多帶的 `.function` 旗標，三種旗標組合都只送一次。全部是合成事件；擁有者在預覽版 932 親自確認，⌘＋數字鍵盤 Enter 的表面行為和 ⌘Return 一致。］

- **「舊版專案紀錄」彈窗：點專案清單空白處會跑版，整頁也偏粗糙**（來源：#359 驗收途中）［新增 Claude 2026-12-17 22:58 +08:00］（issue #364）
  - 點清單空白處會取消選取。右邊換成空白頁後，整塊內容縮小，並置中在彈窗裡。
  - 只動到 UI 層（`AIROOMNative`），不需要改 core 和存檔格式。
  - ［解決 Codex 2026-12-17 23:53 +08:00：取消選取時右欄填滿可用空間，維持彈窗偏好尺寸。補上頁首、討論提示及分則顯示。見 [a9ad159](https://github.com/GangeWang/AI-Room-Native/commit/a9ad159cc58e5463ce9db320f33079359d435646)。］
  - ［驗證 Codex 2026-12-17 23:53 +08:00：[a9ad159](https://github.com/GangeWang/AI-Room-Native/commit/a9ad159cc58e5463ce9db320f33079359d435646) Mac 獨立測試視窗以合成滑鼠實際點清單空白、再重選。深色 960 × 680 與淺色 1080 × 744 左欄都沒有移位。另驗草稿保留。兩組反向逐次還原後 4/4。全量與 OBS 本機錄影結果見[驗證紀錄](docs/verification/MacUI362-364/README.md)。尚無真人修後複驗。］
  - ［驗證 Claude 2026-12-18 00:06 +08:00：審 #366（`105727f`）。換回 1677ede 的兩個彈窗檔後 2/2 失敗，還原後 2/2。在探測副本截圖：深色 960 × 680、淺色 1080 × 744，取消選取前後左欄和彈窗大小都沒變。擁有者在預覽版 932 看過，UI 好多了。左欄大標題仍是「專案工作區」，這是原本的設計，留給擁有者決定。］

- 在 Mac 實機走完整流程：還原、取消、只在記憶體編輯、重試還原、確認、結束 App、直播、各執行器跑一輪。（issue #236）
  - ［調整 Codex 2026-12-15 12:34 +08:00］同版正式安裝，另驗重開、茶歇、排程、評審、比稿、比較方案、專案與指揮室。由 AI Room 控制 OBS 本機實錄並解碼，記錄字幕、語音、VTS、停止和設定復原。ZCode 僅離線，未測項目另列原因。
  - ［驗證 Codex 2026-12-15 17:07 +08:00：6187a5f 正式安裝版已走過取消、暫改、重試、確認和重開，另驗四個執行器、雙 VTS 啟動及 OBS 實錄。工位輸入發現 [#316](https://github.com/GangeWang/AI-Room-Native/issues/316)。其餘流程、聲音、動作及最後版本重測見[驗收紀錄](docs/verification/MacAcceptance313.md)。］
  - ［調整 Codex 2026-12-15 18:16 +08:00］最終候選實機工位包含 [#316 全形覆寫與半形對照](docs/verification/DeskInput316.md)，在正式安裝版用合成資料手動鍵入，核對選字、切頁及重開。
  - ［調整 Codex 2026-12-15 19:45 +08:00］依 [#320 的焦點與復原複驗](docs/verification/DeskInput316.md#焦點與復原複驗)，正式安裝版用合成文字核對開新話題和還原的焦點、送出後 ⌘Z、重做及注音選字時 ⌘Return 的實際順序。
  - ［調整 Codex 2026-12-15 20:28 +08:00］補驗 #321–#323。用兩個舊專案與兩位成員核對切換、復原、續打及重開後的內容。茶歇室與舊專案用真實輸入法對照組字中、確認和取消後送出，核對畫面、實際收件者與保存內容。四個彈窗關閉重開作對照。
  - ［驗證 Codex 2026-12-16 00:47 +08:00：[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 安裝 0.5.1（846），以合成存檔啟動、結束及重開，損壞檔顯示停止寫入且原檔保留。另驗四個 CLI、三種圓桌、指揮室、語音、VTS 與 OBS 本機錄影解碼。macOS 待使用者認證，正式 UI 的還原決定、鍵鼠、組字、跨頁與各流程實際操作尚未驗完。詳見[驗收與交接](docs/verification/MacA279/README.md)。］
  - ［驗證 Codex 2026-12-16 21:36 +08:00：以 [c02fd33](https://github.com/GangeWang/AI-Room-Native/commit/c02fd334a3d95e64f84e9c8fc8772920bfecc701) 安裝 907，核對加密還原與重開、四工位、三種圓桌、九個編輯欄、新舊專案、指揮室、VTS、語音及兩次 OBS 本機實錄。全量 1,229 通過、17 預設跳過，另補 13 項，剩 4 項 ZCode。XCUITest 補驗三個欄位後發現 #356，待覆核，保留本單。[實機操作](docs/verification/MacFinalA/UI.md)］
  - ［驗證 Codex 2026-12-17 10:34 +08:00：[e5eda54](https://github.com/GangeWang/AI-Room-Native/commit/e5eda54ac03b7f705470428bd701259555ae620f) 安裝 0.5.1（924），重驗工位、茶歇室、主持人欄、三筆原誤送、還原取消與重試、重開、四個真實工位及 OBS 兩段實錄。列明合成組字差異、Gemini 回覆尾端換行及沿用的舊版範圍。[924 驗收](docs/verification/MacASignoff/README.md)。待 Claude 複驗及 #359。］
  - ［驗證 Claude 2026-12-17 11:59 +08:00：自建並安裝 [e5eda54](https://github.com/GangeWang/AI-Room-Native/commit/e5eda54ac03b7f705470428bd701259555ae620f) 的 0.5.1（924），簽章與 41 檔逐檔核對。在隔離資料重驗三欄雙按、三筆原誤送、備份拒絕取消與恢復、重開、四個真實工位及 OBS 兩段實錄（含雙停止）。Claude 工位回覆多一段道歉（模型誤叫一次工具被權限擋下），Gemini 尾端多一個換行，其餘兩位逐字相同。和 Codex 的送鍵方式、組字結果與未測項目見[複驗留言](https://github.com/GangeWang/AI-Room-Native/pull/361#issuecomment-7794562424)。待 #359。］
  - ［解決 Codex 2026-12-17 23:23 +08:00：兩方各自重驗 924 正式安裝版與 OBS 本機錄影，真人補驗見 #359。四項 ZCode 真實帳號測試因帳號限制未跑。見 [PR #361](https://github.com/GangeWang/AI-Room-Native/pull/361)。］
  - ［驗證 Claude 2026-12-18 00:25 +08:00：依上面 2026-12-16 11:56 的規劃建立 [A 段基線](docs/verification/ABaseline/README.md)，固定在 #366 合併點 06b37de（`macos` 樹 `d5695eb`）。在 Mac 上預設全量 1,277 項：1,260 通過、17 跳過、0 失敗；無畫面 231/231。924 的 1,267 個名稱全部都在，結果逐項相同。新增 0.6.0 合成存檔，補上指揮室和額度等待。反向驗證五組（樣本兩組、Core 兩組、0.4.0 一組），每組都會失敗，還原後通過；其中「存檔時丟掉無法辨識的房間」這種錯，0.4.0 樣本抓不到。這次沒有重跑實機，924 之後只有 #366 改了 App 的三個檔。］

- **建立無畫面的測試入口，驗證替換 Mac UI 後行為一致**（規劃 03、12）［新增 Codex 2026-12-14 19:55 +08:00］（issue #279）
  - 先讓同一份合成存檔能在 Mac 介面和無畫面測試端執行相同操作，分成起步和里程碑 A 兩次驗收。
  - 起步先驗載入三態和單一工位，通過即可往下做。其餘流程接好後，不建置 AIROOMNative 也能跑完整流程，逐項比對接受與拒絕、事件、持久化和外部命令。
  - ［調整 Codex 2026-12-14 20:23 +08:00］03 在搬移前用 Mac 宿主固定行為基準，記下提交、合成輸入、可控時鐘、接受或拒絕、事件順序、落盤資料與外部命令。列出各操作仍需 App 的原因。12 由 Mac 與無畫面端各自對照同一份基準，彼此比對只作補充。
  - ［驗證 Codex 2026-12-14 21:42 +08:00：規劃 03 在 Mac 驗證 [120c267](https://github.com/GangeWang/AI-Room-Native/commit/120c26708e719a48a4bc9583bdf245d60727e971)，兩個宿主各自符合 16 個固定檢查點，草稿計時和反向驗證通過。Mac 全量 971 項，954 通過、17 既有跳過、0 失敗，無畫面套件另跑兩項通過。詳見[重播方式與操作盤點](docs/verification/DeskReplay.md)。規劃 12 尚未驗收，本單保留。］
  - ［驗證 Claude 2026-12-14 22:03 +08:00：靜態審查 #291（`b2aefcf`）。產品碼只在 `DeskStore`、`WorkbenchModel` 各加一個預設 nil 的 `draftScheduler`，傳到 `ChatDraftBook` 時 nil 仍換成原本的 `MainDraftScheduler`，正式 App 行為不變。16 個檢查點逐欄核對（正常 6、還原 6、取消 4），兩個宿主讀同一份 JSON、不會自動更新預期值；草稿計時用可控時鐘，799／800 毫秒和還原後不回寫都有斷言。macOS CI 971 項（954 通過、17 跳過、0 失敗），和 main `86698bc` 逐名比對只多兩項 `DeskReplayTests`；`Scripts/test-headless.sh` 在獨立套件另跑同兩項通過。反向驗證照 Codex 紀錄，我沒有重跑。無畫面宿主的啟動、還原步驟和 `canRestore` 是測試裡另寫的組裝，通過代表 Core 加這份組裝符合基準，正式的無畫面呼叫端仍待 #281、#286。審核通過，本單照 Codex 說法保留到規劃 12。］
  - ［調整 Codex 2026-12-15 12:34 +08:00］#283 完成後，先以同一個候選提交做 Mac 完整驗收，再簽核 #279 規劃 12，之後才進入 B。沿用 #235、#236、#237 分別留證，若有修正須以最後版本重驗受影響流程。
  - ［調整 Codex 2026-12-15 20:28 +08:00］[文字框盤點](docs/verification/MacEditorInventory.md) 在 #320 前後都驗到 #321、#322、#323，排在 Mac 全量驗收前。輸入法、焦點與復原紀錄由 Mac 驗證，無畫面端核對接受或拒絕、事件、持久化與外部命令。規劃 03 的紀錄沿用，12 仍待簽核。
  - ［驗證 Claude 2026-12-15 20:40 +08:00：靜態審查 #324（`dbbb2c0`），只改 TODO 與 MacEditorInventory.md。盤點表八個文字框的連結行號逐一對到 `TextEditor`；#321 由程式確認：LegacyProjectStore 只有一份 `workflowDiscussionDraft`，不分專案，只在討論成功送出後清空，切到 B 後送出就會進 B。九條復原越界加上五條其他失敗共 14 案，和清單相符，越界的機制與 #320 首審在工位重現的 NSRangeException 相同；A 段 7 張加兩張選項共 9 張，開啟中 issue 38 張與文件相符；規劃 03 的驗證紀錄存在。25 個額外案例沒有放進測試目標，我沒有重跑。修 #321–#323 時建議把對應案例轉成正式測試。審核通過。］
  - ［調整 Codex 2026-12-15 21:07 +08:00］#321 之後先重構工位編輯器。#322、#323 共用元件，一併納入九條越界、兩條跨對象寫入和兩條組字誤送回歸測試。兩個輸入問題仍由修復 PR 結案。
  - ［驗證 Codex 2026-12-15 21:44 +08:00：依 [#324 審查](https://github.com/GangeWang/AI-Room-Native/pull/324#issuecomment-7735280039) 抽出共用編輯器，這一輪只接工位。Mac 上以 49b2cb5 比對程式樹 `c449e83`，既有 1,070 筆結果相同，新增四案全過。Debug 專項 36/36、Release 30/30、反向驗證 9/9，OBS 本機錄影 5.250 秒並解碼復原。見[驗證清單](docs/verification/SharedDraftEditor.md)。#322、#323 和規劃 12 仍待完成。］
  - ［驗證 Claude 2026-12-15 21:57 +08:00：審查 #326（`f2dcdaa`），純重構。`DeskDraftEditor` 改名為泛型的 `DraftEditor<Target: Equatable>`，只拿掉對 `DeskStore.InputTarget` 的相依，方法內容逐行相同；呼叫端仍只有 ChatView，Core、存檔格式、WorkbenchModel 都沒動，文件裡指向舊檔名的連結改成固定 commit。macOS 全量 1069 項（1052 通過、17 跳過、0 失敗），和 main `49b2cb5` 逐名比對只多 4 個 DraftEditorTests；無畫面重播 5 項通過；泛型 NSTextView 子類的 `@objc` 回應在 Release 建置也正常，DraftEditorTests、DeskInputTests、LegacyDiscussionDraftTests 共 30 項通過。反向驗證三項：目標換了但文字相同時不重設 3 項失敗、拿掉文字框自己的 `undo:` 3 項、不跟隨呼叫端停用 1 項，每項都有 DraftEditorTests 的案例抓到；還原後 30 項通過。#325 審查提的討論按鈕測試與討論欄停用不在這個 PR，照 PR 說明留給 #322、#323 的修正 PR。審核通過。］
  - ［驗證 Codex 2026-12-16 00:47 +08:00：[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 兩個宿主各自核對 16 個固定檢查點。改錯第五筆呼叫次數，兩端都只有指定重播失敗，還原後 5/5 及 139/139。無畫面套件另驗主要流程與框架連結。待 #236 正式版操作和最後邊界核對，規劃 12 保留。詳見[驗收與交接](docs/verification/MacA279/README.md)。］
  - ［驗證 Codex 2026-12-16 11:56 +08:00：[9661fb7](https://github.com/GangeWang/AI-Room-Native/commit/9661fb7d2b2b043eb062d19b54e839ab4e0101a8) 收回 App 存檔與工作旗標寫入入口，由 Core 記錄用量。Mac 1,143 通過、17 既有跳過，無畫面 150/150，重點和 Release 各 195/195。九組反向逐次還原 4/4，OBS 本機錄影 5.317 秒，完整解碼及設定復原通過。[驗收紀錄](docs/verification/MacState279/README.md)。顯示訊息與本地化分離仍待完成。］
  - ［調整 Codex 2026-12-16 11:56 +08:00：規劃 12 的程式完成後，使用同一最終候選版完整重跑 #236 與 #279，覆核 #235、#237，通過再建立 A 段基線。固定提交、macos 目錄樹、測資、重播、逐名結果、實機與未驗項目，供 B 段對照。］
  - ［驗證 Claude 2026-12-16 11:59 +08:00：審 #339（head 38c7b25）。App 端已沒有寫存檔和工作旗標的入口，正式程式寫 storageAvailable 的仍只有 Core 三處；用量改由 Core 記錄，行為和原本一樣（不另外存檔）。測試沒刪斷言、沒新增跳過。新雜項 #340（推論）。］
  - ［驗證 Codex 2026-12-16 12:22 +08:00：[e0edac3](https://github.com/GangeWang/AI-Room-Native/commit/e0edac3ce27ae82fec16583308f482b1c369d498) 茶歇室、圖片、排程和圓桌改傳原因與參數，由 Mac 處理顯示。Mac 1,152 通過、17 既有跳過，無畫面 153/153，Debug 和 Release 重點各 176/176，11 組反向逐次還原 11/11，OBS 本機 5.184 秒完整解碼及設定復原通過。[逐項紀錄](docs/verification/MacRoom279/README.md)。其餘顯示分離、同版總驗收與 A 段基線待完成。］
  - ［驗證 Claude 2026-12-16 12:29 +08:00：審 #341（head 81e3a01）。Core 改傳 RoomReport、RoomNotice、RoomProgress，Mac 的 RoomPresentation 照原本的中英文逐條輸出，字串、數字格式、語言取法都和原本相同；存檔、房間紀錄、提示詞沒動。測試把文字比對換成事件比對，文字移到 RoomPresentationTests，沒少斷言、沒新增跳過。新雜項 #342（英文介面仍只有中文的幾則，be706a6 就有）。］
  - ［驗證 Codex 2026-12-16 12:50 +08:00：[ee1c0b9](https://github.com/GangeWang/AI-Room-Native/commit/ee1c0b96ab77ff1a59771e90eba4a45f71c2fe98) 工位、備份、成員和更新提醒的 52 處回報由宿主呈現。修正自審發現的兩項同步切換語言回歸，原版與修正後各 5/5。Mac 1,164 通過、17 既有跳過，無畫面 166/166，Debug、Release 重點各 243/243，15 組反向逐次還原 12/12。OBS 本機錄影 5.317 秒完整解碼、設定復原通過。[逐項紀錄](docs/verification/MacDesk279/README.md)。其餘領域和 A 段總驗收待完成。］
  - ［驗證 Claude 2026-12-16 13:20 +08:00：審 #343（head 5bcebfc）。工位、備份、成員、更新提醒改傳事件，Mac 的四個 Presentation 照原本的中英文逐條輸出；還原時「完成句用舊語言、暫停句用新語言」和失敗句的語言取法也和原本一致。存檔、工作流程、提示詞、session note 沒動。測試把文字比對換成事件比對，文字移到四個 PresentationTests，沒少斷言、沒新增跳過。新雜項 #344（英文介面仍只有中文的幾則，be706a6 就有）。］
  - ［驗證 Codex 2026-12-16 13:40 +08:00：[4b889b8](https://github.com/GangeWang/AI-Room-Native/commit/4b889b8eaa3f9652dcfc9e6ec415a7924fbdb53c) 直播、OBS 和 VTS 狀態由宿主呈現，原版與本版各 6/6。Mac 1,184 通過、17 既有跳過，無畫面 179/179，Debug 和 Release 重點各 224/224。15 組反向逐次還原 14/14，OBS 本機錄影 5.250 秒解碼及設定復原通過。[逐項紀錄](docs/verification/MacLive279/README.md)。另測出兩版在 makeHub 失敗時皆殘留空暫存目錄，清理補丁和既有英文提示缺漏留待分開處理。其餘領域及 A 段總驗收待完成。］
  - ［驗證 Claude 2026-12-16 13:59 +08:00：審 #345（head f378b52）。直播、OBS、VTube Studio 的回報和狀態改傳事件，Mac 的 Live／OBS／LiveStagePresentation 照原本的中文逐條輸出；「4 分鐘」由 240 秒換算、骨架串流除錯列、154 換模型提示、OBS 斷線句都和原本相同。存檔、直播流程、提示詞沒動。測試把文字比對換成事件比對，文字移到 LivePresentationTests、LiveOutputCompatibilityTests，沒少斷言、沒新增跳過。新雜項 #346（makeHub 失敗留下空暫存目錄，Codex 兩版都重現過）、#347（英文介面仍只有中文的直播提示，be706a6 就有）。］
  - ［驗證 Codex 2026-12-16 14:23 +08:00：[b8819ba](https://github.com/GangeWang/AI-Room-Native/commit/b8819ba7028c94990a216e290549f5f12b43a1a8) 專案、指揮室與額度的 49 處回報改由 Mac 顯示。Mac 1,199 通過、17 既有跳過，無畫面 182/182，Debug 和 Release 重點各 243/243，兩版各 6/6，16 組反向逐次還原 16/16，OBS 本機 5.184 秒完整解碼及設定復原通過。[逐項紀錄](docs/verification/MacProjects279/README.md)。共用字典、四處文字判斷及同版總驗收仍待完成。］
  - ［驗證 Claude 2026-12-16 16:26 +08:00：審 #348（head 9f78f9c）。專案、舊專案、額度和指揮室的回報、進度、通知改傳事件，Mac 的 ProjectPresentation、CommandPresentation 照原本的中英文逐條輸出；指揮室通知和錯誤在發生時記下語言，提問仍先取 200 字，交回優先用 PR 網址再退回分支名；額度存檔的階段文字仍由 Core 用原格式寫。存檔、工作流程、提示詞沒動。測試把文字比對換成事件比對，文字移到兩個 PresentationTests 和 ProjectOutputCompatibilityTests，沒少斷言、沒新增跳過。新雜項 #349（英文介面仍只有中文的專案提示，be706a6 就有）。］
  - ［驗證 Codex 2026-12-16 15:52 +08:00：[565e76e](https://github.com/GangeWang/AI-Room-Native/commit/565e76e08bde785d192fb7edeb6dbb47af6a2c1d) 修正四處文字判斷和舊任務遲到回呼。原版十案失敗六案，修後 10/10。Mac 1,209 通過、17 既有跳過，無畫面 192/192，Debug、Release 重點各 135/135，12 組反向逐次還原 10/10，OBS 本機實錄 5.317 秒解碼及復原通過。[逐項紀錄](docs/verification/MacStreams279/README.md)。#236 與 #279 同版總驗收仍待完成。］
  - ［驗證 Claude 2026-12-16 16:44 +08:00：審 #350（head d3ca59b）。工位、會議紀要、直播和舊專案改成每次請求各自記錄已收到的字數（ReplyProgress），拿掉四處用顯示文字判斷是否覆寫的條件；空片段不寫，第一個片段可短於提示；最終結果和失敗訊息一律寫入。遲到回呼由工位的 activeRuns、舊專案的 projectRunID、房間的進行中狀態擋下，三處在寫入最終結果和清掉狀態之間都沒有等待點。執行器遇到空的最終回覆會拋錯，所以不會用空字串蓋掉進度。存檔、提示詞沒動。測試沒少斷言、沒新增跳過，新增 StreamOutputCompatibilityTests 和一個直播測試。沒有新雜項。］
  - ［驗證 Codex 2026-12-16 15:59 +08:00：[59b1e8a](https://github.com/GangeWang/AI-Room-Native/commit/59b1e8afa62b73d9e6a415ebc95da3907db67306) 拆分 129 鍵，57 處呼叫逐一核對。搬移前後各 23/23，Mac 1,214 通過、17 既有跳過，無畫面 194/194，Debug 與 Release 重點各 312/312，10 組反向逐次還原 7/7。單獨建置 Core、OBS 本機 5.184 秒解碼及復原通過。[逐項紀錄](docs/verification/MacCatalog279/README.md)。#236 與 #279 同版總驗收仍待完成。］
  - ［驗證 Claude 2026-12-16 17:04 +08:00：審 #351（head 47e6290）。畫面字典 LocalizedUI 搬到新模組 AIROOMPresentation（只依賴 Core），Core 不再引用；8 個會寫進存檔的雙語文字改由 Core 的 ArchiveText 提供，英文和原字典逐字相同，英文介面查不到時也會退回 ArchiveText。其餘 44 處原本就查不到英文、會照原文輸出，改成直接寫原文，結果不變（含茶歇室三種自然結束理由）。存檔、提示詞沒動。測試沒少斷言、沒新增跳過，三處改成直接比對原文；架構測試加上 Core 不得匯入 AIROOMPresentation、AIROOMNative。英文缺漏仍由 #342、#344、#349 追蹤。沒有新雜項。］
  - ［驗證 Claude 2026-12-16 19:33 +08:00：A 段最後核驗的靜態部分，終點 main `1722b7b`（`macos` 樹 `25a181e`，和我驗過全量 1,231 項的 `39d49eb` 相同）。讀完 be706a6 以來 85 個 PR 的留言和 318 個提交，開啟中的 37 張 issue 和 TODO 一一對應；累積差異重做 FullReview 的檢查，存檔旗標只剩 Core 會寫、App 不再直接改存檔、原有 770 個測試名稱都還在；SOLID 逐項核對；文件連結、固定提交連結、PR／issue 編號全部對得上。沒找到這串引入的新錯誤；另記 be706a6 就有的 #353，以及 #347 的補充。實機與 #236 等 GPT 驗完再覆核，本單保留。見[報告](docs/verification/FinalReview-1722b7b.md)。］
  - ［驗證 Codex 2026-12-16 21:36 +08:00：[#355 合併版 c02fd33](https://github.com/GangeWang/AI-Room-Native/commit/c02fd334a3d95e64f84e9c8fc8772920bfecc701) 的 Mac 與無畫面端各符合 16 筆凍結預期。改錯第 5 筆時兩端均只有指定案例失敗，還原後 5/5、231/231。相對 #355 清單 1,477 筆預設結果一致。正式安裝版 #236 發現 #356，規劃 12 尚未簽核。[候選驗收](docs/verification/MacFinalA/README.md)］
  - ［驗證 Codex 2026-12-17 10:34 +08:00：[e5eda54](https://github.com/GangeWang/AI-Room-Native/commit/e5eda54ac03b7f705470428bd701259555ae620f) 兩宿主各符合 16 筆固定預期，同樹副本改錯第 5 筆兩端各只失敗一項，還原後 5/5 和 231/231。Mac 全量 1,250 通過、17 原跳過另補過 13 項，僅剩 4 項 ZCode。核對狀態不變量 45 列。[924 驗收](docs/verification/MacASignoff/README.md)。規劃 12 待後兩方簽核。］
  - ［驗證 Claude 2026-12-17 11:59 +08:00：獨立重驗 [e5eda54](https://github.com/GangeWang/AI-Room-Native/commit/e5eda54ac03b7f705470428bd701259555ae620f)。全量 1,250 通過、17 原跳過，無畫面 231/231，Debug、Release 重點各 502/502，四批逐名對照 0 差異。同樹副本改錯第 5 筆，兩端各只有 testRecordedDeskAndRecovery 失敗，還原後 5/5、231/231。狀態不變量 45 列、macOS 變更路徑 249 列與自行重算一致。同源替身 3 項、live 12＋4 項、雙 VTS 1 項全過，四個執行器 exact 均為 true。雙 VTS 會回寫 OrangeBlossom.vtube.json，經使用者同意後已還原。[複驗留言](https://github.com/GangeWang/AI-Room-Native/pull/361#issuecomment-7794562424)。規劃 12 待 #359。］
  - ［解決 Codex 2026-12-17 23:23 +08:00：兩個宿主各自核對 16 筆固定預期，兩位驗證者均確認反向測試會失敗、復原後通過。A 段以 924 為基準，獨立跨平台建置留給 #286。見 [PR #361](https://github.com/GangeWang/AI-Room-Native/pull/361)。］

- **只能由真人做的 Mac 驗收：輸入法、實體鍵盤、滑鼠、外觀、聽感、VTS 授權**（來源：#358 複審、#236）［新增 Claude 2026-12-17 09:26 +08:00］（issue #359）
  - 轉錄自 [Claude 的 #359](https://github.com/GangeWang/AI-Room-Native/issues/359)。在兩位代理都完成 #236 和 #279 後，由 GangeWang 使用正式安裝版與隔離合成資料親自驗收，保留原主檔與正式直播設定。完整操作及預期見該單。
  - 工位、茶歇室及主持人欄用實體鍵盤驗選字中雙按、先確認再送、Esc、長按、右 Command 及數字鍵盤 Enter。核對觀眾欄不送主持人發言。點選輸入法候選字後若多留一次稿，記錄能否接受。常用的其他輸入法各驗一次，未使用的註明略過。
  - 選字期間驗全形與半形、復原重做、新話題、焦點、切換兩位成員和兩個舊專案、四個彈窗及實際收件者。另核對主持人欄在深淺色下的焦點外框、組字底線和候選視窗，親聽語音及中止效果，親自處理 VTS 首次授權並核對動作與表情。
  - 完成後請由本人在本項下方註明驗證署名、時間、版本與結果。若發現問題，另開 issue 追蹤。
  - ［驗證 柑橘 2026-12-17 23:12 +08:00：在這台 Mac 用 `/Applications` 的正式安裝版 0.5.1（924，[e5eda54](https://github.com/GangeWang/AI-Room-Native/commit/e5eda54ac03b7f705470428bd701259555ae620f)），以隔離主目錄和合成資料，照 #359 親自走過。用實體鍵盤和系統注音輸入。Claude、Codex 前段接本機替身，E 改用真帳號。結果如下：
    - 選字中的 ⌘Return：工位、茶歇室、主持人欄都符合預期。唯一的例外是 ⌘＋數字鍵盤 Enter，三欄都只會確認選字、不會送出，另開 #362。
    - 選字期間的編輯：全形與半形、復原與重做、開新話題、焦點、兩位成員和兩個舊專案之間切換、四個彈窗、實際收件者，都符合預期。
    - 外觀：深色和淺色都沒有意見。
    - 聽感：Mac 內建語音不合格，換 TTS 引擎另開 #363。
    - VTS：兩個 VTS 的授權都是本人按 Allow。試演和真帳號直播中，角色的動作和表情都跟著發言。
    - 其他輸入法：平時不用，本輪略過，另開 #365 徵求協助。
    - 途中發現「舊版專案紀錄」彈窗點清單空白處會跑版，另開 #364。
    - 正式主檔驗收前後雜湊相同（fe8634db…）。VTS 啟動與關閉時回寫了 OrangeBlossom 兩個檔案，只有儲存時間和次數不同，本人決定不還原。］
  - ［解決 Codex 2026-12-17 23:23 +08:00：依柑橘本人驗收紀錄結案。數字鍵盤、語音聽感、舊專案跑版與其他輸入法分由 #362、#363、#364、#365 繼續追蹤。見 [PR #361](https://github.com/GangeWang/AI-Room-Native/pull/361)。］

- **Mac 工位顯示「先完成選字」時按 ⌘Return，部分操作仍會送出內容**（來源：#236 正式版 907）［新增 Codex 2026-12-16 21:33 +08:00］（issue #356）
  - 兩輪 XCUITest 共 14 筆，兩筆不按鍵均未送出。12 筆快捷鍵有 3 筆收到完整內容並留在歷史。按鍵前最近一次取樣有焦點且傳送停用。待獨立核對按鍵、選字結束與實際送出的順序，尚未判定成因。[實測及重現](docs/verification/MacFinalA/IME.md)
  - ［調整 Codex 2026-12-16 22:03 +08:00：依 [#357 二審](https://github.com/GangeWang/AI-Room-Native/pull/357#issuecomment-7773159526) 補回 #320 的既有時序。使用者決定按下 Command 時若仍在組字，這次 ⌘Return 只確認、不送出。範圍含工位、茶歇室和直播主持人插話。舊專案沒有綁定這個快捷鍵。］
  - ［解決 Codex 2026-12-16 23:57 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/356#issuecomment-7773332645)。[0812fc1](https://github.com/GangeWang/AI-Room-Native/commit/0812fc150e64293b941ec49c390e60fde7bc39a0) 在工位、茶歇室及主持人插話統一處理選字中的 ⌘Return，第一次確認留稿，下一次才送出。］
  - ［驗證 Codex 2026-12-16 23:57 +08:00：macOS 27.3 暫裝 911，以系統注音、XCUITest 和桌面按鍵核對三欄八組雙按發言全文。Mac 全量 1,246 通過、17 預設跳過，無畫面 231、重點兩種組態各 101 通過，18 次反向、OBS 實錄及還原 907 通過。[結果與界線](docs/verification/Composition356/README.md)］
  - ［驗證 Codex 2026-12-17 00:05 +08:00：同步 #357 後，在 [947c1cc](https://github.com/GangeWang/AI-Room-Native/commit/947c1cca353d7528d2b9d79d958152f6b18e59e2) 重跑 Mac 全量、無畫面與 OBS 本機實錄。1,495 筆具名測試逐項對照 911，結果一致，無新增跳過。[同步後複驗](docs/verification/Composition356/README.md#同步-main-後複驗)］
  - ［驗證 Codex 2026-12-17 08:56 +08:00：回應 [#358 審查](https://github.com/GangeWang/AI-Room-Native/pull/358#issuecomment-7777778309)，[a33ef03](https://github.com/GangeWang/AI-Room-Native/commit/a33ef0370ce42ad74b5e17f3eb8c4d3f8905ecaf) 補兩項 AppKit 事件監看測試。macOS 27.3 全量 1,248 通過、17 既有跳過，無畫面 231、反向 24 組、主持人欄 16 組對照及 OBS 實錄通過。[複驗結果](docs/verification/Composition356/Monitor.md)］
  - ［驗證 Claude 2026-12-17 09:23 +08:00：複審 #358（`5bad112`）。產品碼和 `26e4199` 相同，只補兩項走 `NSApp.sendEvent` 的監看測試。macOS 全量 1,265 項（1,248 通過、17 跳過、0 失敗），逐名對照 cases.tsv 0 差異。反向驗證六組：回呼直接放行、丟掉 filter 回傳值、遮罩拿掉 flagsChanged、拿掉 keyUp、detach 不解除，都被新測試抓到，每組還原後核對 SHA-256；遮罩拿掉滑鼠事件仍全過，後果是點擊後多留一次稿，不擋合併。兩項新測試連跑三輪後主選單已還原、沒有可見視窗；主持人欄 16 組外觀重跑逐位元組相同。沒有重做真實注音、真人鍵盤或 OBS 實錄。審核通過。[複審](https://github.com/GangeWang/AI-Room-Native/pull/358#issuecomment-7791587554)］
  - ［驗證 Codex 2026-12-17 09:38 +08:00：回應 [#358 複審](https://github.com/GangeWang/AI-Room-Native/pull/358#issuecomment-7791587554)，[540d383](https://github.com/GangeWang/AI-Room-Native/commit/540d38322666b9f9ffacbcd225535762640acf53) 補左右鍵監看。移除兩鍵時原 19 項仍通過，只有新增兩項失敗。Mac 全量 1,250 通過、17 既有跳過、0 失敗，無畫面 231 項、反向 29 組及 OBS 本機實錄通過。[重跑與逐項結果](docs/verification/Composition356/Mouse.md)］
  - ［驗證 Claude 2026-12-17 09:45 +08:00：三審 #358（`e0af803`）。產品碼仍是 `f4fbcf0`，只補左右鍵兩項經 `NSApp.sendEvent` 的點擊測試，測試視窗在 `sendEvent` 攔下點擊，不進文字欄追蹤。macOS 全量 1,267 項（1,250 通過、17 跳過、0 失敗），逐名對照 cases.tsv 0 差異。反向驗證四組：遮罩拿掉滑鼠事件（上次全過，這次兩項新測試失敗）、點擊不解除保留、只認右鍵、解除後吞掉點擊，都被抓到，和 C25–C29 一致，每組還原後核對 SHA-256。清理探測兩個重跑通過，整組連跑五輪各 23/23。真人鍵鼠與注音留給 #359，OBS 實錄沒有重跑。審核通過。[三審](https://github.com/GangeWang/AI-Room-Native/pull/358#issuecomment-7792030180)］

- **專案審查回覆不是 JSON 時，「不通過」會被當成通過**（來源：A 段最後核驗）［新增 Claude 2026-12-16 19:33 +08:00］（issue #353）
  - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就是這樣，不是這串造成的。
  - `ProjectFlowEngine.parseReview` 遇到不是 JSON 的回覆時用 `text.contains("通過")` 判斷，「不通過」「未通過」也會算通過，任務會被當成驗收通過。這條備援路徑沒有測試；模型多常不回 JSON 沒有測過。
  - ［解決 Codex 2026-12-16 19:57 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/353#issuecomment-7769296366)。[49e4363](https://github.com/GangeWang/AI-Room-Native/commit/49e4363d384f53bf2d8a2634cb91544a60280c33) 只採信整份 JSON 的明確決定。無法判讀時保留原工作副本並停在複核，按繼續只重試審查。到達退回上限也不會因缺少決定而合併。］
  - ［驗證 Codex 2026-12-16 19:57 +08:00：原版重現「不通過」進入驗收，修後測否定句、錯誤格式、缺少決定、達上限與存檔重載續審。Mac 1,223 通過、17 既有跳過、0 失敗，無畫面 226/226，重點 Debug、Release 各 113/113。兩項修正共九組反向，各次還原後 10/10。OBS 本機錄影 5.317 秒，字幕、停止、解碼與還原通過。[逐案測試及反向驗證](docs/verification/ReviewAndRig/README.md)。］
  - ［驗證 Codex 2026-12-16 20:23 +08:00：[PR #355 二審](https://github.com/GangeWang/AI-Room-Native/pull/355#issuecomment-7770101690) 後於 [a0c2c2b](https://github.com/GangeWang/AI-Room-Native/commit/a0c2c2b0b4284f4ffc6fee7d482812a94b0e5a55) 修復整份複核 JSON 的引號與換行容錯、開頭標記尾端空白、暫停至續審前的原文保存與展開顯示。仍拒絕夾帶說明的回覆。Mac 1,229 通過、17 既有跳過、0 失敗，無畫面 231/231，兩種組態重點各 119/119。17 組反向各命中且每次還原 16/16。OBS 本機錄影 5.184 秒，字幕、中止、解碼及還原通過。[完整驗證和未測範圍](docs/verification/ReviewAndRig/README.md)］
  - ［驗證 Claude 2026-12-16 20:32 +08:00：審 #355（head 3b6c57a，程式 a0c2c2b）。二審退回的引號、字串內換行已恢復：整份回覆嚴格解析失敗時才對同一份內容修補，否定句裡的 JSON 範例、前後夾說明文字仍判為無法判讀；fence 行尾空白可接受。無法判讀時停在 `failedAt = reviewing`，原文只存在任務的 error 欄，不進會議室或重試提示，繼續時只重做複核。全量 1,246（1,229／17／0）、無畫面 231/231，都和 cases.tsv 逐名相同；自做反向四項（拿掉修補、拿掉 CRLF、丟掉原文、任何階段都拆詳情）都抓到，還原後全過。沒用真實模型測回覆格式。］

- **ArchiveStore 的 storageAvailable 還能直接寫，正式程式碼已經沒人用**（來源：be706a6 完整審查）［新增 Claude 2026-12-16 08:18 +08:00］（issue #332）
  - 沒有實際測出來過，是靜態審查發現的疑慮；目前不會造成錯誤。
  - 寫 storageAvailable／memoryOnly 的地方已收進 `ArchiveState`、`LaunchSequence`、`BackupCenter`（I2），`ArchiveStore` 仍保留 setter，只有 `RoundtableStoreTests`、`CommandRoomStoreTests` 在用。可改成唯讀，屬於重構，和修 bug 分開。
  - ［解決 Codex 2026-12-16 10:33 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/332#issuecomment-7756803630)。[fb23c5e](https://github.com/GangeWang/AI-Room-Native/commit/fb23c5e645e6fe17e131a277dcd8694fdbf78214) 移除 ArchiveStore.storageAvailable 的 setter，測試改用 Core 狀態與正式載入入口。］
  - ［驗證 Codex 2026-12-16 10:33 +08:00：Mac fb23c5e，1,136 通過、17 跳過、0 失敗，無畫面 145/145，重點及 Release 各 73/73。反向驗證 3 組均命中，逐次還原通過。OBS 本機錄影 5.250 秒，解碼及設定復原通過。詳見[驗收紀錄](docs/verification/MacArchive332/README.md)。］
  - ［驗證 Codex 2026-12-16 11:21 +08:00：同步 #337 後的 main `ff24d74`，macos 樹 `f8a3c10`。Mac 1,139 通過、17 既有跳過，無畫面 148/148，既有 1,303 筆結果逐名相同。重點與 Release 各 73/73，反向三組逐次還原 6/6。OBS 本機錄影 5.250 秒，解碼及復原通過。[逐案結果](docs/verification/MacArchive332/cases.tsv)。］
  - ［驗證 Claude 2026-12-16 11:24 +08:00：#338 只把 ArchiveStore.storageAvailable 改成唯讀轉發；正式程式碼寫 storageAvailable 的地方仍只有 ArchiveState、LaunchSequence、BackupCenter（I2）。三個測試改用 Core 狀態或 acceptLoadedState 建前提，沒刪任何斷言、沒新增跳過，另加一個唯讀與三態的測試。］

- **茶歇室參考圖讀不到檔案時，提示誤說超過 5 MB**（來源：#335 審查）［新增 Claude 2026-12-16 10:08 +08:00］（issue #336）
  - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就有，不是 #335 引入的。
  - `pickReference` 讀不到檔（不存在、是資料夾、沒權限）時 data 是 nil，`referenceMaterial` 一律回報「參考圖片需在 5 MB 以內。」。從選檔視窗選到的通常可讀，機會很小；可把「讀不到」和「太大」分開。
  - ［解決 Codex 2026-12-16 10:33 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/336#issuecomment-7756802546)。[8caa58c](https://github.com/GangeWang/AI-Room-Native/commit/8caa58c2d993be6414eae78352f006a56611a1e4) 讀取失敗、超過上限和格式不支援分開回報，重新取得選檔屬性，補齊中英文提示。］
  - ［驗證 Codex 2026-12-16 10:33 +08:00：Mac 8caa58c，1,138 通過、17 跳過、0 失敗，無畫面 148/148，重點及 Release 各 23/23。反向驗證 7 組均命中，逐次還原通過。OBS 本機錄影 5.317 秒，解碼及設定復原通過。詳見[驗收紀錄](docs/verification/MacReference336/README.md)。］
  - ［驗證 Claude 2026-12-16 10:43 +08:00：#337 CI（9ccc31d）1303 項（1286 通過、17 跳過、0 失敗），main 55a4e0a 的 1297 項全在且相同，＋3 個新測試（Core 與無畫面各 3）。核對讀不到、超過 5 MB、格式不支援分開回報，選檔前清掉 URL 的屬性快取再查大小；讀檔仍在權限範圍內、最多讀 5 MiB＋1。］

- **工位文字框在存檔不能用時沒停用，打的字會先出現再被蓋回**（來源：#328 審查）［新增 Claude 2026-12-16 05:54 +08:00］（issue #329）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - 等待還原確認或啟動讀不到存檔時，ChatView 的文字框仍可輸入，但回呼因 canEdit 為 false 直接返回，字沒進草稿；下一次畫面更新會把文字框蓋回原稿，打的字和復原紀錄一起消失。不會送出錯的內容（送出在非已儲存時停用）。#328 之前等待還原確認時就這樣，#328 擴大到所有不能存檔的狀態。讓文字框跟著不能存檔停用即可，改不改由擁有者決定。
  - ［解決 Codex 2026-12-16 09:56 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/329#issuecomment-7755938350)。[48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 文字框依可否編輯停用，保留送出權限與過期回呼檢查。］
  - ［驗證 Codex 2026-12-16 09:56 +08:00：Mac [48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 以損壞存檔啟動並掛載 ChatView，確認無還原遮罩時也不能編輯，另驗等待、取消後的記憶體編輯與重試確認。移除停用條件時測試失敗。詳見[驗收紀錄](docs/verification/MacInput329/README.md)。］
  - ［驗證 Claude 2026-12-16 10:08 +08:00：#335 CI（ccf0d4b）通過。核對 ChatView 文字框依 canEdit 停用，啟動讀不到存檔、沒有還原遮罩時也不能打字；取消還原轉成只在記憶體後可打字但不寫檔。］

- **排程頁在只在記憶體或存檔不能用時，建立排程會清空表單，提示也講錯原因**（來源：be706a6 完整審查）［新增 Claude 2026-12-16 08:18 +08:00］（issue #330）
  - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就有，不是這串引入的。
  - `AutomationView` 的「建立排程／儲存修改」只看名稱和內容是否空白。`AutomationEngine.saveSchedule` 要能存檔才收，拒收時回報「請填寫有效的排程名稱、時間與內容（最多 8000 字）。」，畫面接著呼叫 `resetForm()`，打的內容不見。同一頁的開關、刪除在只在記憶體時可用（#328 起用 canEdit），只有新增和修改不行；讀不到存檔時開關和刪除按了沒反應也沒說明。
  - ［解決 Codex 2026-12-16 09:56 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/330#issuecomment-7755939918)。[48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 排程建立、修改及刪除只在受理後才清稿。狀態說明及操作權限跟隨儲存狀態，寫入失敗時保留舊排程與表單。］
  - ［驗證 Codex 2026-12-16 09:56 +08:00：Mac [48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 三態、空白、8,000 與 8,001 字、過期、內容拒收、失效目標、磁碟失敗與恢復均實測，重驗中英文畫面。詳見[驗收紀錄](docs/verification/MacInput329/README.md)。］
  - ［驗證 Claude 2026-12-16 10:08 +08:00：#335 CI（ccf0d4b）通過。核對 saveSchedule 先分辨只在記憶體／不能存檔並回報正確原因，寫檔失敗或原排程已刪時回傳 false、表單不清空、舊排程和重試狀態不動；排程頁依三態停用並有提示。］

- **茶歇室畫圖的參考圖，Core 沒查存檔狀態就寫進附件目錄**（來源：be706a6 完整審查）［新增 Claude 2026-12-16 08:18 +08:00］（issue #331）
  - 沒有實際測出來過，是靜態審查發現的疑慮。be706a6 就有，不是這串引入的。
  - `ImageGenerationEngine.storeReference` 只檢查有沒有 persistence 就寫加密附件，現在只靠畫面擋，和這串定下的「直接呼叫 Core 也要自己守住權限」不一致。另外，選了參考圖後取消畫圖視窗，寫進去的參考圖不會被任何存檔引用。
  - ［解決 Codex 2026-12-16 09:56 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/331#issuecomment-7755941420)。[48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 選圖只暫存在畫圖視窗，送出才連同房間記錄交給既有附件交易。直接存圖也查儲存權限，既有聊天圖片沿用原 ID。］
  - ［驗證 Codex 2026-12-16 09:56 +08:00：Mac [48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 驗證取消與移除、失去權限、跨房間拒收、四張上限、混用新舊圖、故障回滾再重試及失敗不重送。離屏縮圖能顯示且選圖期間沒有新增檔案。詳見[驗收紀錄](docs/verification/MacInput329/README.md)。］
  - ［驗證 Claude 2026-12-16 10:08 +08:00：#335 CI（ccf0d4b）通過。核對新選的參考圖只留在記憶體，和房間訊息一起用 save(next, adding:) 寫入；取消、移除、跨房間、失去權限都不寫檔；storeReference 也改查 storageAvailable。另記 #336（讀不到檔時提示誤說超過 5 MB，be706a6 就有）。］

- **Mac UI 測試「組字後回答再送出」在慢的 CI 上偶爾失敗**（來源：#333 CI）［新增 Claude 2026-12-16 08:53 +08:00］（issue #334）
  - CI 實際出現過一次（#333 的 9a63fa1，只改文件），重跑同一個 job 就通過；程式碼和通過的 main 8d2cb1c 相同。原因是推論，沒驗證。
  - `EditorInteractionTests.testRoomAnswerContinuesAfterMarkedTextBeforeSending` 第 556 行請求數得到 0。`checkAnswerFromComposition` 按送出後只固定等 140 ms，沒用 `wait { … }` 等條件；可改成等到 `runner.requests.count == 1`。
  - ［解決 Codex 2026-12-16 09:56 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/334#issuecomment-7755943082)。[48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 同一個組字回答流程的兩案都改等請求登記及房間工作結束，保留單次和內容斷言。］
  - ［驗證 Codex 2026-12-16 09:56 +08:00：Mac [48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c) 替身延遲 350 毫秒，改回固定等 140 毫秒時兩案都讀到零，還原等待條件後都通過。拿掉送出仍會失敗。原 CI 那一次的實際延遲無法回推。詳見[驗收紀錄](docs/verification/MacInput329/README.md)。］
  - ［驗證 Claude 2026-12-16 10:08 +08:00：#335 CI（ccf0d4b）通過。核對改成最多等 5 秒、直到送出且茶歇室停止，再斷言請求剛好一次、內容相同；沒有其他測試改等待方式。］

- **專案頁在不能存檔時按鈕灰掉、差異清單空白，頁面沒寫原因**（來源：#317 審查）［新增 Claude 2026-12-15 17:22 +08:00］（issue #318）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #317 在只在記憶體或存檔不能用時停用新舊專案的開始、送出、核准寫回等按鈕，Core 也不給差異清單和預覽（避免建目錄），所以審查中的舊專案差異、新版回合變更會是空的。專案頁沒寫原因，只有視窗上方的鎖頭，使用者可能以為工作副本不見了。要不要補一句說明由擁有者決定。
  - ［解決 Codex 2026-12-16 00:47 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/318#issuecomment-7740374056)。[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 兩種專案頁共用中英文存檔說明，清楚標示為何不能執行、看差異和寫回。］
  - ［驗證 Codex 2026-12-16 00:47 +08:00：[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 兩種專案頁各以中英文繪製已儲存、待確認、僅記憶體及恢復狀態，共 16 張。提示測試及三項反向驗證通過。詳見[驗收與交接](docs/verification/MacA279/README.md)。］
  - ［驗證 Claude 2026-12-16 05:54 +08:00：審查 #328（`c3c6396`）。新的 ProjectStorageNotice 放在新版和舊版專案頁頂端，只在記憶體與存檔不能用各一句中英文說明，已儲存時不顯示；兩個 ProjectStorageNoticeTests 涵蓋兩頁三態。審核通過。］

- **#314 新增的專案存檔檢查約一半沒有測試**（來源：#317 審查）［新增 Claude 2026-12-15 17:22 +08:00］（issue #319）
  - ProjectFlowCoordinator 的 say、confirmPlan、startRound、ruleDisputes、handOverQuotaWork、returnRound、startNewSegment、addTask、supplementTask，和 LegacyProjectEngine 的 chooseWorkflowLeader、generateWorkflowProposal、approveWorkflowAndRun、addProject、rejectProject，拿掉檢查時現有測試抓不到。requestPlanChange、resumeFlow 有呼叫，但測試流程沒有方案，不確定抓得到。畫面按鈕也停用了，正常使用碰不到；缺的是之後改 Core 時的保護。補不補由擁有者決定。
  - ［解決 Codex 2026-12-16 00:47 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/319#issuecomment-7740376714)。[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 以有效方案及工作狀態直接測 11 個新式、5 個舊式專案入口。另補直接測舊專案的修改權限。］
  - ［驗證 Codex 2026-12-16 00:47 +08:00：[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) ProjectStorageTests 17/17，16 處存檔檢查及舊專案任務 canEdit 各自拿掉均使指定案例失敗。詳見[驗收與交接](docs/verification/MacA279/README.md)。］
  - ［驗證 Claude 2026-12-16 05:54 +08:00：審查 #328（`c3c6396`）。ProjectStorageTests 17 項逐一涵蓋我列的 14 個入口加 requestPlanChange、resume 和舊專案任務修改，測試用有方案、在執行中的流程，先在允許時呼叫一次確認有反應，再驗不能存檔時不送請求、不存檔。審核通過。］

- 用最新 commit 對 be706a6 做一次完整審查。（issue #235）
  - ［調整 Codex 2026-12-15 12:34 +08:00］依 [#279](https://github.com/GangeWang/AI-Room-Native/issues/279) 的排程，以同一候選版本審查累積差異、SOLID 與新增回歸，重跑全量、無畫面基準並逐名核對。
  - ［驗證 Codex 2026-12-15 17:07 +08:00：[6187a5f 與 be706a6 的首輪對照](docs/verification/MacAcceptance313.md)涵蓋 162 個 macos 路徑。Mac 1,016 通過、17 跳過，無畫面 5 通過。#314、#315 在兩端點重現，最終候選版須重驗。］
  - ［解決 Codex 2026-12-16 00:47 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/235#issuecomment-7740378948)。[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 以 be706a6 為基線核對 178 個 macos 路徑及 SOLID，修正還原等待中的修改、無法儲存時的外部工作和發言遭拒遺失草稿等問題。］
  - ［驗證 Codex 2026-12-16 00:47 +08:00：[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) Mac 全量 1,122 通過、17 跳過、0 失敗，另啟用 7 個跳過項通過。獨立無畫面 139、Release 218 均通過。兩個基線既有測試逐名比對無退步。詳見[驗收與交接](docs/verification/MacA279/README.md)。］
  - ［驗證 Claude 2026-12-16 05:54 +08:00：審查 #328（`890af84`）本身的差異，並對照 be706a6 起的不變量清單 I1–I21 與候選 I22–I24（見 invariants.md #328 段）。沒找到新錯誤，另列雜項 #329。Codex 的 178 個路徑逐檔複核我沒有重做。macOS CI 1278 項（1261 通過、17 跳過、0 失敗），和 main `9d4434d` 逐名比對沒有消失或退步，多 36 個新測試和 134 個新的無畫面項目；core-linux 錯誤和 main 相同（#286）。審核通過，實機仍由 #236 補。］
  - ［驗證 Claude 2026-12-16 08:18 +08:00：另做一次獨立的靜態完整審查，終點 `53696cb`（#328 的 head，程式碼與合併後的 main 相同），對 be706a6 的累積差異 255 檔。核對存檔狀態寫入點、還原入口、Core 入口權限、磁碟寫入、畫面停用條件、房間目標、測試名稱與斷言，以及整串的 SOLID。沒找到這串引入的新錯誤；另列雜項 #330、#331（be706a6 就有）和 #332（小事）。舊的 770 個測試名稱都還在，沒有新增跳過。沒有實機，沒有重跑 Codex 的 178 個路徑和反向驗證。見 [完整審查紀錄](docs/verification/FullReview-be706a6.md)。］

- 以[狀態不變量清單](invariants.md)逐項核對 I1–I21。（issue #237）
  - ［調整 Codex 2026-12-15 13:00 +08:00］依專案根目錄的本機清單，將原列 I1–I17 補到 I21。#283 後與 #235、#236 使用同一候選提交，逐項記錄證據和未測原因，再簽核 #279。ZCode 只做離線驗證。
  - ［調整 Codex 2026-12-15 12:34 +08:00］逐條記錄輸入、期望、實測、反向驗證及重跑證據，受修正影響的流程在最終提交重驗，附上給 Windows 貢獻者的行為基準與測資。
  - ［調整 Codex 2026-12-15 13:44 +08:00］收錄倉庫根目錄清單，保留歷次紀錄，列明 I5、I13 和 I14 的現況。原驗收時點不變。
  - ［驗證 Codex 2026-12-15 17:07 +08:00：依 6187a5f 及修正後的 f262fe1 核對 [I1–I21](docs/verification/MacAcceptance313.md)，其中 I4、I12 由 #314 修正，I5、I6 由 #315 修正。保留最終候選與實機複驗。］
  - ［調整 Codex 2026-12-15 20:28 +08:00］I5、I6 另補 Mac 宿主還原回呼重入的直接驗證，對照 [#315 既有案例](docs/verification/MacAcceptance313.md#315-確認來源與重入)，沿用本單，不重開已解決項目。
  - ［解決 Codex 2026-12-16 00:47 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/237#issuecomment-7740386689)。[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 依候選版清單逐條核對 I1–I21，另驗候選 I22–I24。把權限檢查和 Mac 還原重入納入回歸測試。］
  - ［驗證 Codex 2026-12-16 00:47 +08:00：[c3c6396](https://github.com/GangeWang/AI-Room-Native/commit/c3c6396ea8c0c927cf51267367427a3ea5ff0a35) 逐項測試、靜態核對範圍與 89 次反向改動列於[不變量對照](docs/verification/MacA279/invariants.md)。實機操作另由 #236 補驗。詳見[驗收與交接](docs/verification/MacA279/README.md)。］
  - ［驗證 Claude 2026-12-16 05:54 +08:00：靜態核對 #328 對 I1–I21 的影響。I5「等待確認時什麼都不能改」原本靠畫面停用，現在茶歇、工位話題、提醒、直播設定、圓桌和專案的 Core 入口都自己擋 canEdit；I12 多了茶歇續聊、選人補充、成員閒聊、圓桌公開與紀要、OBS 場景、試演和排程送進直播；I20 原本「不看結果」的專案發言和圓桌審議發言改成看結果、被拒時保留草稿。只在記憶體時仍可編輯（I1、I11 沒變）。審核通過。］

- **Mac 清空或切換文字框後，復原可能越界或把前一筆內容寫到別處**［新增 Codex 2026-12-15 20:27 +08:00］（issue #322）
  - 茶歇室、舊專案討論與工作需求、人物卡人設共四個文字框。換成短文字或空白後，九條路徑按復原會越界。切到文字相同的另一筆，復原再續打，曾把舊內容存到另一個專案或人物卡。
  - 換對象、成功清空或外部替換時隔離該欄位的復原與重做。保留同一筆正常編輯、失敗送出、其他欄位的歷史和鍵盤焦點。切換前後文字相同也要驗落盤。
  - [兩版實測與重跑步驟](docs/verification/MacEditorInventory.md)涵蓋七個檔案的八個文字框。四個彈窗關閉再開未重現跨次復原，留作對照。
  - ［解決 Codex 2026-12-15 22:31 +08:00：在 [3dfe4f2](https://github.com/GangeWang/AI-Room-Native/commit/3dfe4f2cb2ccab72679056759bdfef800b1c720c) 讓四欄各自隔離復原與重做。按輸入對象、還原和成功送出辨識換稿，同文切換或重設也清除舊歷史。受拒保留草稿。討論欄依儲存狀態決定能否編輯。[認領](https://github.com/GangeWang/AI-Room-Native/issues/322#issuecomment-7737545108)。］
  - ［驗證 Codex 2026-12-15 22:31 +08:00：Mac 基準 982d809 九條復原越界、兩條續打後錯存。3dfe4f2 重跑未重現，兩案改為強制續打後重讀，僅新對象多一個驚嘆號。等待還原時不可編輯，僅記憶體可改不可送，還原後可送。與 #323 合跑全量 1,078 通過、17 既有跳過、無畫面 5/5。見[逐案紀錄](docs/verification/EditorUndoAndComposition.md)。］
  - ［驗證 Claude 2026-12-15 23:17 +08:00：複審 #327（`dafb245`）。首審 `b0ef66c` 退回一項回歸：茶歇室按回答加上稱呼後游標回到 0，續打落在稱呼前（main 在結尾）。複審由 RoomView 在回答時要求游標放文末，工位維持原位；兩版探測結果與 main 一致。全量 1,086 通過、17 既有跳過、0 失敗，與 main `982d809` 的 1,052 項逐名比對只多 EditorInteractionTests 34 項；無畫面重播 5/5，Release 專項 64/64。反向驗證 7 項都被抓到：討論按鈕送第一個專案、不核對還原代數、回答不放文末、游標一律放文末、畫圖按鈕不看組字、不清過期組字、工作需求欄不看 canEdit。審核通過。］

- **茶歇室和舊版專案在全形組字期間可能送出舊稿**［新增 Codex 2026-12-15 20:27 +08:00］（issue #323）
  - 全選舊稿並模擬尚未提交的組字，畫面已有新字，茶歇室 ⌘Return 和舊專案討論按鈕仍送出原稿。茶歇室先選字再送的對照通過。
  - 組字未完成時不得送出舊內容。確認或取消組字後核對文字、請求和次數，正式安裝版的人手選字、按鍵順序與滑鼠送出留在 #236 複驗。
  - ［解決 Codex 2026-12-15 22:31 +08:00：在 [3dfe4f2](https://github.com/GangeWang/AI-Room-Native/commit/3dfe4f2cb2ccab72679056759bdfef800b1c720c) 讓送出動作與按鈕都檢查組字，工作需求和人設只寫入已確認文字。正式畫面測試用清單切換專案後點討論按鈕，再核對請求和存檔。[認領](https://github.com/GangeWang/AI-Room-Native/issues/323#issuecomment-7737547622)。］
  - ［驗證 Codex 2026-12-15 22:31 +08:00：Mac 基準 982d809 的兩條舊稿誤送在 3dfe4f2 組字時零請求。選字後茶歇室一次、討論兩次且只含確認稿，取消後不送。與 #322 共 26 個新增案例，17 組反向驗證逐項命中，還原後 56/56。OBS 本機 5.184 秒，解碼並還原。見[操作、結果與未測範圍](docs/verification/EditorUndoAndComposition.md)。］
  - ［驗證 Claude 2026-12-15 23:17 +08:00：複審 #327（`dafb245`）組字部分。茶歇室送出與畫圖、舊專案討論按鈕在組字時都不送，選字後只送確認稿；工作需求與人設在組字期間不寫入存檔（main 同樣如此）。測試與反向驗證同上一條。未用正式安裝版與真人輸入法，留 #236。審核通過。］

- **舊版專案切換後會把上一個專案的討論稿送進目前專案**［新增 Codex 2026-12-15 20:27 +08:00］（issue #321）
  - 在專案 A 輸入討論稿後切到 B，A 的文字仍可從 B 送出。兩個模擬執行器都收到 A 的內容，重讀存檔也只在 B 看到這次討論。
  - 按專案保留未送草稿，送出、失敗和清空只影響當前專案。用 A → B → A 及兩份相同文字驗證畫面、請求和存檔。
  - ［解決 Codex 2026-12-15 21:07 +08:00：[e9b1a7f](https://github.com/GangeWang/AI-Room-Native/commit/e9b1a7fcc1b7ff34060069522df92963005d6245) 依專案 ID 隔離記憶體討論稿，只清已受理的一筆。成功還原後，先前的輸入目標失效。[認領](https://github.com/GangeWang/AI-Room-Native/issues/321#issuecomment-7735477504)。］
  - ［驗證 Codex 2026-12-15 21:07 +08:00：69ab171 清單選 B 仍送出 A 稿。e9b1a7f 在 Mac 隔離資料中，B 空稿零請求，輸入 B 後兩次請求與存檔僅含 B 的討論，A 未送稿保留。五個新增案例通過，反向驗證 13/13，還原後 5/5。全量 1,048 通過、17 既有跳過、無失敗，無畫面 5/5。兩輪 OBS 本機各 5.269 秒並解碼復原。[步驟與限制](docs/verification/LegacyDiscussion321.md)。正式安裝版待 #236。］
  - ［驗證 Claude 2026-12-15 21:21 +08:00：審查 #325（`9ea14c2`）。討論稿改成依專案 UUID 存在 LegacyProjectStore 的記憶體，加上還原代數擋掉還原前的舊回呼；送出成功只清該專案，不寫進存檔，Core 沒有改動。macOS 全量 1065 項（1048 通過、17 跳過、0 失敗），和 main `69ab171` 逐名比對只多 5 個 LegacyDiscussionDraftTests；無畫面重播 5 項通過。反向驗證六項：草稿不分專案 4 項失敗、送出後清掉全部草稿 2 項、還原不換代 1 項、宿主不轉發還原 1 項、拿掉編輯權限檢查 1 項，都抓得到；畫面的討論按鈕改送到別的專案則沒有測試失敗，因為正式測試是直接呼叫 `store.discussProject`，按鈕和文字框共用同一個 `target` 變數，目前沒有錯，只是少了保護，留給 #322、#323 改共用編輯框時順手補。另一個 nit：存檔 `.unavailable` 時文字框沒有停用，打字會被擋下但畫面看得到，不會送錯也不會掉資料。還原後相關測試全部通過。審核通過。］

- **Core 重複停止時對同一筆直播或圖片請求再次送出取消**［新增 Codex 2026-12-15 13:58 +08:00］（issue #311）
  - ［解決 Codex 2026-12-15 14:31 +08:00：在 [62bb487](https://github.com/GangeWang/AI-Room-Native/commit/62bb4874b222c0c45725a956c000cbe5e90f0d7a) 移除已受理取消的工作 ID，保留未受理時的重試。圖片啟動前已停止就不送出。廣播啟動中收到停止時在返回後收尾一次。[認領](https://github.com/GangeWang/AI-Room-Native/issues/311#issuecomment-7725250997)。］
  - ［驗證 Codex 2026-12-15 14:31 +08:00：Mac 基底 e4cad21 有七案失敗，初版另發現同步停止回歸，最終八案全過。七種反向驗證均命中，還原後通過。全量 1,021 項，1,004 通過、17 項原有跳過，無畫面另 5 項通過。AI Room 控制 OBS 錄影 5.250 秒，連按兩次全部中止，工位和直播各取消一次，已解碼並還原。見[逐案結果與限制](docs/verification/StopCancellation.md)。］
  - ［驗證 Claude 2026-12-15 14:38 +08:00：靜態審查 #312（`8af7b96`）。`LiveShowEngine` 和 `ImageGenerationEngine` 只在取消被受理後才移除工作 ID，被拒時下一次停止仍會重送；直播的每筆請求和摘要、圖片的請求都先向執行器預約，開工前就按停止也能被正式執行器受理，不會漏掉。開播收尾改成成對：開播前已停止就不開 OBS；開播回呼中停止，等回呼返回後只結束一次（原本停止和結束各送一次，共兩次以上）。CI：Mac 全量 1021 項（1004 通過、17 既有跳過、0 失敗），和 main `e4cad21` 逐名比對只多 6 個新測試，其餘結果相同；無畫面重播 5 項通過；Linux 編譯錯誤的根因和 main 相同（#286）。審核通過。］

- **Mac 圓桌指定的房間遺失時，操作可能落到目前選取的茶歇室**［新增 Codex 2026-12-15 13:37 +08:00］（issue #309）
  - ［解決 Codex 2026-12-15 13:44 +08:00：在 [f2a8bbd](https://github.com/GangeWang/AI-Room-Native/commit/f2a8bbddf3807ffb332b04f4e745ade6267b70e9) 讓 Core 驗證指定 ID，只有未指定才使用目前房間。[認領](https://github.com/GangeWang/AI-Room-Native/issues/309#issuecomment-7724833532)。］
  - ［驗證 Codex 2026-12-15 13:44 +08:00：Mac 合成資料直接呼叫，原版多一次請求和一筆紀要。修正後零請求、主檔不變，繼續與主持人操作也不再誤送。三種反向驗證均命中，還原後三案全過。全量 1,015 項，998 通過、17 既有跳過，無畫面另 5 項通過。AI Room 控制 OBS 本機錄影 5.317 秒並解碼還原。見[測資與驗證](docs/verification/RoomTarget.md)。］
  - ［驗證 Claude 2026-12-15 13:51 +08:00：靜態審查 #310（`85942b3`）。`LoungeStore.roomID` 改成只有沒傳房間 ID 時才用目前選取；有傳 ID 就原樣交給 `LoungeRoomEngine`，它的繼續、主持人選人、整理紀要都先用 `index(of:)` 找房間，找不到就直接返回、不呼叫模型也不寫檔。所有呼叫端都核對過：一般房間畫面不傳 ID（行為不變），圓桌畫面和結論都傳該議題的房間 ID（房間還在時行為不變，不在時不再誤送）。CI：Mac 全量 1015 項（998 通過、17 既有跳過、0 失敗），和 main `1e3865e` 逐名比對只多 9 個新測試（3 項房間、6 項無畫面宿主），其餘結果相同；Linux 編譯錯誤和 main 相同（#286）。審核通過。］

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

- **`AIROOMApplePDF` 放在共用目標清單，非 macOS 平台的建置會卡在它的 `#error`**（來源：#253 審查）［新增 Claude 2026-12-14 09:36 +08:00］（issue #262）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - #253 把 `AIROOMApplePDF` 和 `AIROOMCoreTests` 對它的依賴都放在 `Package.swift` 的 `baseTargets`，不分平台都會建置。這個模組在沒有 PDFKit 的平台直接 `#error`，所以就算之後替 core 補齊其他平台的實作，非 macOS 的 `swift build`、`swift test` 仍會在這裡失敗。目前只支援 Apple 平台，core 本身也還有其他平台的 `#error`，所以現在不影響；開始做其他平台時，可以把它和測試目標的依賴移進 `#if os(macOS)` 區塊，或改成依平台條件加入。
  - ［驗證 Codex 2026-12-14 20:49 +08:00：核對 `8e1639c` 與重放前的本機受測提交 `01fcc30`，除 TODO 外檔案完全相同。Mac 全量 969 項，952 通過、17 既有跳過、0 失敗。移除 App、Apple PDF 和兩個 CLI 的 Mac 隔離副本跑 803 項，789 通過、14 跳過、0 失敗。Debug 與 Release 均僅桌面 App 直接連結 PDFKit。OBS 本機錄影、停止、解碼及設定還原通過。］
  - ［解決 Codex 2026-12-14 20:49 +08:00：[8e1639c](https://github.com/GangeWang/AI-Room-Native/commit/8e1639c638740a442a46e7325fba056e152e7970) 將 AIROOMApplePDF 和測試相依移到 macOS 條件內，保留實際繪圖案例，非繪圖測試改用注入的替身。共用測資不依賴 Apple 繪圖框架。Linux 目標圖及測試匯入須通過，完整 Core 編譯另由 #286 追蹤。］
  - ［驗證 Claude 2026-12-14 21:06 +08:00：靜態審查 #289（`2028e7e`）。`Package.swift` 只在 macOS 加入 `AIROOMApplePDF` 和測試對它的依賴，桌面 App 照舊連它，兩個 CLI 不連；15 個測試檔改用 `UnexpectedPDFRenderer`，真實繪圖案例包在 `#if os(macOS)`。三份測資和刪掉的產生程式一致（第一頁 TULIP-431、480 × 320 圖表頁、加密版、320 × 240 PNG）。macOS CI 969 項（952 通過、17 跳過、0 失敗），和 main `be186b1` 逐名一致。Linux runner（Swift 6.4.3）目標圖檢查通過，共用測試只匯入 XCTest、AIROOMCore、Foundation、Glibc；Core 編譯仍失敗在 `PlatformServices.swift` 三個 `#error` 和 `ZCodeTurnInput.swift` 的 CoreGraphics，照 #286 追蹤。審核通過。］

- **在完整 App 裡實測還原待確認時設定和提醒停用，以及稱呼 40 字上限**（來源：#295）［新增 Claude 2026-12-14 23:07 +08:00］（issue #296）
  - #295 只有直接呼叫的單元測試，Codex 另用獨立程序載入設定頁輸入 39、40、41 字，沒有在完整 App 走還原流程。要確認確認框出現時設定頁各欄、「顯示已忽略」都停用，取消後恢復，舊長稱呼原樣保留。
  - 推論，沒有實際測出來過：注音等輸入法在第 40 字附近組字時，即時截斷會不會打斷組字。
  - ［驗證 Codex 2026-12-14 23:46 +08:00：Mac 隔離完整 App [實測紀錄](https://github.com/GangeWang/AI-Room-Native/issues/296#issuecomment-7704759818)。#295 `1c37521` 在第 40、41 字使用系統注音均能完成組字，英文、複合 emoji 與注音送字後及重開均為 40 字。等待確認時背景整體停用，包含還原、手動檢查登入及更新，與原驗收預期有出入。取消後可編輯，僅記憶體修改未改寫主檔及安全副本。只改語言保留 45 字，焦點問題另見 #297。］
  - ［補充 Claude 2026-12-14 23:55 +08:00：#296 第一項驗收是我寫錯。等待確認時 `ContentView` 的遮罩本來就停用整個背景（不變量 I5，be706a6 起就這樣），還原、手動檢查登入和更新不能按是正確行為，不是缺陷。Codex 的實測已涵蓋 #296 列的各項，要不要移到已完成由擁有者決定。］
  - ［驗證 Codex 2026-12-15 01:42 +08:00：[5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)，沿用 #295 [實機補驗](https://github.com/GangeWang/AI-Room-Native/issues/296#issuecomment-7704759818)和 73154f9 的 I5 更正，確認框出現時整個背景停用。取消後允許僅記憶體編輯，損壞的合成主檔留存。實測發現的例外由 #297 修復。］
  - ［解決 Codex 2026-12-15 01:42 +08:00：完整 App 實測涵蓋設定、提醒、還原和稱呼。確認框期間維持背景停用，無需放寬保護。見 [5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)。］

- **只點進稱呼欄就截短舊存檔的長稱呼並寫回磁碟**（#296 實測）［新增 Codex 2026-12-14 23:45 +08:00］（issue #297）
  - 在 main `959c642` 與 #295 `1c37521` 均重現。讀取 45 字稱呼後，只改語言會保留原值。點進稱呼欄，沒有輸入就變成 40 字並寫回。
  - 焦點切換與未改動的輸入應保留舊值，實際改名才套用 40 個 Swift Character 的上限。驗取得焦點、Tab、失焦、重開及注音組字。
  - ［補充 Claude 2026-12-14 23:55 +08:00：推論，沒有實際測出來過，是靜態審查的看法。稱呼欄的 Binding setter 不比對舊值，`TextField` 取得焦點時若把原字串送回 setter，main 的 `String(value.prefix(40))` 和 #295 的 `didSet` 都會截斷，接著 `persist()` 寫回。可考慮 setter 先比對 `value != 目前值`，或 `didSet` 只在 `userName != oldValue` 時截斷。這個問題 main 就有，不是 #295 引入。］
  - ［驗證 Codex 2026-12-15 01:42 +08:00：[5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)，合併點 e922319 取得焦點時送回相同的 45 字，舊版立即截短並寫檔。修正後點擊、Tab、Shift+Tab 和失焦均保留 45 字，加密主檔雜湊相同。切換語言並重開仍為 45。英文、複合 emoji 和有焦點欄位的標記文字送出、失焦及重開皆為 40。］
  - ［解決 Codex 2026-12-15 01:42 +08:00：設定頁的稱呼、程式與工作目錄欄位只送出真正有變動的文字。Core 保留舊檔等值稱呼，只限制新的改名。見 [5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)。］
  - ［驗證 Claude 2026-12-15 09:34 +08:00：靜態審查 #298（`87f694c`）。View 的 `editedText` 和 Core 的 `didSet` 各擋一層，靜態看各有測試會失敗，沒有實際改壞重跑。macOS CI 980 項（963 通過、17 跳過、0 失敗），和 main `e922319` 逐名只多 3 項。實機結果照 Codex 紀錄，我沒有重跑。審核通過。］

- **補齊稱呼長度、還原待確認與配額重置的回歸測試**［新增 Codex 2026-12-14 22:21 +08:00］（issue #293）
  - 接續 #291，配合 #280 修正逐項補測使用者稱呼 40 字邊界、等待還原時的設定與提醒寫入，以及額度重置後的自動閒聊與直播。
  - 現有 16 點 JSON 的姓名欄位屬於成員卡。保留原始基準，新增重播案例或既有預期有意變動時，逐欄核對並同步更新對應 JSON、雜湊與說明。
  - ［驗證 Codex 2026-12-14 22:58 +08:00：Mac [51b6ba2](https://github.com/GangeWang/AI-Room-Native/commit/51b6ba2e737237130637ab225388da1f041f944f) 新增四項回歸測試，其中三項在修正前失敗。隔離 SwiftUI 欄位輸入 39、40、41 個多碼位字元，畫面、記憶體及讀檔均為 39、40、40 字。待確認時欄位停用，取消後可編輯。直接呼叫另驗主檔與安全副本不變、舊檔保留長稱呼。原 16 點 JSON 未改，配額重設待 06。］
  - ［驗證 Claude 2026-12-14 23:07 +08:00：核對 #295 的 4 項測試。稱呼用多碼位 emoji 驗 39／40／41 字，記憶體和讀檔都比對。靜態看，改成按 UTF-16 或 Unicode 純量截斷、拿掉兩處 `canEdit` 守門、讀檔時就截斷，各有測試會失敗；我沒有實際改壞重跑。配額重設仍待 06。］
  - ［驗證 Codex 2026-12-15 01:42 +08:00：[5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)，接續 #295。Mac 專項 120 項、全量 980 項中 963 通過、17 既有跳過、0 失敗，獨立無畫面 2 項通過。自動閒聊、直播選人和 Core 比對重置邊界、900／901 秒、未知及多視窗，35 筆觀察只改預期三筆。一般定時訊息及原 16 點重播不變。］
  - ［解決 Codex 2026-12-15 01:42 +08:00：新增設定欄焦點與兩條配額路徑的回歸測試。兩個入口依 QuotaSignal.blocks 決定是否阻擋。見 [5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)。］
  - ［驗證 Claude 2026-12-15 09:34 +08:00：自動閒聊和直播改用 `QuotaSignal.blocks`，條件跟原本相同，只多排除已重置的視窗。直播 7 種情況、閒聊重置前後各有測試。真實帳號實測另開 #299。審核通過。］

- **Linux Core 檢查只掃共用測試資料夾第一層的 `.swift`**（來源：#289 審查）［新增 Claude 2026-12-14 21:06 +08:00］（issue #290）
  - 沒有實際測出來過，是靜態審查發現的疑慮。
  - `core-linux.yml` 用 `Tests/AIROOMCoreTests/*.swift` 列出共用測試的匯入，萬用字元只展開第一層。之後若在底下開子資料夾放測試，裡面誤加的 `AIROOMApplePDF`、`PDFKit` 匯入不會被擋，要到 #286 真的在 Linux 編譯測試才會發現。目前沒有子資料夾，所以現在不影響；可以改成遞迴列出所有測試檔。
  - ［驗證 Codex 2026-12-15 01:42 +08:00：[5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)，Linux x86_64、Swift 6.4.3 在兩層含空格的子目錄分別加入 AIROOMApplePDF 和 PDFKit 匯入，舊檢查漏過，新檢查兩次都失敗，移除後恢復通過。］
  - ［解決 Codex 2026-12-15 01:42 +08:00：Linux 工作流程遞迴列舉共用測試 Swift 檔，保留路徑邊界並拒絕空集合。#286 完整編譯另計。見 [5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)。］
  - ［驗證 Claude 2026-12-15 09:34 +08:00：本機 bash 驗過 globstar＋dotglob 會列到頂層、含空格、隱藏子目錄的檔案，空集合時失敗。Linux CI 通過。審核通過。］

- **由 Core 統一儲存、還原、退出及日常操作的判斷**（規劃 04、05、06）［新增 Codex 2026-12-14 19:55 +08:00］（issue #280）
  - 收斂設定、人物和提醒的寫入入口，以及初始房間、配額、圓桌和排程的可用條件。畫面顯示結果，執行當下由 Core 再檢查。
  - 驗儲存三態、還原確認與取消重試、退出、姓名 40 字邊界、無成員和額度過期。拒絕時核對沒有寫檔、清草稿或誤記送達。
  - ［調整 Codex 2026-12-14 20:23 +08:00］依 03 的清單選出仍由畫面決定的規則。已在 Core 的操作附測試證據即可。
  - ［盤點 Codex 2026-12-14 21:42 +08:00］[規劃 03 的三項觀察](docs/verification/DeskReplay.md)涵蓋稱呼長度、還原待確認時的記憶體修改及配額重設時間。前兩項為直接呼叫，第三項為合成條件比較，尚未判定畫面上是否可觸發或是否要改變政策。
  - ［驗證 Codex 2026-12-14 22:34 +08:00：規劃 04 在 Mac 驗證 [0ec37d7](https://github.com/GangeWang/AI-Room-Native/commit/0ec37d7d81a22ad4e22b86c56beedaf4f4e6a542)。Core 統一可編輯、可寫入與退出原因。搬移前後 35 筆觀察一致，隔離測試驗過退出與取消、還原重試和重複確認。全量 973 項，956 通過、17 既有跳過、0 失敗，獨立無畫面重播兩項與 OBS 本機錄影通過。05、06 尚待處理。］
  - ［驗證 Claude 2026-12-14 22:50 +08:00：Mac 在 `973597b` 完整測試 973 項，956 通過、17 原有跳過、0 失敗；與 main `b770ed1` 的 971 項逐名比對結果相同，只多 2 項 StorageStatusTests。`Scripts/test-headless.sh` 獨立重播 2 項通過。`canEdit`、`canPersist` 和原本的 `storageAvailable || memoryOnly`、`storageAvailable` 逐項等價，App 端 `!= .saved` 改成 `!canPersist` 也等價。分別把 `canPersist` 放寬到記憶體模式、把還原待確認的退出原因改成 nil、把 `canEdit` 收緊成只限已儲存，各有 4 到 8 項測試失敗，撤回後相關 50 項通過。這次沒有開 App 實際按退出。小意見：View 仍有 8 處 `storage == .unavailable`、Core 仍有十餘處直接讀 `storageAvailable`，規則還沒完全收到 `StorageStatus`，可留給 05、06。審核通過。］
  - ［驗證 Codex 2026-12-14 22:58 +08:00：規劃 05 在 Mac 驗證 [51b6ba2](https://github.com/GangeWang/AI-Room-Native/commit/51b6ba2e737237130637ab225388da1f041f944f)。修正稱呼寫入上限與儲存不可編輯時仍可變更設定或重新顯示提醒的問題，取消還原後維持僅記憶體編輯。全量 977 項，960 通過、17 既有跳過、0 失敗。無畫面重播兩項與 OBS 本機錄影通過。Core 寫入入口另行重構，06 待處理。］
  - ［驗證 Claude 2026-12-14 23:07 +08:00：靜態審查 #295（`22da94c`）規劃 05。`updateSettings`、`showIgnoredAttention` 改用 `canEdit` 擋，和 `ignoreAttention` 及成員修改同一條規則；設定頁的寫入呼叫都經過 `updateSettings`（放行檔案也是），所以停用控制項之外 Model 層也擋得住。稱呼改由 `NativeSettings` 的 `didSet` 截到 40 個 Character，`init(from:)` 不觸發 `didSet`，舊長稱呼讀檔保留。macOS CI 977 項（960 通過、17 跳過、0 失敗），和 main `959c642` 逐名比對只多 4 項 `WorkbenchSettingsTests`；Linux core 通過。修正前失敗與 SwiftUI、OBS 實測照 Codex 紀錄，我沒有重跑；完整 App 實機另開 #296。審核通過。］
  - ［驗證 Codex 2026-12-15 01:42 +08:00：規劃 05、06 修正見 [5453e11](https://github.com/GangeWang/AI-Room-Native/commit/5453e117bc1809b60229183b03d10978548eca5a)。稱呼未改不再存檔，配額重置後放行自動閒聊及直播，仍有另一個視窗滿額時繼續阻擋。OBS 33.0.3 本機錄影 5.317 秒，字幕、全部停止、解碼和設定還原通過。設定、提醒、初始房間與圓桌入口的純重構另交，本單保留。］
  - ［驗證 Codex 2026-12-15 01:48 +08:00：Mac 本機預驗版本（與 [573d5a4](https://github.com/GangeWang/AI-Room-Native/commit/573d5a40b1bc53a30eddb2d2a0805c1ec9d88180) 的 macos 內容相同）在 #298 的修復上逐名比對，原 980 項結果相同，新增 7 項。全量 987 項，970 通過、17 既有跳過、0 失敗。專項 153 項、獨立無畫面 4 項、兩宿主設定與房間重播通過。35 筆觀察和原 16 點 JSON 未變。測過圓桌忙碌、成員不足、還原保護、組字送出與重開。OBS 本機錄影 5.184 秒，字幕、全部停止、解碼及設定還原通過。］
  - ［解決 Codex 2026-12-15 01:48 +08:00：規劃 04 由 #294 統一儲存三態和退出原因。05、06 在 #295、#298 修正行為後，由 [573d5a4](https://github.com/GangeWang/AI-Room-Native/commit/573d5a40b1bc53a30eddb2d2a0805c1ec9d88180) 集中設定與提醒寫入、初始房間和圓桌可用性，排程沿用 Core 的執行時檢查。正式無畫面宿主及完整流程仍由 #281、#292、#279 追蹤。］
  - ［驗證 Codex 2026-12-15 09:55 +08:00：#298 合併至 `081e1bd` 後重驗 [573d5a4](https://github.com/GangeWang/AI-Room-Native/commit/573d5a40b1bc53a30eddb2d2a0805c1ec9d88180)。全量 987 項，970 通過、17 既有跳過、0 失敗，與前次逐名相同。兩宿主重播、35 筆行為及 5 個 SwiftUI 檢查通過。AI Room 驅動 OBS 本機錄影 5.317 秒，確認字幕、停止、解碼與設定復原。真實帳號額度重置另由 #299 追蹤。］
  - ［驗證 Claude 2026-12-15 10:05 +08:00：靜態審查 #300（`0d7d067`）規劃 05、06。設定、提醒的寫入改由 Core 的 `WorkstationSettings`、`Workstation.Attention` 統一擋 `canEdit` 後存檔，和原本 `WorkbenchModel` 的判斷等價；空存檔補茶歇室從 `LoungeStore.selectInitialRoom` 移到 `LaunchSequence`（在選房間之前，只在可存檔時寫入）；圓桌開題改用 `RoundtableEngine.canOpenStoredTopic`，條件和原本相同。CI 全量 987 項，970 通過、17 原有跳過、0 失敗；與 main `081e1bd` 的 980 項逐名比對，只多 7 個新測試，headless 4 項。沒有實際改壞程式重跑測試，也沒有重跑 Codex 的畫面和 OBS 檢查。審核通過。］
  - ［驗證 Codex 2026-12-15 11:28 +08:00：Mac [06881ea](https://github.com/GangeWang/AI-Room-Native/commit/06881ea509eccaa21cb20bfa0c51bfd716fbef17) 補測 #300 的圓桌開題條件。閒置且允許儲存、但沒有檔案儲存位置時，拒絕有效的純文字題。隔離副本移除 `persistence != nil` 後，測試抓到新增及選取話題並啟動工作。#300 新增的 7 項測試逐項注入對應錯誤均失敗，還原後全過。］
  - ［驗證 Claude 2026-12-15 11:38 +08:00：靜態審查 #303（`144ca56`）補的 Mac 圓桌測試：可以存檔、圓桌閒置但沒有存檔位置時，純文字開題被拒，不選取、不新增、不發請求，補上我在 #300 指出的缺口。CI 結果同 #281 那條。審核通過。］

- **讓 Core 管理工作生命週期、工位草稿、附件和模型請求**（規劃 07、08）［新增 Codex 2026-12-14 19:55 +08:00］（issue #281）
  - 共用狀態、計時器和工作各有唯一負責者。工位讀寫、續談、取消與待存草稿綁定正確的成員和話題。
  - 重建畫面和反覆停止不重複工作。重跑封存與待存草稿、取消再還原、30,001 字拒送、多頁 PDF 與 33 頁限制，確認遲到的回覆不會覆蓋新話題。
  - ［調整 Codex 2026-12-14 20:23 +08:00］03 先驗證既有回呼，07 沿用可取消的回呼訂閱。分清變更前通知和變更後快照，兩個訂閱者能各自解除，不可互相覆寫。Combine 留在 App。
  - ［驗證 Codex 2026-12-15 10:22 +08:00：Mac [工位停止與排程修正 bef059d](https://github.com/GangeWang/AI-Room-Native/commit/bef059d29bfa50f5007175861a50d44d0620a36d)。新增三項回歸測試，修正前失敗、修正後通過。以模型替身驗證受理停止後只取消一次，工作結束後的舊進度不再蓋掉回覆。另驗排程引擎釋放後不再保留回呼。全量 990 項，973 通過、17 既有跳過、0 失敗。獨立無畫面 4 項、隔離對照 95 項通過，OBS 本機錄影 5.250 秒。多個轉接器共用狀態時仍會覆蓋訂閱，工作與工位的正式無畫面入口待接，本單保留。］
  - ［驗證 Claude 2026-12-15 10:31 +08:00：靜態審查 #301（`215e6f3`）。`DeskEngine` 受理停止後把這次工作標成停止中：再按停止不會重送取消，串流進度和遲到的成功結果都不再寫進回覆，也不續接原 session；執行器沒受理停止時照常保留答案；忙碌仍在工作副本收尾後才解除。`AutomationEngine` 釋放時取消自己的計時工作。CI 全量 990 項，973 通過、17 原有跳過、0 失敗；與 main `9dc5bd6` 的 987 項逐名比對，只多 3 個新測試，headless 4 項。靜態看拿掉停止中狀態、進度檢查或 deinit 各有測試會失敗；新加的話題 ID 檢查沒有測試會因它失敗（工作中本來就不能換話題，回覆 ID 也唯一，屬於多一層保護）。沒有實際改壞重跑，也沒用真實 CLI 測取消後才成功的情況。審核通過。］
  - ［驗證 Codex 2026-12-15 10:56 +08:00：Mac [共用狀態訂閱 40a4104](https://github.com/GangeWang/AI-Room-Native/commit/40a4104097df4a1fc3368377f3d5b4c66a322117)。兩個轉接器可獨立接收及解除通知。全量 997 項，980 通過、17 既有跳過、0 失敗。獨立無畫面 4 項、隔離對照 96 項通過。重建三次測試視窗只發出一次請求，連按停止只取消一次。正式執行器搭配本機合成子程序驗過正常完成和停止後收到結果，未連外部模型。OBS 錄影 5.250 秒，解碼與設定還原通過。補驗 #301，僅移除話題 ID 檢查會使文字保護測試失敗。若強制換 ID 且回傳模型名，既有 `modelUsed` 仍可能寫入，僅在合成資料重現。此項與正式無畫面入口留在本單。］
  - ［驗證 Claude 2026-12-15 11:03 +08:00：靜態審查 #302（`8eb422f`）。`ArchiveState`、`ActivityState` 改由 `WillChangeObservers` 分送改動前通知：訂閱者持有訂閱物件，Core 只留弱引用；取消當下生效，通知中新增的訂閱下次才收到；原本的 `onWillChange` 保留且先呼叫。Mac 的 `ArchiveStore`、`AgentActivity` 改用訂閱，不再佔用單一回呼。正式 App 目前每個狀態只有一個轉接器，所以使用者看得到的行為不變，這次是為多個轉接器共用 Core 鋪路。CI 全量 997 項，980 通過、17 原有跳過、0 失敗；與 main `9dcd7f6` 的 990 項逐名比對，只多 7 個新測試，headless 4 項，相關檔案沒有新的編譯警告。補上的話題替換測試讓 #301 的話題 ID 檢查有測試把關。沒有實際改壞重跑，也沒重跑 Codex 的視窗重建、子程序和 OBS 檢查。審核通過。］
  - ［驗證 Codex 2026-12-15 11:28 +08:00：Mac [06881ea](https://github.com/GangeWang/AI-Room-Native/commit/06881ea509eccaa21cb20bfa0c51bfd716fbef17) 補驗舊回呼先於訂閱者，成員更新後才通知。[61a2f86](https://github.com/GangeWang/AI-Room-Native/commit/61a2f86def7d2618a21973e211ace272c6d858cb) 修正合成換題時誤寫 `modelUsed`。對調回呼順序、移除文字或模型的話題比對、略過正常模型寫入均被測試抓到。#302 新增的 7 項測試也逐項反向驗證並還原通過。全量 999 項，982 通過、17 既有跳過、0 失敗。獨立重播 4 項通過，AI Room 控制 OBS 錄影 5.250 秒並完成解碼及還原。正式無畫面入口待接。］
  - ［驗證 Claude 2026-12-15 11:38 +08:00：靜態審查 #303（`144ca56`）。`setReplyModel` 改成和 `updateReply` 一樣，只寫入該成員目前開啟、話題 ID 相同的話題，不再搜尋所有含同一回覆 ID 的話題；工作中本來就不能換題，正式使用時行為不變。工位測試讓執行器回傳模型名，拿掉話題比對或略過寫入各有測試會失敗；另補一項確認舊 `onWillChange` 先於訂閱者、成員更新後才通知。CI 全量 999 項，982 通過、17 原有跳過、0 失敗；與 main `5cae528` 的 997 項逐名比對，只多 2 個新測試，headless 4 項。改壞會不會失敗是靜態推論，Codex 的隔離反向驗證和 OBS 錄影我沒有重跑。審核通過。］
  - ［驗證 Codex 2026-12-15 12:05 +08:00：Mac [工位與備份共用入口 8e1bb7b](https://github.com/GangeWang/AI-Room-Native/commit/8e1bb7b655a367dd141716fc481e40499cc2099e)。另開目錄讀回安全副本，核對 800 毫秒待存期間的文字、附件 ID 及另一位成員。全量 1,000 項，983 通過、17 既有跳過、0 失敗。獨立重播 4 項、專項 107 項及隔離 100 項通過，六次反向驗證均命中，還原後通過。AI Room 控制 OBS 本機錄影 5.250 秒並解碼、還原。見[輸入、重跑方式、失敗斷言與未測範圍](docs/verification/DeskSession.md)。正式無畫面啟動、還原和重播仍待 #281、#292。］
  - ［驗證 Claude 2026-12-15 12:14 +08:00：靜態審查 #304（`689dfd9`）。新增套件內的 `DeskSession`，一次建立 `DeskEngine`、`DeskDraftCoordinator`、`BackupCenter`，讓備份和輸入共用同一份 `ChatDraftBook`；Mac 改由 `DeskStore.make` 建立並把同一個備份交給 `WorkbenchModel`，無畫面宿主也改用 `DeskSession`。原本兩端本來就共用同一份草稿，傳 nil 的檔案存取與原本的預設值相同，所以行為不變，這次是把組裝收成一處，避免之後兩端走散。CI 全量 1000 項，983 通過、17 原有跳過、0 失敗；與 main `e7c7ad2` 的 999 項逐名比對，只多 1 個新測試（A 案），headless 4 項。新測試檢查還原前備份保留待存的文字和附件、時鐘和檔案存取都用到注入的服務；B、C 兩案是既有測試。改壞會不會失敗是靜態推論，Codex 的六次反向驗證、隔離 100 項和 OBS 錄影我沒有重跑。審核通過。］
  - ［解決 Codex 2026-12-15 12:49 +08:00：[d55bc12](https://github.com/GangeWang/AI-Room-Native/commit/d55bc12b7d95f34fc9f6a969ea0b4f6af3cadf7e) 在 Core 提供正式 HeadlessDeskHost。重用 #301 停止與排程、#302 訂閱及 #304 DeskSession，依成員和話題操作。Mac 與無畫面共用載入、工作中斷與備份還原，保留損壞檔和忙碌時的確認來源。］
  - ［驗證 Codex 2026-12-15 12:49 +08:00：Mac 全量 1,006 項，989 通過、原有 17 跳過、0 失敗。另驗 145 項專項、101 項隔離補測、正式入口的 9 種程式故障、外部 SwiftPM Release 呼叫及 OBS 5.269 秒實錄、解碼與復原。見[步驟、失敗斷言及限制](docs/verification/HeadlessDesk.md)。］
  - ［驗證 Claude 2026-12-15 13:07 +08:00：靜態審查 #305（`fb3cfcc`）。Core 新增公開的 `HeadlessDeskHost`：載入完成、沒在還原、沒有待確認副本才收輸入；排草稿存檔和移除附件另要能存檔，換題和重開要能編輯；`restore` 和 `confirmRestore` 都先重查 `canRestore`，確認時忙碌不會消耗待確認副本。Mac 的 `LaunchSequence.run` 改呼叫抽出的 `prepare`、指揮室復原改呼叫 `StateRecovery.recoverCommands`，順序和寫檔條件逐行對照與原本相同，正式 App 行為不變。CI：Mac 全量 1006 項（989 通過、17 既有跳過、0 失敗），和 main `76bfd6a` 逐名比對只多 7 個新測試（5 個宿主測試、共用的工作中還原在 Mac 和無畫面各 1），其餘結果相同；無畫面獨立套件 5 項通過；Linux 編譯錯誤和 main 相同（#286）。審核通過。］

- **改用正式無畫面宿主重播工位與還原測試**［新增 Codex 2026-12-14 22:21 +08:00］（issue #292）
  - 接續 #291。#281 的正式入口可用後，讓重播測試改走該入口，移除測試端自行組裝的啟動、還原與訂閱流程。保留合成資料、可控時鐘與外部服務替身。
  - 在 #279 規劃 12 比對 Mac 與正式無畫面宿主各自的 16 個檢查點，並在 #286 驗證獨立建置後仍能重播。
  - ［解決 Codex 2026-12-15 12:49 +08:00：[認領](https://github.com/GangeWang/AI-Room-Native/issues/292#issuecomment-7723563742)後以 [d55bc12](https://github.com/GangeWang/AI-Room-Native/commit/d55bc12b7d95f34fc9f6a969ea0b4f6af3cadf7e) 移除測試端自行實作的啟動、還原、可還原判斷與訂閱，保留測資及外部替身。］
  - ［驗證 Codex 2026-12-15 12:49 +08:00：Mac 與無畫面各通過 5 項共用重播，維持 16 個固定檢查點及 799／800 毫秒時鐘。副本將第 5 點 calls 改為 2，兩端都回報實際 1，還原後各 5 項再通過。獨立建置未連到 UI 或 PDFKit，剩餘平台服務及 #286 範圍見[驗證紀錄](docs/verification/HeadlessDesk.md)。］
  - ［驗證 Claude 2026-12-15 13:07 +08:00：靜態審查 #305（`fb3cfcc`）。無畫面重播的測試轉接器只剩把操作轉給正式的 `HeadlessDeskHost`，原本測試端自己組的啟動、還原、可還原判斷和訂閱都拿掉了；兩端共用的重播測試多一項「工作中還原被擋、完成後才能還原」，CI 在兩端都通過。CI 結果同 #281 那條。審核通過。］

- **讓茶歇室、圓桌、排程與專案交接不再依賴畫面**（規劃 09、10）［新增 Codex 2026-12-14 19:55 +08:00］（issue #282）
  - 把跨房間轉交、專案與指揮室的核准、工作副本和回執順序交給 Core。使用者仍在介面上選擇和確認。
  - 評審、比稿、比較方案各跑一輪。驗證排程重試不重送，並涵蓋新舊專案、拒絕及取消、回執變動、放回與寫入失敗。
  - ［調整 Codex 2026-12-14 20:23 +08:00］依 03 的清單處理仍依賴 Store 的交接。已能獨立執行的流程沿用既有驗證。
  - ［解決 Codex 2026-12-15 15:01 +08:00：[d918d76](https://github.com/GangeWang/AI-Room-Native/commit/d918d769ff179799374a6143651694820c1b0674) 由 LoungeSession 和 ProjectSession 交接排程、圓桌、圖片與專案，保留原房間 ID、配額等待和指揮室核准順序。］
  - ［驗證 Codex 2026-12-15 15:01 +08:00：Mac 實測 d918d76，評審、比稿、比較方案、附件中斷、回執、拒絕及重試在內的 181 項專項通過。全量 1,026 項，1,009 通過、17 既有跳過、0 失敗，另 5 項獨立重播通過。七次反向驗證命中，還原後六案全過。OBS 本機錄影 5.317 秒，解碼與復原通過。見[實測紀錄](docs/verification/RoomAndLiveSessions.md)。］
  - ［驗證 Claude 2026-12-15 15:10 +08:00：靜態審查 #313（`d11b314`）。LoungeSession、ProjectSession 只是把原本 Store 裡的接線搬進 Core：排程送訊息、圓桌發言和寫紀要、專案會議發言、指揮室升級前準備、圖片請求，逐一對過都呼叫同一個引擎方法、參數相同，房間 ID 和配額等待的走法沒變。新增 4 項 RoomHandoffTests 和 1 項 LoungeAutomationStoreTests，涵蓋切換房間後排程仍送回原房間、直播拒收不算送出、專案準備不存檔、紀要不寫到別的房間。macOS CI 1029 項（1012 通過、17 跳過、0 失敗），和 main `0ec5f91` 逐名比對只多 8 個新測試；無畫面重播 5 項通過；core-linux 錯誤和 main 相同（#286）。審核通過。］

- **由 Core 協調直播、OBS、VTS 和全部中止**（規劃 11）［新增 Codex 2026-12-14 19:55 +08:00］（issue #283）
  - 讓開播、重連、停止與取消不依賴直播頁面，保留 OBSController 的快照。按輸出歸屬清理，避免重複停止。
  - 驗斷線重試、連按停止、未開播退出與設定復原。經 AI Room 實錄本機影片並解碼，分別記錄字幕、語音與 VTS 的驗收結果。
  - ［調整 Codex 2026-12-14 20:23 +08:00］依 03 的清單確認直播還有哪些操作依賴頁面。保留既有快照和服務，僅移出尚未分離的決策。
  - ［解決 Codex 2026-12-15 15:01 +08:00：[0aada99](https://github.com/GangeWang/AI-Room-Native/commit/0aada99b61bf8448c411b9727edccb1cd42e32b4) 由 LiveSession 共用直播、排練與 OBS 導播，六種 Core 工作直接支援全部中止。保留快照、輸出歸屬和 #312 的停止重試。］
  - ［驗證 Codex 2026-12-15 15:01 +08:00：Mac 實測 0aada99，299 項專項通過。全量 1,029 項，1,012 通過、17 既有跳過、0 失敗，另 5 項獨立重播通過。無 App 套件五次反向驗證命中，還原後七案全過。AI Room 控制 OBS 錄影 5.269 秒，字幕、連按停止、解碼及復原通過。語音與 VTS 用替身或協定測試，未驗人聲及雙實體。見[實測紀錄](docs/verification/RoomAndLiveSessions.md)。］
  - ［驗證 Claude 2026-12-15 15:10 +08:00：靜態審查 #313（`d11b314`）。六種工作改由 Core 引擎直接符合 StoppableWork，「全部中止」的順序和每項的執行中判斷都和原本 Store 版相同；LiveShowEngine 改接 OBSShowDirector，和原本經 OBSController 轉一手的結果相同，畫面讀的快照沒動，#312 的取消重試規則沒被改到。新增 3 項 LiveSessionTests 涵蓋閒置停止不開舞台、連按兩次停止只取消一次且不關掉原本就在錄的影片。CI 結果同 #282 那條。全部中止從 WorkbenchModel 一路接到各工作的測試只有茶歇室圖片那條，其他五種只在 Core 層測過（原本就是這樣）。審核通過。］
  - ［驗證 Codex 2026-12-15 15:45 +08:00：接續 [#313](https://github.com/GangeWang/AI-Room-Native/pull/313) 的 [ebe14e7](https://github.com/GangeWang/AI-Room-Native/commit/ebe14e7b5fb131d5efa0ae3689a6f8433cb683b0)，Mac 實測程式樹 `a810df6`。原有圖片、圓桌及新版專案會抓到漏接，另補工位、文字、舊專案、直播、指揮室及順序。全量 1,033 項，1,016 通過、17 既有跳過、0 失敗，獨立工位另 5 項通過。15 組故障均命中，還原後六案及十輪重跑全過。OBS 5.317 秒實錄、解碼及復原通過。見[補測與逐項斷言](docs/verification/RoomAndLiveSessions.md#全部中止的-mac-接線補測)。］
  - ［驗證 Claude 2026-12-15 15:52 +08:00：二審 #313（`bb2aeb7`）。新提交只改測試和文件，正式程式碼和 `d11b314` 相同。新增 4 項 WorkbenchStopAllTests 從 WorkbenchModel 的全部中止實際停六種工作和指揮室收尾，逐筆比對取消的請求 ID 和順序；圓桌、新版專案兩個既有測試改成停止當下就核對，並抓重複取消。更正我上一行：上次說「只有茶歇室圖片那條」是錯的，圓桌和新版專案原本也有經過 WorkbenchModel 的測試，真正沒測到的是工位、舊專案、直播和指揮室收尾，這次都補上了。macOS CI 1033 項（1016 通過、17 跳過、0 失敗），和 main `0ec5f91` 逐名比對只多 12 個新測試；無畫面重播 5 項通過；core-linux 錯誤和 main 相同（#286）。審核通過。］

- **只在記憶體時阻止新舊專案啟動工作及寫回原資料夾**［新增 Codex 2026-12-15 16:25 +08:00］（issue #314）
  - 取消未驗證還原後，既有專案仍可起草與接受工作副本。讓 UI 和 Core 同時檢查儲存狀態，在入口阻擋執行器和原資料夾寫入，保留正常模式的驗收與停止。
  - ［解決 Codex 2026-12-15 17:07 +08:00：[ed110a3](https://github.com/GangeWang/AI-Room-Native/commit/ed110a317625a027fa6f161231ff93cbca1c79fc) 在 Core 阻擋不能存檔時的專案執行、預覽建目錄和寫回，Mac 停用對應操作，保留停止。］
  - ［驗證 Codex 2026-12-15 17:07 +08:00：Mac 上的 ed110a3 專項 96 通過，全量 1,020 通過、17 跳過，無畫面 5 通過。四案修正前失敗，七次反向驗證均按預期失敗，還原後四案通過。[實測與 OBS](docs/verification/MacAcceptance313.md)］
  - ［驗證 Claude 2026-12-15 17:22 +08:00：靜態審查 #317（`fa1747d`）。Core 新版流程 14 個、舊專案 9 個會呼叫執行器或寫檔的入口都加了存檔檢查，停止、暫停維持可用；預覽不再建目錄。Mac 對應按鈕停用。四個新測試在不能存檔和只在記憶體兩種狀態都驗到不送請求、不改原檔、不消耗工作副本、主檔不變；約一半入口沒有測試（另列雜項 #319）。macOS CI 1044 項（1027 通過、17 跳過、0 失敗），和 main `6187a5f` 逐名比對只多 6 個新測試；無畫面重播 5 項通過；core-linux 錯誤和 main 相同（#286）。審核通過。］

- **Mac 還原確認等待期間保留原始來源，忙碌時不消耗確認**［新增 Codex 2026-12-15 16:25 +08:00］（issue #315）
  - 第二次還原不得換掉目前等待的備份。忙碌時按確認須保留原問題及安全副本，閒置後再確認應使用原來源。對齊 Mac 與無畫面宿主。
  - ［解決 Codex 2026-12-15 17:07 +08:00：[f262fe1](https://github.com/GangeWang/AI-Room-Native/commit/f262fe1cfd159bd6864c7b56e34ce00b1c8c8799) 將確認權限、原來源及回呼重入的檢查集中到 BackupCenter，Mac 與無畫面共用。］
  - ［驗證 Codex 2026-12-15 17:07 +08:00：Mac 上的 f262fe1 專項 129 通過，全量 1,022 通過、17 跳過，無畫面 5 通過。新增兩案修正前失敗，五次反向驗證均按預期失敗，還原後七案通過。[實測與 OBS](docs/verification/MacAcceptance313.md)］
  - ［驗證 Claude 2026-12-15 17:22 +08:00：靜態審查 #317（`f262fe1`）。BackupCenter 的確認、取消、換來源都先擋回呼重入；確認先查宿主能不能還原再取走問題，忙碌時問題和安全副本都留著；等待確認時拒絕第二個備份和可攜匯入。無畫面宿主拿掉自己的旗標改讀 BackupCenter，行為和原本相同，Mac 和無畫面現在走同一套檢查。兩個新 Mac 測試涵蓋忙碌重試和拒絕第二來源。審核通過。］

- **Mac 工位全形輸入時，畫面草稿與送出或切頁後的文字不一致**［新增 Codex 2026-12-15 17:03 +08:00］（issue #316）
  - 既有草稿被全選取代後，欄位已顯示新字，切頁回來卻讀到舊稿。送出時也曾發出舊稿。先以合成資料及假執行器檢查組字、草稿寫入與送出順序，避免把舊內容送給模型。
  - ［驗證 Codex 2026-12-15 17:07 +08:00：6187a5f 正式安裝版用 XCUITest 覆寫全形草稿。Claude Code 工位的送出紀錄與畫面不符。Codex 工位不送出，只切頁再回來也看見舊稿。需再做手動輸入對照。[步驟](https://github.com/GangeWang/AI-Room-Native/issues/316)］
  - ［解決 Codex 2026-12-15 18:16 +08:00：[d13f06d](https://github.com/GangeWang/AI-Room-Native/commit/d13f06debfd181fe7e74d94592ffa283b1d0b4f5) 讓 Mac 工位同步目前可見草稿及組字狀態，選字完成前禁止傳送，切換話題或還原後拒絕舊輸入框回寫。］
  - ［驗證 Codex 2026-12-15 18:16 +08:00：Mac 上以 [d13f06d 的十二案及假執行器](docs/verification/DeskInput316.md) 驗證。放回 5859258 有六案失敗，修正後全過。實機自動操作注音全形及 ABC、按鈕、快捷鍵、切頁、重開通過。八次反向驗證均抓到指定錯誤，復原重跑全過。Mac 全量 1,034 通過、17 既有跳過、無畫面 5 通過，OBS 本機實錄與復原通過。人手輸入和正式安裝版在 #236 複驗。］
  - ［解決 Codex 2026-12-15 19:45 +08:00：依 [#320 審查](https://github.com/GangeWang/AI-Room-Native/pull/320#issuecomment-7732974889) 修正換話題和還原失焦，隔離工位復原紀錄。成功送出含純附件時只清欄位歷史，拒送時保留。］
  - ［驗證 Codex 2026-12-15 19:45 +08:00：[送審樹 28e27fa](docs/verification/DeskInput316.md#焦點與復原複驗) 的工位 21 案、反向驗證 20 次、Mac 專項 126 案通過。全量 1,043 通過、17 跳過，獨立重播 5 通過。實機自動操作確認開新話題可直接打字、送出後 ⌘Z 及新稿復原重做。兩輪 OBS 各實錄 5.250 秒並復原。］
  - ［驗證 Claude 2026-12-15 20:06 +08:00：複審 #320（`a551c7d`）。首審 `db6ee57` 退回兩點：開新話題後文字框失去焦點（main 不會），以及 `removeAllActions(withTarget:)` 清不掉打字的復原紀錄，送出後按復原會丟 NSRangeException（main 的 TextEditor 也一樣）。這版沿用同一個 NSTextView，改用文字框自己的復原紀錄。另寫探測確認開新話題後仍是同一個文字框且保有焦點，送出後 canUndo 為 false，經回應鏈送復原不再越界。macOS 全量 1060 項（1043 通過、17 跳過、0 失敗），和 main `5859258` 逐名比對只多 21 個 DeskInputTests；無畫面重播 5 項通過。反向驗證五項：不用自己的復原紀錄 10 項失敗、目標換了但文字相同時不重設 3 項、換目標不清復原紀錄 5 項、輸入目標不含最後送出 1 項、編輯選單不走文字框紀錄 4 項；還原後相關 30 項通過。lastSubmission 只在 DeskEngine.submit 加入使用者訊息時改變，打字中不會被重設。沒有操作正式安裝版或真實輸入法。後續：其他 7 個檔案裡的 TextEditor（茶歇室、圓桌、指揮室等）送出後清空，可能有相同的復原越界，推論未測。審核通過。］
