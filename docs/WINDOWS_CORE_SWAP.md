# Windows 換核計畫：改用共用 Swift Core

［新增 Claude 2026-12-24 09:11 +08:00］總表是 issue #391。這份只有計畫和實測，沒有改產品程式。

標記：**【實測】** 在這台 Windows 跑過；**【讀碼】** 只讀過程式；**【推論】** 還沒驗證。
環境：Windows 11 Pro x64、NTFS、Swift 6.4.3、.NET SDK 10.0.403、main `c657015`。資料全是合成的，沒有碰正式資料、憑證或真實模型。

## 結論

1. **接法選 A**：共用 Core 包成獨立程式 `airoom-host`，WinUI 用 stdin／stdout 傳一行一個 JSON。
2. **順序**：先做畫面（柑橘 2026-12-24 決定），核心等 #430 合併、解凍後再動。
3. **換核第一階段是路徑邊界（#388、#387）**，不是先把 76 筆紅字變綠。現在的 Core 在 Windows 上擋不住工作樹外的路徑，而且多數漏洞沒有測試會紅。
4. **換核期間舊 App 完全不動**。新 App 另開專案，全部頁面接好、存檔搬移驗過才切換。

## 接法比較【實測】

A 是獨立程式加管道；B 是同一程序載入 Swift DLL、走 C 介面。兩邊都用 Release，B 在真的 WinUI 3 程序裡測。

| | A 獨立程式 | B 同程序 DLL |
| --- | --- | --- |
| 空指令往返（中位） | 0.03–0.04 ms | 0.011 ms，直接呼叫 0.008 ms |
| 存檔時畫面停頓，2.2 MB 存檔 | 0 ms | 29 ms |
| 存檔時畫面停頓，21.8 MB 存檔 | 0 ms | 384 ms |
| Swift 核心當掉 | App 還在，237 ms 內重開宿主 | 整個 App 一起消失 |
| 附帶檔案 | 20 檔 90.5 MB，zip 31.5 MB | 執行階段檔案相同 |
| 給 CLI／TUI、遠端 SSH 共用 | 可以，同一支程式 | 不行 |

A 的其他數字：

- 啟動到可用：空存檔 168 ms、1,000 則訊息（2.2 MB）243 ms、10,000 則（21.8 MB）約 1.43 秒。記憶體 24 MB／46 MB。
- 整份快照：2.2 MB 中位 28 ms、21.8 MB 中位 280 ms（最久 605 ms）。只要話題清單 0.1–0.26 ms，單一話題 200 則 5–6 ms。
- 改 300 次草稿收到 299 次變更通知。

**不選 B 的理由**

- 往返快幾十微秒，使用者感覺不到；存檔卡住畫面 384 ms 感覺得到。
- `@MainActor` 可以和 WinUI 共存，條件很脆弱：DLL 必須由 UI 執行緒載入，並由它定時清 Swift 的主佇列。沒人清就完全沒有回覆；由背景執行緒載入再讓 UI 執行緒去清，整個 App 當掉（0xC000001D）。清佇列用的 `_dispatch_main_queue_callback_4CF` 是 libdispatch 的內部介面。
- 改成專用執行緒載入並清佇列可以消掉停頓（1 ms），但仍沒有當機隔離，也不能給 CLI 和遠端共用。

### 關閉與當機時的資料【實測】

| 情境 | 結果 |
| --- | --- |
| 正常結束再重開 | 草稿在 |
| 關掉 stdin | 59 ms 內自行收尾，草稿在 |
| UI 被強制結束 | 64 ms 內收尾，草稿在 |
| UI 有大量回覆沒讀就被強制結束 | 168 ms 收尾，最後一筆草稿在 |
| 宿主用不丟錯的 `FileHandle.write`，UI 消失 | **宿主當掉，草稿遺失** → 一律用 `write(contentsOf:)` |
| 宿主自己當掉 | 1.2 秒前存的草稿在，還沒存的字會掉 → 輸入中的文字由 UI 保管 |
| **兩個宿主同開一個資料夾** | **互相看不到，晚關的蓋掉早關的** → 開檔前先取得獨占鎖，拿不到就拒絕啟動 |

### 協定要點

- stdin／stdout 只走 UTF-8 JSON，一行一筆；紀錄走 stderr。stdin 結束等於要求正常收尾。
- 第一行交握：協定版本、Core 版本、支援的能力。版本不合就停在說明畫面，不開存檔。
- **送切片和增量，不送整份快照**：UI 訂閱目前畫面要用的部分，宿主合併短時間內的變更再送，串流回覆用附加。
- 寫 stdout 不可佔住主執行者，UI 讀得慢時合併或丟棄過期切片，不可無限堆積。
- 宿主需要畫面端做的事（語音、通知、開啟資料夾）走反向請求。做不到要回明確的「不支援」。
- 密碼只走管道，不放命令列參數，也不進紀錄。

## 換核前要修的失敗

全量 76 筆失敗在這台逐筆重現【實測】，另有 67 筆因為寫死 `/usr/bin/git` 而略過，**兩批都要算**。

| 群組 | 筆數 | 原因 | Issue |
| --- | --- | --- | --- |
| CLI 查找與一次性執行 | 約 44 | `UnsupportedCLIPlatform` 直接拒絕；測試替身是 `/bin/sh` 腳本 | #386 |
| 常駐輸入／輸出 | 17 | `AgentSessionInput`、`ProcessOutput.next` 回 `featureUnsupported` | #386 |
| Git／gh 執行 | 6，另加略過 67 | `GitProcessRunner` 在 Windows 直接拒絕 | #386 |
| 工作樹路徑與連結 | 6 | 只認 `/`；其中 2 筆是建符號連結權限不足（1314），**沒有跑到邊界斷言** | #388 |
| 副本復原權限 | 2 | 用 Unix 權限數值判斷 | #389 |
| 桌面交接 | 1 | 只認 `/` 開頭的路徑 | #387 |

目標不是把紅字變綠。替身要換成 Windows 原生執行檔，斷言不刪、不新增略過，產品要真的補上能力。

### 測試沒抓到的邊界漏洞【實測】

`WorktreePath.normalize`／`resolveInside`（`FileLockTable.swift`）只用 `/` 拆路徑，在 Windows 會放行：

- 走出工作樹：`..\outside.txt`、`a\..\..\outside.txt`、`junction/outside.txt`（目錄連接不需要權限就能建，實際讀到外面的檔案）、`C:\Windows\win.ini`、`C:/Windows/win.ini`、`\\server\share\x`。
- 碰到 `.git`：`.git\hooks\post-commit`、`.git./config`、`.git::$INDEX_ALLOCATION/config`、`GIT~1/config`。
- 附加資料流：`notes.md:stream`。
- `CommandRiskPolicy.isSensitive(".github\workflows\ci.yml")` 回 false。

同類寫法要一次查完【讀碼】：FileLockTable、CommandWorktree、CommandWorktreeReader、CommandRiskPolicy、CommandRoomToolCalls、WorkspaceDirectory、OwnerRepository、`Settings.swift` 的遮蔽清單、ZCode、DeskRecovery、DeskWorkspace、GeneratedImages、CLIEnvironment、DesktopApps。

## 平台缺口

工作量是推論：小約 200 行內，中 200–600 行，大 600 行以上，含測試。

| 項目 | Windows 做法 | 量 | 階段 |
| --- | --- | --- | --- |
| 路徑識別與邊界 | 一個平台路徑規則型別，同時認 `\`、`/`、磁碟機、UNC、裝置名、短檔名、資料流；最後以開啟後的實際路徑比對，無法確認就拒絕 | 中 | 1 |
| 測試替身 | Swift 寫一支小執行檔取代 `/bin/sh` 腳本 | 中 | 2 |
| `ProcessOutput.next` | 具期限的管道讀取。另驗 `readAvailable` 會不會等到緩衝區滿才回【推論】 | 中 | 2 |
| 逾時與回收 | Job Object，連孫程序一起收；啟動時就要進 Job，Foundation 的 `Process` 做不到，要自己呼叫 `CreateProcessW`【推論】 | 大 | 2 |
| Git | 查找 `git.exe`，環境變數補 `USERPROFILE`、`SystemRoot`、`TEMP`，處理長路徑與 `core.autocrlf` | 中 | 2 |
| `AgentSessionInput` | 有上限的寫入佇列，可取消，保留「送出前／送出後」的區別 | 中 | 3 |
| `LineSocket` | 具名管道，只准目前使用者、拒絕遠端連線 | 中 | 3 |
| CLI 查找 | 搬 `windows/AIROOMCore/Settings.cs` 已知的安裝位置，DeepSeek 參考 #111。`.cmd` 啟動要防參數注入，能直接找到 `node`＋`.js` 就不經過 `cmd.exe` | 中 | 4 |
| 登入 | 直接開終端機跑官方登入指令，不寫登入檔，#389 的登入檔權限問題隨之消失 | 小 | 4 |
| 存檔保護 | DPAPI 包金鑰＋AES-256-GCM，已在實驗跑通【實測】 | 小 | 5 |
| 匯出加密 | BCrypt 的 PBKDF2＋AES-GCM，已在實驗跑通【實測】 | 小 | 5 |
| 資料夾獨占鎖 | 開檔前鎖定，Core 目前沒有【實測】 | 小 | 5 |
| 資源回收筒 | Shell API。回收筒停用或網路磁碟會變成永久刪除，這時要拒絕【推論】 | 小 | 5 |
| 副本權限（#389） | 定義 ACL 保留與衝突規則 | 中 | 5 |
| 圖片檢查 | WIC，或只讀檔頭判斷格式與像素 | 中 | 5 |
| PDF 轉圖與抽字 | 系統的 `Windows.Data.Pdf` 不能抽字；評估隨附 PDFium（大小、授權要查）。做好前明確拒收 | 中 | 9 |
| 語音 | 沿用 .NET 的 `SpeechPlayer`，走反向請求 | 中 | 13 |
| VTube Studio 啟動 | 搬 Steam 路徑查找到現有注入點 | 小 | 13 |
| OBS／VTS WebSocket | `WebSocketVTSTransport` 只在 Apple 平台編譯。先試 `URLSessionWebSocketTask`，不行改 WinHTTP | 中 | 13 |

## Windows App 盤點

- **頁面**：11 頁都直接用舊 `AIROOMCore` 的型別（ProjectsPage 81 處最多，AttentionPage 4 處最少），多數是資料型別與列舉。版面可以留，型別要換成一組資料契約。
- **ViewModel**：5,716 行全部改接。每一頁用自己的 ViewModel，不再擴充 `WorkbenchModel`。
- **可以留**：不碰資料的 Controls、TrayService、Notifier、StartMenuService、StudioAssets、VTubeStudioLauncher。SpeechPlayer、LiveBodyHub、AIROOMBody 要改型別。
- **舊 `windows/AIROOMCore`（10,249 行）**：切換後保留一個正式版本週期，確認搬移沒有問題再刪。

**做法**：新開一個 App 專案，不參考 `AIROOMCore`，由編譯器保證沒有混用兩套核心。Design 和 Controls 共用，頁面一頁一頁搬。代價是換核期間頁面有兩份；舊版已決定不另外補修，所以不會變成兩邊同步。

### PR #111 與 0.3.0

- 使用者手上的發行版 `windows-v0.3.0` 沒有合併進 main，但包含在 #111 裡，所以 main 的 Windows 畫面比發行版舊。
- #111 合併 main 只有 `docs/PENDING.md` 一處衝突【實測】。
- **建議**：不整張合併。沿用它的 Views、Controls、Design（尤其指揮室頁面、對齊過的色票、高對比）；約 4,800 行 C# 核心和共用 Core 重複，不收。#112 隨之關閉。

## 舊存檔搬移（#239）

【實測】用每個欄位都有值的合成存檔，三個版本各做一次（main、0.3.0、#111）：

- main 和 0.3.0 的密碼匯出檔，共用 Core **打不開**，還誤報「密碼錯誤或檔案損壞」。實際原因是列舉寫成數字。`windows/README.md` 說可以跨平台搬，目前不成立。
- 舊的本機存檔直接給 Swift 讀也失敗（日期格式不同）。
- **只改 JSON 的轉換法，三個版本都能讀回**：解密後改 17 個日期欄位，把排程紀錄的 `result` 改名 `outcome`、`zCodePath` 改名 `zcodePath`，再交給 Core 匯入。舊檔前後雜湊相同。
- 會少的欄位：`settings.vtsPath`（要重選）、`liveStage.obs.captions`、#111 圓桌的 `withheldFiles`，以及可重算的衍生值。

**方案**

1. 新 Core 用**全新的資料夾**。它的預設位置 `%LOCALAPPDATA%\AIROOMNative` 舊版已經在用，檔名和檔頭也相同，不能共用。
2. 第一次啟動時讀舊資料夾、轉換、寫進新資料夾，逐類核對筆數和附件後才算完成。中途失敗就丟掉新資料夾的暫存結果，下次重來。
3. 舊資料夾只讀不改，也不自動刪除。搬移報告列出少了哪些欄位。
4. 退回舊版可以直接用原資料；搬移後在新版新增的內容不會回到舊版，畫面要講清楚。

轉換器只依賴解密和 JSON，不帶舊核心，所以舊 `AIROOMCore` 可以刪。Mac 端實際往返還沒測。

**另外發現的舊版錯誤【實測】**：`PortraitOffset.Clamped`（`windows/AIROOMCore/MemberCard.cs:72`）會無限序列化。使用者調過立繪位置後，**整份存檔每次都失敗**，只在狀態列顯示「儲存失敗」。main、0.3.0、#111 都有。

## 階段

每一列是一張 PR，單獨驗收。舊 App 從頭到尾都能建置、能發版。重構和修錯分開。

共同驗收：Mac、Linux、Windows 全量逐名比對，名稱不能消失、結果不能退步；不刪斷言、不新增略過；存檔格式不變。

### 畫面（先做，和核心無關）

| | 範圍 | 驗收 |
| --- | --- | --- |
| U1 | 樣本頁和離線截圖 | 淺、深、高對比各一張，內容對應 Mac 的 `00-specimen` |
| U2 | 收斂 token：六種字級、三階文字色、間距刻度、末端筆刷、勾選框圓角 | 樣本頁柑橘點頭；四種按鈕狀態截圖取樣都是暖色系 |
| U3 | 共用元件：頁首、卡片、區塊標題、提示框、徽章、空狀態、按鈕 | 同上，加鍵盤焦點與 100%／150% 縮放 |
| U4 | 視窗外框（方向待決定） | 鍵盤走完側欄，切換深淺色整頁跟著換 |
| U5 | 一次一頁，先「待你處理」，再首頁、工位、茶歇室 | 該頁寫死的字級和透明度歸零，附前後對照圖 |

**怎麼看到畫面【實測】**：`RenderTargetBitmap` 在視窗從不顯示的情況下可以存出 PNG，控制項和字型都正常，不會打擾桌面。限制：拍不到 Mica 和標題列。這次的對話在工作階段 1；從 SSH 進來的工作階段 0 沒測。外框階段需要真的開視窗截圖，動手前先問柑橘。

**字型【實測】**：正黑體只有 Light、Regular、Bold。指定 SemiBold 時，Windows 把 Regular 橫向加粗，100% 縮放的小字直筆黑、橫筆灰，看起來像明體。所以標題一律用 Bold，英文配 Segoe UI Semibold，粗細才接近，不必附字型。

**卡片圓角【實測】**：main 的 `StudioPanel` 把 `Double` 指定給 `CornerRadius`，不會報錯也不會生效，卡片一直是直角。

U1–U3 在分支 `claude/windows-ui-quality`，工作樹 `E:\airoom-ui`。

### 換核（等 #430 合併）

| | 範圍 | Issue | 驗收 |
| --- | --- | --- | --- |
| 1 | Windows 路徑規則，所有呼叫點一次改完 | #388、#387 | 上面每一條漏洞各有測試，先在舊程式上失敗；連結用目錄連接再測一組；Mac／Linux 不變 |
| 2 | 原生替身、程序讀取、逾時回收、Git；加 Windows CI，失敗清單只能縮短 | #386 | 大量輸出、逾時、孫程序回收、寫入端被持有都有案例；67 筆 Git 測試實際執行 |
| 3 | 常駐輸入、具名管道 | #386 | 17 筆通過；停止、插話、取消不會重送 |
| 4 | CLI 查找、登入 | #386、#389 登入、#209、#210 | 76 筆歸零（除了第 5 階段的 2 筆）；ZCode 只做離線檢查 |
| 5 | 宿主的平台實作與獨占鎖 | #389 | 第二個宿主被拒絕；回收筒停用時拒絕刪除；副本復原 2 筆通過 |
| 6 | `airoom-host` 協定與 .NET 用戶端，沒有畫面 | | 重跑本文件的關閉與當機表；大存檔只送切片 |
| 7 | 舊存檔搬移器 | #239 | 三個版本的合成存檔；中途中斷可重來；Mac、Windows 各往返一次 |
| 8 | 新 App 外殼、待你處理、首頁、額度、設定、成員 | | 獨立資料夾試用；宿主當掉能自動重連 |
| 9 | 工位、附件、PDF | #207 | 逐條確認收件缺口 |
| 10 | 茶歇室、排程 | #208 | 沒有可收訊的成員時，草稿和排程都保留 |
| 11 | 圓桌、專案 | | 對照 `FEATURE_PARITY.md` |
| 12 | 指揮室（沿用 #111 畫面） | | 交付前再次核對邊界 |
| 13 | 直播、語音、OBS、VTS、身體工具 | #211 | 需要柑橘實機驗收 |
| 14 | 切換預設，開放搬移 | #391 逐張確認 | 用複製的資料演練一次搬移和退回 |
| 15 | 刪除舊 App 與舊核心 | | 至少隔一個正式版本 |

第 8–13 階段的功能齊全前，新 App 不對外發行。

## 風險

| 風險 | 對策 |
| --- | --- |
| 只看測試變綠，漏掉邊界 | 第 1 階段先補會失敗的測試，再改程式 |
| 搬移掉資料 | 舊資料夾只讀、核對筆數、可退回 |
| 兩個程式同開一份資料 | 獨占鎖；未來的 CLI 連到既有宿主，不另開一份 |
| 協定太大（各引擎公開方法約 174 個【讀碼】） | 每個階段只加當頁需要的指令 |
| Swift 執行階段讓安裝檔變大約 31 MB（zip） | 其中 ICU 佔 36.5 MB 未壓縮。靜態連結試過，缺 zlib、Brotli 等函式庫，沒成功，先不追 |
| Windows 目前沒有 CI | 第 2 階段補上 |
| 散布授權 | 發版前核對 Swift 執行階段、ICU、MSVC 可轉散發檔的授權文字 |

## 不做的事

- 不修舊 .NET 版（除非柑橘另外決定修立繪位置的存檔錯誤）。
- 不處理 ReFS（#382）。
- 不做 Linux／macOS 宿主、TUI、遠端 SSH 部署。協定會留餘地，實作另案。
- 不改存檔格式，不把 WinUI 改成跨平台 UI 框架。

## 還沒測的事

- **ARM64 實際執行**：全部程式碼可以編譯成 ARM64【實測】，但這台沒有 MSVC 的 ARM64 函式庫，沒能連結，也沒有 ARM64 機器可跑。注意 Swift 6.4.3 預設的建置系統會忽略 `--triple`，顯示成功卻產出 x64，要加 `--build-system native` 並檢查檔頭。
- Mac 端實際開啟轉換後的檔案。
- 工作階段 0 的離線截圖；150% 縮放的字型效果。
- 真實 CLI、OBS、VTube Studio。
- PDFium、WinHTTP WebSocket、Job Object 的做法。

## 需要柑橘決定

1. 接法：建議 A。
2. #111：建議拆出畫面沿用，不整張合併。
3. 舊存檔：建議首次啟動自動搬到新資料夾，舊的原封不動。
4. ARM64：建議先只出 x64。
5. 視窗外框：Windows 原生（`NavigationView`＋Mica，建議），或沿用 #111 的 Mac 式外框。
6. 立繪位置的存檔錯誤：要不要先替舊版出一個小修補。
