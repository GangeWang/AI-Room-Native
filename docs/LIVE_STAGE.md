# 直播舞台：TTS + VTube Studio（Live2D）

左側「直播舞台」設定；茶歇室的「AI 直播」開始後自動套用。在場只有一位已啟用的 AI 時，它會獨自開台、對觀眾說話；兩位以上則輪流接話。

## agent 自己操控身體（預設）

「直播舞台」最上面的「讓 agent 自己操控身體和聲音」開著，而且在場成員都跑在 Claude Code 或 Codex 上時，直播改用這個方式。其他情況（例如有 DeepSeek、agy、ZCode 成員），照下面的「流程」由 AI Room 代演。

```text
開播 → 每位成員的 agent 啟動一個整場常駐的對話，唯一的工具是自己的「身體」（airoom-body，MCP）
  → 身體透過本機 socket 向 AI Room 報到（出示這場直播的隨機密語），拿到自己的 VTS 連接埠、token、聲音設定
  → AI Room 輪流把發言權交給一位：送「輪到你發言」，等這一輪結束再收回
  → 拿到發言權的 agent 用 say 開口（念完才回傳）；pose／expression 隨時都能用，邊說邊動就在同一則訊息裡同時呼叫
  → 身體每念一句就回報 AI Room，AI Room 寫進聊天紀錄，並轉告其他 agent「[某人 說] …」，他們可以自己用動作反應
  → 主持人插話、觀眾留言也會即時轉告每位 agent
```

- **身體不會自作主張**：只會自己眨眼，不會呼吸或晃動，其他都維持 agent 最後擺的姿勢。VTube Studio 規定外部參數每秒至少要重送一次，否則會回到原值，所以身體會以 30 Hz 持續送出同一組值。
- **工具**：`say`（說話）、`pose`（頭、視線、眼睛、眉毛高低與角度、笑容、雙手）、`expression`（表情開或關）、`motion`（播動作熱鍵）、`describe_body`（查看身體）。
- **表情是明確開關**：`expression` 用 VTS 的 `ExpressionStateRequest` 讀哪些表情開著，再用 `ExpressionActivationRequest` 開或關，不走會「再按一次就關掉」的熱鍵。打開一個表情會先關掉其他開著的，所以一次只有一個；`on=false` 才會關。名稱可以寫表情檔名（`happy` 會找到 `AIROOM_happy.exp3.json`），或熱鍵名稱（`開心`）。
- **動作**：`motion` 觸發模型裡「播放動畫」類的熱鍵（例如揮手、點頭）。接下來 `seconds` 秒（預設 5，最多 10）身體不送頭部角度和手臂，讓動畫自己動；嘴型、眼睛、眉毛、笑容照送。動畫和外部參數誰蓋過誰還沒在實機確認。
- **眉毛角度**：VTS 沒有對應眉毛角度的追蹤輸入，所以身體連線時會建立成員自己的自訂參數 `AIROOM<成員>BrowAngle`（-1 生氣～1 困擾）。要在模型的 VTS 參數設定把它接到眉毛角度，例如 claude 模型的 `ParamBrowLAngle`、`ParamBrowRAngle`（輸入 -1～1 對應輸出 -1～1）。沒接就不會動。
- **工具只有身體**：Claude Code 以 `--tools ""`、`--strict-mcp-config`、`--allowedTools mcp__body` 啟動；Codex 關閉外掛、App、電腦操作、瀏覽器、shell 等功能，並停用設定檔裡的所有 MCP，只留身體。工作資料夾是空的暫存資料夾。
- **發言權**：沒拿到發言權時 `say` 會被身體拒絕；主持人收回時正在念的句子會停下。
- **額度**：每位成員每聽到一句話就多一輪思考，比代演模式耗額度。
- AI Room 自己的 VTS 連線在這段期間不送任何參數，避免兩邊搶同一個參數；直播結束後恢復。

## 流程（AI Room 代演）

```text
AI 回覆（可含 [happy] 等情緒標籤）
  → LiveCueParser：只認 8 種白名單情緒，其他標籤丟棄；共用紀錄只存去標籤後的文字
  → LiveEvent（speaker / utterance / emotion / turnID / sequence）
  → LiveStageController：觸發該情緒對應的 VTS 熱鍵 → macOS TTS 念出 → 依音量 30 Hz 注入 MouthOpen
  → 念完才進入下一輪（多位 AI 不會同時說話）
```

念的同時，下一位 AI 已經開始寫自己的台詞（只等上一句定稿，不等念完），念完再等「間隔」秒數（0–180，預設 3）就接上。
代價：某人說話時插入的觀眾留言或主持人插話，要再晚一輪才會被接到；每 12 輪的摘要那一輪不會提前準備。

## 第一次設定（兩位各一個原生版 VTube Studio）

用的是原生版 `/Applications/VTubeStudio.app`（Apple Silicon，bundle id `com.Denchi.VTube-Studio`，不需要 Steam）。

1. AI Room →「直播舞台」→ 勾選「連接 VTube Studio」→ 按 **開啟 VTube Studio**。
   AI Room 依連接埠由小到大一個一個開（`open -n /Applications/VTubeStudio.app --args --nosteam`），等前一個的 API 起來才開下一個，開好就自動連線。
   手動開也可以：同一行指令執行兩次，**等第一個起來再開第二個**。
2. 第一次使用時，在 VTS 設定開啟 **Start API**。兩個實例共用同一份設定，開一次兩個都會生效；開好後再按一次「開啟 VTube Studio」或各自按「連線」。
3. 兩個 VTS 各跳一次授權視窗，外掛名分別是 `AIROOM Native (codex)`、`AIROOM Native (claude)`，都按 **Allow**。Token 存在本機加密資料，之後重開 AI Room 不用再按。
4. 在每位成員卡的「模型」選該成員的 Live2D 模型。兩個實例共用「上次的模型」，開起來會是同一個；連線後 AI Room 會自動換成這裡選的。
5. 把各情緒對應到該模型的熱鍵，勾選「用語音念出發言」，選聲音 → 按「試演」。
6. OBS：加兩個 NDI 來源，`Live2D Camera NDI5`（先開的，8001，預設是 GPT 娘）和 `Live2D Camera NDI5 2`（後開的，8002，預設是 Claude）。聲音從系統預設輸出播放，以「桌面音訊」擷取。

### 連接埠和 NDI 名稱依啟動順序決定

VTS 每開一個實例就佔用 8001 起的下一個空連接埠，NDI 名稱也照順序編號，不會綁定某位成員。所以永遠先開 GPT 娘、再開 Claude；用「開啟 VTube Studio」按鈕就會照這個順序。

### 授權為什麼是每位成員一個外掛名

兩個實例共用 `StreamingAssets/Config/Plugins` 裡的授權檔，而 VTS 每個外掛名只留一份授權。以前兩位都叫 `AIROOM Native`，第二位按 Allow 時，第一位的 token 會立刻失效。現在每位成員各用一個外掛名，各自授權，互不影響。從舊版升級後，兩邊各要再按一次 Allow。

### 斷線

VTS 關掉或斷線時，AI Room 會在 1、2、5 秒後重試，之後每 10 秒一次，約 5 分鐘後停止。自動重連只用存好的 token，不會跳授權視窗；token 失效時會停下來，請你按「連線」重新授權。

## Windows 的 OBS 舞台

1. 在 OBS Studio 開啟「工具 → WebSocket 伺服器設定」，確認連接埠和密碼。
2. 在 AI Room 的「直播間」選好主題與主持成員，再到「舞台設定 → OBS Studio」啟用 OBS。填入連接埠和密碼後，按「連線」及「建立直播場景」。
3. 在 OBS 預覽「AI Room 直播」。背景、主題、字幕與聊天室可直接使用。要顯示主播畫面，請先開啟 VTube Studio 的 Live2D Camera NDI，確認 OBS 已載入 DistroAV，再建立一次場景。
4. 「開始直播時」預設只更新 OBS 場景。要啟動錄影或推流，可在這裡選擇輸出模式。AI Room 會讀回 OBS 的狀態確認輸出啟停。收播會停止當場由 AI Room 啟動的輸出。OBS 已在輸出其他場景時，AI Room 會保留節目場景和原有輸出，並只更新自己的場景。

主持人插話與觀眾留言由直播間底部手動輸入。OBS 聊天室會顯示主播發言、主持人插話和觀眾留言，由新到舊依換行後的行數填滿面板。字幕可在舞台設定切換。Windows TTS 從預設裝置播放，請在 OBS 選對「桌面音效」的裝置。OBS 密碼留在加密的本機資料中。

舞台設定會顯示確認後的錄影、推流與停止結果。若輸出有異常，可在 `%LOCALAPPDATA%\AIROOMNative\startup.log` 找 `OBS` 開頭的請求名稱與結果。紀錄省略密碼、字幕、留言及 WebSocket 封包。

Windows 實測使用隔離 OBS 設定檔和本機 RTMP 接收端。可用兩個 VTube Studio 內建模型分別確認 `Live2D Camera NDI5` 和 `Live2D Camera NDI5 2`，再跑兩輪 Codex 身體工具直播，核對字幕、留言、錄影檔和收播後的輸出狀態。

## AI 接管骨架

成員卡勾「讓 AI 接管骨架」後，AI 可以在台詞裡寫姿勢標籤，念到那句時生效：

```text
[pose head=-15,5,10 gaze=left eyes=0.9 brows=0.6 smile=0.8 arms=0.8,0 elbows=0.8,0 in=0.5] 你看那邊！
```

- `head` 轉頭／點頭／歪頭（角度）、`gaze` 視線、`eyes` 眼睛、`brows` 眉毛、`smile` 笑容：送 VTS 內建的追蹤參數。
- `arms=左,右`（上臂）、`elbows=左,右`（手肘），各 -1～1：送成員自己的 VTS 自訂參數 `AIROOM<成員>ArmL/ArmR/ElbowL/ElbowR`。連線時 AI Room 會自動建立這些參數，但要在模型的參數設定裡把它們接到手臂參數，例如 claude 模型的 `ParamArmLA/RA`（上臂）、`ParamArmLB/RB`（手肘），範圍 -1～1 對應 -10～10。
- AI Room 以每秒 30 次平滑補間送出；沒說話時自動眨眼、呼吸、輕微晃動。數值都會限制範圍，無法辨識的標籤直接丟掉、不會念出來。
- 模型要有做該部位的形變才會動。直播舞台頁的「骨架串流」那行會顯示已送出的幀數、頭部角度和嘴型數值，方便對照。

## OBS 接入（macOS，2026-12）

「直播間 → 舞台設定 → 連接 OBS（直播輸出）」。AI Room 透過 obs-websocket 5（OBS 28 起內建，`ws://127.0.0.1:4455`）建一個「AI Room 直播」場景，只動自己的場景和名稱以「AI Room」開頭的來源：

| 來源 | 種類 | 內容 |
|---|---|---|
| AI Room 背景圖 | `image_source` | AI Room 用程式畫的燈下舞台＋右側聊天室面板（`OBSBackground`，依畫布大小產生，存在 Application Support/AIROOMNative/obs/） |
| AI Room · <成員> | `ndi_source`（DistroAV） | 每位主播的 VTube Studio 畫面，背景透明 |
| AI Room 主題 | `text_ft2_source_v2` | 左上 LIVE 標籤旁的主題 |
| AI Room 聊天室 | `text_ft2_source_v2` | 兩位 AI 的發言、主持人插話、觀眾留言，依面板高度捲動 |
| AI Room 聲音 | `sck_audio_capture`（type 0） | Mac 的系統聲音（TTS） |

開播時可選：不動輸出、錄影、推流、推流＋錄影；收播時只停 AI Room 自己開始的。每個送給 OBS 的請求和結果都記在系統紀錄（`/usr/bin/log show --predicate 'subsystem == "dev.airoom.native" AND category == "obs"'`，只記請求名稱，不記密碼或文字）。

### 踩過的坑（Windows 接 OBS 時請先看）

標記：**[兩邊]** 兩個平台都會遇到；**[Mac]** 只有 macOS；**[Windows]** Windows 該怎麼做。

1. **[兩邊] OBS 的 WebSocket 伺服器預設是關的。** 要在 OBS「工具 → WebSocket 伺服器設定」勾「啟用」並按 OK；只開視窗不按 OK 不會存。按「Generate Password」會換掉密碼，AI Room 要重貼。
2. **[Mac] Mac 版 VTS 沒有 Spout，也沒有 Syphon，透明畫面只能走 NDI。** OBS 要裝 DistroAV 外掛＋NDI Runtime 6.3 以上（Homebrew 預設倉庫的 distroav 已停用，用官方 tap：`brew tap distroav/tap && brew trust distroav/tap && brew install --cask distroav/tap/distroav`，會順便裝 libndi，約 470 MB，pkg 要管理者密碼）。
   **[Windows]** VTS 內建 Spout2；OBS 用「遊戲擷取」勾「允許透明」即可，不需要 NDI。
3. **[兩邊] VTS 的背景要設成透明，NDI/Spout 才帶得出透明度。** 預設的圖片背景會整張送出（粉紅底）。
4. **[Mac] DistroAV 的 Sync 一定要設 Network（`ndi_sync` = 1）。** 預設的 Source Timing（2）會讓 VTS 的 NDI 5 畫面卡成個位數幀；VTS 自己的說明也這樣要求。AI Room 建場景時會自動設成 1。
5. **[Mac] NDI 來源名稱可能還沒被 DistroAV 列出來。** `GetInputPropertiesListPropertyItems` 有時回空清單，來源名就留空、畫面全黑。AI Room 找不到時直接填「大寫主機名 (串流名)」，例如 `GANGES-MACBOOKPRO (Live2D Camera NDI5)`，訊號出現後會自己接上。NDI 串流名依 VTS 開啟順序：8001 是 `Live2D Camera NDI5`、8002 是 `Live2D Camera NDI5 2`。第二個實例也要在 VTS 裡開啟 NDI。
6. **[Mac] OBS 的 FreeType 文字載不到 PingFang。** 紀錄會出現 `FT2-text: Failed to load font PingFang TC`，文字完全不顯示。改用 `Heiti TC`（`/System/Library/Fonts/STHeiti Medium.ttc`）。
   **[Windows]** 文字來源是 `text_gdiplus_v3`，字型用系統有的中文字型（例如 Microsoft JhengHei），先在 OBS 手動試一次確定顯示得出來。
7. **[兩邊] OBS 的自動換行只在空白處斷。** 中文一長串沒有空白，結果都斷在英文的空白上（「VTube」／「Studio」被拆開）。AI Room 自己算換行（`OBSProtocol.wrap`：中文一格、英文半格、英文單字和數字不切開），並關掉 OBS 的自動換行。不要用不換行空白（U+00A0）繞過：Heiti TC 沒有這個字，會畫成「□」。
8. **[Mac] Mac 的 OBS 預設不收系統聲音，錄影會沒聲音。** 要加「macOS 音訊擷取」（`sck_audio_capture`，type 0＝整台電腦），而且要用整台電腦的聲音，不能只抓 AI Room：身體模式的 TTS 是各成員的 `airoom-body` 程式念的。第一次加時 macOS 會要求給 OBS 螢幕和系統錄音權限。
   **[Windows]** OBS 預設就有「桌面音效」，通常不用另外加。
9. **[兩邊] 聊天室要依高度裝，不能只限則數。** 只留「最新 8 則」時，長句會溢出面板、看起來像不會捲動。現在從最新往回算換行後的行數，裝滿就停，舊的從上面捲掉。
10. **[Mac] OBS 以聊天室顯示發言。** **[Windows]** 已有獨立字幕區，可在舞台設定選擇是否顯示。
11. **[兩邊] 收播時錄影曾經沒停（前兩場，原因沒抓到）。** 現在開始／停止後都會再查 `GetRecordStatus`，停止前連線斷了會重連，結果顯示在舞台設定；第三場確認會自動停。若再發生，先看上面的系統紀錄。
12. **[兩邊] 沒有 OBS 程式的舊版本一存檔就會把 OBS 設定（含 WebSocket 密碼）丟掉。** 裝過有 OBS 的版本後，不要再裝回更舊的版本。
13. **[兩邊] Claude 的 agent 不開口，先查 Claude Code CLI 有沒有登入。** AI Room 啟動的 Claude Code 讀的是 CLI 自己的登入，跟 Claude app 的登入是分開的；CLI 登入過期時，每一輪只回 `Failed to authenticate: this login reached its time limit…`，AI Room 會記成「這一輪沒有開口」。用 `claude auth login` 重新登入（Mac 上的 `claude` 指令可指到 Claude app 內建的那支）。
14. **[兩邊] WebSocket 用戶端：Hello 可能比等待者先到；逾時一定要結束等待中的請求。** 否則密碼錯時連線會卡死（單元測試抓到過）。
15. **[Mac] zsh 有一個內建指令也叫 `log`，** 查系統紀錄要用 `/usr/bin/log`。

## 限制（尚未完成）

- TTS 使用 macOS 內建聲音；更自然的聲音需在系統設定下載「加強版／高品質」語音。外部 TTS 服務尚未串接。
- 直播平台留言（YouTube／Bilibili）仍需手動插入。macOS 已實測錄影，Windows 已實測錄影與本機 RTMP。公開平台推流與 OBS 搭配直播姬的雙端推流仍待驗證。
- Windows 已實測雙 VTube Studio 實例授權。重開 AI Room 後能用保存的授權連回兩路，重啟 Claude 的測試實例也會自動重連並載入指定的 Wanko 模型。VTube Studio 啟動提示可能擋住模型載入，先關閉提示再試。macOS 端這套流程仍待實機驗收。
- `URLSessionWebSocketTask` 應會自動合併 VTS 拆成多段的長訊息（推測，尚未實機確認）。
