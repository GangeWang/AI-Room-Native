# 待處理事項

已知但還沒處理的事。做完就從這裡刪掉，在對應的 PR 或 commit 裡註明。

最後整理：2026-12-11。

## 資料安全

- **ZCode 寫入邊界的修正還沒實測**（macOS）
  - 寫入任務從 `edit` 模式改成 `build` 模式，由 AIROOM 只放行工作資料夾內的寫檔。規則有單元測試，但 Z.AI 方案額度在 2026-11-09 到期，所以還沒對真實的 ZCode 跑過（`AIROOM_LIVE_CLI=1 swift test --filter ZCodeTests`）。
  - 不確定的是 ZCode 收不收「放行」的回應格式。就算不收，結果是寫不進去，不會變成漏洞。
  - 2026-11-11 更新：Windows 版已對真實的 ZCode 實測過同一套政策（`build` 模式＋放行），「放行」的回應格式 ZCode 收下，寫入工作資料夾成功、終端機指令被拒（Windows PR #20 的 live 測試）。macOS 端本身仍未實測。
  - 2026-11-26：plan 模式把方案交給 `ExitPlanMode` 的讀法也已移植到 macOS（`ZCode.turnResult`／`toolPlan`，照 Windows `ZCodeTurn`，單元測試已移植），同樣等額度恢復後一起實測。
- **ZCode 唯讀模式能讀任何檔案，也能連網**（Windows 待跟進）：`plan` 模式會放行 Read、Glob、Grep、WebFetch、WebSearch，而且讀檔不限工作區。
  - macOS ✅（2026-12-01）：每一輪 `session/send` 都帶 `toolDenylist: ["WebFetch", "WebSearch"]`（ZCode 內部轉成這一輪的工具黑名單，依工具名稱過濾）。實測：ZCode 收下這個參數；注意欄位名是 `toolDenylist`，送 `toolDisallowlist` 會被拒（Unrecognized key）。網路工具真的從模型那邊消失，要等額度恢復才能實測。讀檔不限工作區仍然存在，但讀到的東西已經沒有對外的路。
  - Windows：`session/send` 同樣加 `toolDenylist`。
- **ZCode 權杖沒有檢查對象**（Windows 待跟進）：回答 `interaction/requestProviderRuntimeHeaders` 時沒有檢查 `providerId`。
  - macOS ✅（2026-12-01）：`ZCode.runtimeHeadersAnswer` 只在 `providerId`（以及 `modelSelection.providerId`，若有）是 `account:zai-start-plan` 時交出權杖，否則回 `{headersApplied: false}`。實測：正常的請求照樣拿到權杖。
  - Windows：同樣的檢查。
- **Windows 版的匯入**：✅ 已完成（2026-11-14，PR #27）。密碼匯入實作時就清掉程式路徑：`ImportPortable` 呼叫 `ClearMachineSettings`，並在匯入前列出原檔引用的資料夾、先備份再覆蓋（`windows/AIROOMCore/LocalState.cs`）。
- **GLM API 串流偶發停滯**（兩平台）：實測部分輪次 `turn.started` 後完全沒有 model request 事件，掛住 5 分鐘以上；重試（新工作階段）即可恢復。Windows 的 live 測試對每次呼叫做了重試，App 端仍靠使用者按「接著做」。

- **直播的身體工具協議**：✅ Windows 已完成（2026-11-29）：`airoom-body.exe`（MCP stdio 陪伴程式，named pipe 連 AI Room 的發言權管理）＋ show-long agent session（claude stream-json／codex app-server）＋舞台頁開關。**未實機驗收**：真實 VTS 的連線（Start API＋按 Allow）、模型參數把 `AIROOM<成員>BrowAngle`／手臂輸入接到形變、整場直播跑起來——與 macOS #47 相同留給擁有者。
- **匯出檔跨平台互通**：Windows 的密碼匯出已對齊 macOS 的檔案格式（PBKDF2＋AES-GCM＋Apple 日期編碼），macOS 讀 Windows 匯出檔理應可直接運作；尚未實測，建議各做一次往返。

- **降版會悄悄改寫成員用的程式**（macOS）
  - 現象：舊版本讀到不認得的程式名稱（例如還沒有 ZCode 的版本讀到 `ZCode`），會退回 Claude Code（`MemberCard` 解碼：`?? agent.builtInExecutor ?? .claude`），下次存檔就寫回去。
  - 影響：從新版退回舊版後，該成員實際改由 Claude 回答，畫面上沒有任何提示。
  - 已發生：2026-11-09 在開發機上輪流安裝不同分支的版本時，GLM 成員被改成 Claude Code（之後已由使用者刪除）。
  - 方向：保留不認得的程式名稱，暫停該成員並提醒，不要換成別的程式。
  - 狀態：**決定先不處理，之後再做。**

## 跨平台要對齊的

## 功能缺口

- **Gemini（Antigravity）**
  - 圖片和 PDF：✅（2026-12-11）。agy 的 stream-json 輸入只收文字，所以附件留在私有暫存資料夾，用 `--add-dir` 加進工作區，提示裡列出路徑讓模型用讀檔工具打開（agy 1.5.28 實測圖片和 PDF 都讀得到）。
  - 工位空白畫面的附件說明：✅（2026-12-11）只對收檔的程式（Claude、Codex、Gemini）寫「圖片、PDF」，ZCode、DeepSeek 只寫文字檔。
  - 茶歇室、圓桌、專案會議室：✅ 已實測（2026-12-11，build 441，搭配 Claude）。圓桌附圖片的準備、公開、互評、審議都正常；專案會議室由 Gemini 當負責人起草方案、實作並寫回。
  - 叫 Gemini 讀工作區外的檔案時，agy 會因為沒人能核准而直接結束這一輪，App 顯示「未輸出可辨識的回覆」。檔案沒被讀到（安全），但沒有說明；agy 的規則語法無法只擋「工作區外」，所以還沒改成 deny 規則。
  - 人物卡的人設是空的。
- **ZCode（GLM）**
  - 額度用完時只顯示「模型請求失敗（prompt_failed）」，看不出原因；Z.AI 其實有回 `exceed quota limit`。
  - 思考程度寫死成 low／medium／high／max，但各模型支援的不同（例如 GLM-5-Turbo 只有 disabled／enabled），選錯會直接失敗。應該從內建設定讀每個模型的選項。
  - 只收文字。
  - 回覆靠輪詢取得，不是逐字串流。
  - 方案寫死為 `account:zai-start-plan`。
  - 用的是內部協議，ZCode 更新後可能失效。
- **Kimi 執行端**還沒接。
- **直播的延伸功能**：留言匯入還沒做。
  - OBS（macOS）：場景、NDI 主播畫面、背景、主題、字幕、聊天室、開播時錄影／推流已接上（2026-12-01，`OBSController`）。在 OBS 33.0.3 實測過場景、背景、兩路 NDI 和主題文字。
  - 2026-12-02 錄影（不推流）實跑三場 agent 直播：聊天室、觀眾留言、聲音、自動開始錄影都正常；第三場收播時自動停止錄影成功（前兩場沒停，原因沒抓到，已加紀錄）。
  - **還沒實跑**：真的推流到平台。Windows 版還沒有 OBS 接入。

## 專案與發行

- ✅ 程式碼授權：PolyForm Noncommercial 1.0.0（`LICENSE.md`，2026-12-11）。DMG 裡還沒附上授權條款，之後可以考慮。
- DMG 沒有經過 Apple 公證（這是決定好的，見 FEATURE_PARITY）。
