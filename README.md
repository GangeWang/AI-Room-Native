# AI Room Native · 我們的 AI 工作室（原生版）

> **原出處：[tonyAmadeus/offAice](https://github.com/tonyAmadeus/offAice)（AIROOM · 我们的 AI 工作室）**
>
> 本專案是 AIROOM 的原生重新實作，有 macOS 版和 Windows 版（`windows/`，WinUI 3 + .NET）。功能設計、四個房間的工作方式、介面風格、人物與工作流程都來自原版，感謝原作者 [@tonyAmadeus](https://github.com/tonyAmadeus)。macOS 版以 Swift、Windows 版以 C# 重新撰寫，沒有使用原版的 TypeScript／Electron 程式碼；程式碼以 [PolyForm Noncommercial 1.0.0](LICENSE.md) 公開，限非商業使用；圖片素材沿用原版 AIROOM，人物立繪由 ZipZipPipe 繪製（需標註作者、不可商用）。詳見下方〈素材與授權〉。

把 Claude 和 Codex 請進同一個視窗，給每位成員名字、頭像和個性，讓它們像同事一樣：單獨幫你做事、一起聊天開會、各寫一稿互相比較、分工完成專案，最後由你驗收。每位成員背後都是真實的官方程式（Claude Code、Codex CLI），用你自己的帳號登入；AIROOM 負責把它們組織起來，並把說了什麼、做了什麼、改了哪些檔案都攤在你面前。

## 下載

兩個平台都在 [Releases](https://github.com/GangeWang/AI-Room-Native/releases)，版本號一致（`0.2.<commit 數>`），tag 分別是 `macos-v…` 和 `windows-v…`。Windows 版不會佔用「Latest」位置，以免舊版 macOS App 的更新檢查被干擾——到 Releases 頁自己挑平台。

上段的 `0.2.<commit 數>` 是 0.2.x 時期的規則。macOS 自 0.3.0 起從根目錄的 `VERSION` 讀取**產品版號**，commit 數用於 macOS 的 build 編號。兩個平台各自發版，下載時以對應平台的 Release 標籤和附件為準。[發版規則](docs/RELEASING.md)

**macOS**：下載最新的 `AI-Room-Native-<版本>.dmg`，打開後把 AI Room Native 拖到「應用程式」。

- **需求**：Apple Silicon（M 系列）Mac、macOS 14 以上。
- **成員程式**：至少登入一個官方 CLI（Claude Code、Codex、Antigravity 的 `agy`），在 DeepSeek Harness 裡存好 API 金鑰，或在 ZCode 桌面版登入 Z.AI。`agy` 要另外安裝（見 [Antigravity CLI 文件](https://antigravity.google/docs/getting-started?tab=cli)），和 Antigravity App 共用登入。Claude 會優先使用 Claude Desktop「Code」分頁附帶的 Claude Code；Codex 會優先使用 ChatGPT App 附帶的 Codex。都找不到時才找系統 PATH。
- **未經 Apple 公證**：App 有簽章但沒有公證，第一次開啟會被 macOS 擋下，請到「系統設定 → 隱私權與安全性」按「強制打開」。

**Windows**：下載最新的 `AI-Room-Native-<版本>-windows-x64.zip`，解壓後直接執行 `AIROOM.exe`，**免安裝**、不寫登錄檔；想被開始選單搜尋找到（等同 Spotlight／啟動台），在「設定 → 啟動」打開開關，之後按 Win 鍵輸入「AI Room」即可。

- **需求**：Windows 10 19041 以上（x64）。.NET 與 Windows App SDK 執行階段已整包打進 zip，不需另外安裝。
- **成員程式**：與 macOS 相同的原則——官方 CLI 由官方桌面 App 安裝與登入，AIROOM 只偵測路徑。Claude 優先使用 Claude App 自帶的 Claude Code（`%APPDATA%\Claude\claude-code\`，含 Microsoft Store 版）；Codex 優先使用 ChatGPT(Codex) App 自帶的執行檔（`%LOCALAPPDATA%\OpenAI\Codex\`）；ZCode 桌面版登入 Z.AI；Antigravity 的 `agy` 另外安裝（DeepSeek Harness 此平台未支援）。都找不到時才找 PATH。
- **exe 未簽署**：第一次執行時 Windows SmartScreen 可能提示「Windows 已保護您的電腦」，按「更多資訊 → 仍要執行」。
- **搬到另一台電腦**：密碼匯出／匯入的加密檔格式兩個平台相同，可以在 Mac 與 PC 之間搬資料（登入憑證不包含在內，到新電腦要重新登入）。

## 能做什麼

| 房間 | 適合的事 | 怎麼進行 |
| --- | --- | --- |
| 成員工位 | 一對一問答、起草、整理資料、小任務 | 多個話題、草稿、附件、逐話題選模型；個人資料夾直接修改，其他資料夾在副本修改，可套用或撤銷 |
| 茶歇室 | 閒聊、開會、請 Codex 畫圖 | 成員依內容接話、@ 點名、舉手、會議紀要；可「AI 直播」並插入觀眾留言或主持人插話 |
| 圓桌 | 評審、比稿、方案比較 | 各自獨立準備（同時進行）→ 公開 → 互評 → 問題清單 → 審議 → 採用並確認結論，可帶回專案 |
| 專案會議室 | 多任務分工、分輪交付 | 討論 → 選負責人 → 方案 → 執行與複核 → 驗收寫回；三種複核程度、並行任務、複核異議由你裁定、額度用完時等待或換人接手 |

其他：

- **人物卡**：名字、稱呼、一句話介紹、代表色、預設模型與思考程度、自訂立繪與頭像、長期記憶、作息與小習慣、成員關係。
- **新增成員**：可從 Claudia、GPTia、DS、Gemini、Kimi、GLM 等形象模板新增成員；好幾位成員可以共用同一個程式，各有各的人設與記憶。
- **待你處理**：成員的問題、待你決定的事、待驗收的成果集中在一處，可逐則忽略。
- **首頁儀表板**：成員卡、開工前檢查、專案進度。
- **排程**：每天、一次或固定間隔的提醒與成員發言；每日開場、成員低頻閒聊；全部暫停、最近觸發紀錄。
- **用量與額度**：向官方查詢 5 小時與每週剩餘額度，並統計 AIROOM 自己的呼叫次數。
- **資料與備份**：本機資料加密（macOS 用鑰匙圈金鑰、Windows 用 DPAPI 金鑰）；備份可先預覽內容再恢復。要搬電腦，用密碼匯出成一個加密檔（含附件與頭像），在新電腦輸入密碼匯入；格式兩個平台相同。
- **AI 直播與直播舞台（實驗中）**：把成員的發言念出來並驅動 Live2D 形象——情緒標籤、嘴型同步、AI 用 `[pose …]` 接管骨架、單一成員也能獨自開台、主持人插話下一句就回應。macOS 用內建 TTS＋原生版 VTube Studio；Windows 用 Windows 內建 TTS＋Steam 版 VTube Studio。設定方式見 [docs/LIVE_STAGE.md](docs/LIVE_STAGE.md)。

逐項和原版的對照見 [docs/FEATURE_PARITY.md](docs/FEATURE_PARITY.md)。

### 指揮室（macOS）

指揮室適合需要邊做邊調整的 Git 工作。選好資料夾、成員與呼叫預算後，把目標交給 Claude Code 或 Codex 指揮官。指揮官透過 MCP 派工、收回結果，再依進度追問或調整分工。

工作者在房間的 Git 副本中改檔，由 App 管理檔案鎖、提交和核准。成果可先交回本機分支，推送與開 PR 需由你確認。需要按固定流程複核與驗收時，也可以把房間升級成專案。[指揮室流程與限制](docs/COMMAND_ROOM.md)

## 和原版的差別

- **兩個平台都是原生**：macOS 用 SwiftUI／AppKit、Windows 用 WinUI 3＋.NET，都沒有 Electron 或 Node.js，各是單一程序。原版是 Windows 的 Electron 程式——Windows 版等於回到它的主場平台把它重寫成原生。
- **執行端有 Claude Code、Codex、Antigravity、ZCode**：原版另外支援的 Qwen、Kimi 等執行端暫未支援；Kimi 形象目前由上述程式代跑。DeepSeek Harness 僅 macOS 版支援。
- **不會自動更新、未簽署／未公證**：有新版本時 App 會提醒（macOS 讀 `macos-v…`、Windows 讀 `windows-v…`），請到 Releases 下載新版。macOS 拖進「應用程式」取代；Windows 解壓蓋掉舊資料夾即可，資料都會保留（資料存在使用者資料夾，不在程式資料夾）。
- **加密方式不同**：資料以本機金鑰（macOS 鑰匙圈／Windows DPAPI）加密，所以備份無法直接拿到另一台還原；跨機搬家用的是另一種密碼加密的匯出檔。

## 資源用量比較

### macOS

2026-11-04 在同一台 Apple Silicon Mac 上實測。原版（[tonyAmadeus/offAice](https://github.com/tonyAmadeus/offAice) commit `c6e2b59`，Electron 44.5.1）從原始碼以開發模式啟動；AI Room Native 為 0.2.58。記憶體是 macOS `footprint` 量到的實際佔用（也就是「活動監視器」顯示的記憶體），加總 App 的所有程序。

| 狀況 | 原版（Electron） | AI Room Native |
| --- | --- | --- |
| 剛啟動、閒置 30 秒 | 250 MB | 134 MB |
| 開過茶歇室、圓桌、用量、設定之後 | 約 350 MB | 115 MB |
| 長時間使用後（多輪對話） | 未量測 | 約 180 MB（高峰 280 MB） |
| 程序數 | 5 個（主程序、GPU、畫面、網路服務、執行服務） | 1 個 |
| 程式本體大小 | Electron 執行環境 288 MB＋程式 10 MB | 16 MB |
| 閒置時 CPU | 約 0.1% | 約 0% |

- 原版的記憶體大多在 GPU 程序：開過幾個畫面後，從 132 MB 漲到 223 MB。
- 量測時原版是全新安裝，沒有成員和對話；AI Room Native 已載入三位成員、立繪和茶歇室紀錄。即使如此，原版的用量仍約為 2–3 倍。
- 兩邊都沒有算進 Claude Code、Codex、DeepSeek Harness 這些成員程式本身：它們工作時用多少記憶體，換哪種介面架構都一樣。

### Windows

2026-11-23 與 2026-11-29 分兩次在同一台 Windows 11 專業版（Ryzen 7 7700X）機器上實測。原版（同上，commit `c6e2b59`，Electron 44.5.1）在這台機器上以開發模式跑；AI Room Native 用 Releases 上的 0.2.111 自含式 zip 產物。記憶體是「工作管理員 → 詳細資料」顯示的數字，也就是程序的私人記憶體（Private Memory），原版加總它的所有程序；量法與 macOS 的 `footprint` 接近但不是同一個量。

| 狀況 | 原版（Electron，dev 模式） | AI Room Native 0.2.111 |
| --- | --- | --- |
| 剛啟動、閒置 30 秒 | 296 MB | 145 MB |
| 開過幾個頁面之後 | 未量測（這次量測時機器正被使用者佔用，不便代為操作） | 203 MB（走過全部 12 個頁面） |
| 長時間使用後 | 未量測 | 未量測 |
| 程序數 | 5 個 | 1 個 |
| 程式本體大小 | Electron 執行環境 367 MB＋程式原始碼 4 MB | zip 92 MB；解壓 235 MB（533 個檔案） |
| 閒置時 CPU | 約 0%（15 秒取樣累計 0.1 秒） | 約 0%（累計 0 秒） |

- 閒置記憶體約 2 倍的差距與 macOS 表（2–3 倍）同一量級：Chromium 的多程序架構（主程序、GPU、網路、兩個 utility、renderer）就是這個成本，換到它的主場平台也一樣。
- 原版這次只量到閒置：量「開過頁面之後」需要代為操作它的 UI，當時機器正被使用者佔用（macOS 表的「約 350 MB」是開過頁面之後的數字，可當它會往上走的參考）。
- 兩邊的程式本體都比 macOS 版（16 MB）大：原版帶整套 Chromium＋Node，我們則把 .NET 10 與 Windows App SDK 執行階段整包打進 zip——這是「免安裝、不要求使用者先裝執行階段」的刻意取捨；兩者都遠小於需要另裝執行階段的部署方式的使用者總負擔。
- 成員程式（Claude Code、Codex 等）同樣不算在內。
- 這台機器是桌機（8 核心／95 GB）；記憶體用量主要由框架的組合快取決定，硬體差異影響不大，但不同 Windows 版本與顯示卡驅動可能讓數字略有出入。

## 從原始碼建置

**macOS**：需要 Xcode 與 Swift 工具鏈。

```zsh
swift test                     # 單元測試（在倉庫根目錄執行）
cd macos
./Scripts/package-app.sh       # 產生 dist/AI Room Native.app（會先下載並驗證原版圖片素材）
./Scripts/install-app.sh --open  # 安裝到「應用程式」並開啟（舊版會移到垃圾桶）
./Scripts/make-dmg.sh          # 另外產生可拖曳安裝的 DMG
```

`package-app.sh` 會自動找鑰匙圈裡的 Apple Development 憑證來簽章；找不到時改用臨時簽章，此時每次更新後鑰匙圈都會再問一次是否允許存取。設定 `AIROOM_LIVE_CLI=1` 再跑 `swift test`，會另外測試已登入的官方 CLI（只讀取模型清單，不花額度）。

現行的 **macOS 實機測試**透過 `AIROOM_LIVE_CLI=1` 啟用，涵蓋模型清單與實際流程，部分案例會用已登入的成員帳號送出請求並消耗額度。macOS 的 `AIROOM_LIVE_VTS=1` 會開啟原生 VTube Studio。OBS 本機錄影依舞台文件另行驗收。[指揮室驗證紀錄](docs/COMMAND_ROOM.md) · [舞台設定](docs/LIVE_STAGE.md)

**Windows**：需要 .NET 10 SDK（`winget install Microsoft.DotNet.SDK.10`），不需要 Visual Studio。

```powershell
cd windows
powershell -File Scripts\build.ps1          # 建置＋單元測試
powershell -File Scripts\build.ps1 -Publish # 另外發布 win-x64 自含版到 dist\AIROOM\
```

設定 `AIROOM_LIVE_CLI=1` 再跑 `dotnet test`，同樣會另外測試已登入的官方 CLI。發 release 的步驟（tag 規則、Windows 版為什麼不能標 Latest）見 [docs/RELEASING.md](docs/RELEASING.md)。

目錄結構：

- `Package.swift`：核心和 Mac App 共用的 Swift 套件設定。
- `core/`：不依賴介面的共用核心（流程、提示詞、加密存檔、CLI 執行）和它的測試，說明見 [core/README.md](core/README.md)。
- `macos/`：macOS 原生版。
  - `macos/Sources/AIROOMNative`：SwiftUI 介面與 App 狀態。
- `windows/`：Windows 原生版（WinUI 3 + .NET），說明見 [windows/README.md](windows/README.md)。
  - `windows/AIROOMCore`：與共用核心 `core/Sources/AIROOMCore` 逐檔對譯的核心邏輯（C#），同一套單元測試案例。
  - `windows/AIROOMApp`：WinUI 3 介面與 App 狀態。
- `docs/`：兩個平台共用的文件：和原版的功能對照、送給模型的提示詞、直播舞台設定、發版規則。待處理事項在根目錄的 [TODO.md](TODO.md)。

腳本、簽章與各檔案的用途見 [macos/README.md](macos/README.md)。

## 架構概覽

兩個平台各有自己的 App 與核心。畫面把操作交給 Store 或 ViewModel，核心處理房間流程、模型會話、工作副本與存檔。核心不依賴 UI 框架，CLI、Git 等外部依賴可在測試中換成替身。

| 想找的程式 | macOS | Windows |
| --- | --- | --- |
| App 入口與畫面 | `AIROOMNativeApp` 啟動 SwiftUI／AppKit 介面，`WorkbenchModel` 組裝各功能的 Store，例如 `DeskStore`、`RoundtableStore`、`ProjectFlowStore`、`LiveStore`。[App 原始碼](macos/Sources/AIROOMNative) | `App.xaml`、`MainWindow.xaml` 與各功能頁面，`ViewModels/WorkbenchModel*.cs` 管理 WinUI 3 畫面狀態。[App 原始碼](windows/AIROOMApp) |
| 核心流程與 CLI | `AIROOMCore` 提供房間流程、存檔、`CLIProcessRunner` 與常駐會話 `AgentSession`。圓桌由 `RoundtableEngine`、茶歇室與會議室由 `LoungeRoomEngine`、成員工位由 `DeskEngine`、專案由 `ProjectFlowCoordinator`、直播由 `LiveShowEngine` 執行（OBS 與 VTube Studio 由核心的 `OBSShowDirector` 和 `LiveStageDirector` 控制），成員記憶、排程、茶歇室生圖與舊版專案也各由核心引擎執行，帳號額度、額度等待與存檔讀寫（`ArchiveState`）同樣在核心，透過 `SavedStateHolding` 讀寫存檔；各功能互斥用的忙碌旗標由核心的 `ActivityState` 統一持有；App 的 Store 只負責畫面狀態。[Swift 核心](core/Sources/AIROOMCore) | `AIROOMCore` 提供對應的流程、存檔、`CliProcessRunner` 與直播會話 `LiveAgentSession`。[C# 核心](windows/AIROOMCore) |
| 指揮室 | `CommandRoomStore` 管理畫面狀態與存檔，`CommandRoomEngine` 管理任務與核准，`CommandWorktree` 和 `CommandRoomDelivery` 處理 Git 副本與交回。CLI 執行 `airoom-command` 將 MCP 呼叫轉給 App。[工具程式](macos/Sources/AIROOMCommand) | — |
| 直播舞台 | 內建 TTS、原生 VTube Studio 與 OBS WebSocket。`airoom-body` 提供相容成員的語音和動作工具。[舞台設定](docs/LIVE_STAGE.md) | Windows TTS、Steam 版 VTube Studio，另有 `airoom-body.exe` 提供直播工具。[Windows 舞台差異](windows/README.md#和-macos-版的差別) |
| 測試 | `AIROOMCoreTests` 驗證核心與舊存檔相容性，`AIROOMNativeTests` 驗證各功能的 Store、相依注入與架構限制。[核心測試](core/Tests) · [App 測試](macos/Tests) | `AIROOMCore.Tests` 驗證核心流程與平台整合介面。[測試專案](windows/AIROOMCore.Tests) |

目前指揮室、DeepSeek Harness、App 內的 OBS 控制由 macOS 提供。Windows 仍可使用四個原有房間及 VTube Studio 舞台。[Windows 使用說明](windows/README.md)

### 驗證入口

從 repo 根目錄可執行下列測試。日常跑預設測試即可，實機案例採另外啟用。

macOS

```zsh
swift test
```

Windows

```powershell
dotnet test windows/AIROOMCore.Tests/AIROOMCore.Tests.csproj
```

## 隱私與安全

- AIROOM 不讀取、也不保存任何官方 CLI 的登入憑證；登入一律在終端機使用官方流程。
- 對話、人物卡與設定只存在本機：macOS 在 `~/Library/Application Support/AIROOMNative`（鑰匙圈金鑰加密）、Windows 在 `%APPDATA%\AIROOMNative`（DPAPI 金鑰加密）。兩平台都不會把你的資料送去任何第三方。
- 你傳給成員的內容會送到對應的服務商（Anthropic、OpenAI、Z.AI）。茶歇室與專案中已完成的發言，會作為共同上下文送給其他成員所屬的服務商。
- 更新提醒每天最多向 GitHub 讀取一次公開的版本清單（macOS 挑 `macos-v…`／Windows 挑 `windows-v…`），不傳送你的任何資料，也不會自動下載或安裝；可在「設定 → 工作台」關閉。
- 修改檔案的工作在副本進行，由你確認後才寫回；副本是檢查機制，不是作業系統沙箱，CLI 仍以你的使用者權限執行。ZCode 寫入任務另有 build 模式與寫入放行清單。詳見 [macos/SECURITY.md](macos/SECURITY.md)（兩平台設計相同）。

## 素材與授權

- **圖片素材**：都沿用原版 AIROOM，本專案沒有修改這些圖片，只用於免費、非商業的用途。各部分的授權依據如下：
  - **人物立繪**（Claudia、GPTia、Gemini、Kimi、GLM 等）：作者 ZipZipPipe，出自 Pixiv 作品〈[AI娘化](https://www.pixiv.net/artworks/148186519)〉。作者在說明中寫明可供所有人取用，但**需要標註作者、不可商用**。
  - **鯨魚娘**（DS，`ds.webp`）：ZipZipPipe 以 上善无形 的原創角色「鯨魚娘」所做的二次創作，依 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hant)（姓名標示－非商業性－相同方式分享）授權。出處：ZipZipPipe 在 Bilibili 的[素材來源與使用聲明](https://t.bilibili.com/1231980045693616162)，以及上面的 Pixiv 作品說明。
  - **茶歇室背景**（早、午、晚、夜四張）與**程式圖示**：取自原版 AIROOM，作者與授權**尚待確認**，以上兩個出處都沒有提到它們。
  - **人像遮罩**（`*-mask.png`）：本專案從上述立繪產生的去背遮罩，只用來顯示卡片上的人像，沿用原立繪的條件（標註作者、不可商用；DS 的遮罩依 CC BY-NC-SA 4.0）。
  - 任何人使用或再散布這些圖片，都必須標示作者，而且不得用於商業用途。
  - 以上條件只適用於圖片，不適用於本專案的程式碼。
- **程式碼**：本專案的 Swift／C# 程式碼是獨立重寫的，沒有使用原版的程式碼，依 [PolyForm Noncommercial License 1.0.0](LICENSE.md) 授權（[官方說明](https://polyformproject.org/licenses/noncommercial/1.0.0)）。
  - 可以自由閱讀、使用、修改和再散布，只限非商業用途；個人學習、研究、興趣專案，以及學校、公益與政府機構的使用都算在內。
  - 再散布時要附上授權條款（或它的網址），以及 `LICENSE.md` 開頭的 `Required Notice:` 那一行。
  - 想用於商業用途，請另外聯絡作者。
  - 這是「原始碼公開、限非商業使用」的授權，不屬於 OSI 定義的開源授權。
  - 這份授權只涵蓋程式碼，不涵蓋上面的圖片素材。
  - 原版 [tonyAmadeus/offAice](https://github.com/tonyAmadeus/offAice) 沒有指定授權條款，本專案的授權與原版無關。

## 致謝

感謝 [@tonyAmadeus](https://github.com/tonyAmadeus) 設計並公開 AIROOM，也感謝 ZipZipPipe 繪製人物立繪，以及 上善无形 創作鯨魚娘原角色。本專案的產品構想、工作流程與介面設計都來自原版，這裡只是用 macOS／Windows 原生技術把它重新實作。
