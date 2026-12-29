# AI Room Native · 我們的 AI 工作室（原生版）

> **原出處：[tonyAmadeus/offAice](https://github.com/tonyAmadeus/offAice)（AIROOM · 我们的 AI 工作室）**
>
> 本專案是 AIROOM 的原生重新實作。功能設計、四個房間的工作方式、介面風格、人物與工作流程都來自原版，感謝原作者 [@tonyAmadeus](https://github.com/tonyAmadeus)。程式全部重新撰寫，沒有使用原版的 TypeScript／Electron 程式碼，以 [PolyForm Noncommercial 1.0.0](LICENSE.md) 公開，限非商業使用。圖片素材沿用原版，人物立繪由 ZipZipPipe 繪製，需標註作者、不可商用。詳見[素材與授權](#素材與授權)。

把 Claude、Codex 和其他 AI 請進同一個視窗，給每位成員名字、頭像和個性，讓它們像同事一樣單獨幫你做事、一起開會、各寫一稿互相比較、分工完成專案，最後由你驗收。

每位成員背後都是官方程式，用你自己的帳號登入。AI Room 負責組織它們，並把說了什麼、做了什麼、改了哪些檔案攤在你面前。介面有繁體中文和英文。

[下載](#下載) · [準備成員程式](#準備成員程式) · [能做什麼](#能做什麼) · [資料與隱私](#資料與隱私) · [從原始碼建置](#從原始碼建置) · [專案結構](#專案結構)

## 下載

| 平台 | 下載 | 需求 |
| --- | --- | --- |
| macOS | [最新版](https://github.com/GangeWang/AI-Room-Native/releases/latest)的 `.dmg` | Apple Silicon（M 系列）、macOS 14 以上 |
| Windows | [0.3.0](https://github.com/GangeWang/AI-Room-Native/releases/tag/windows-v0.3.0) 的 `.zip`（舊版，[現況](#windows-版的現況)） | x64、Windows 10 組建 19041 以上 |

**macOS**：打開 DMG，把 AI Room Native 拖到「應用程式」。App 有簽章，沒有經過 Apple 公證，第一次開啟會被擋下，請到「系統設定 → 隱私權與安全性」按「強制打開」。

**Windows**：解壓後執行 `publish` 資料夾裡的 `AIROOM.exe`，不用安裝，也不需要另外裝 .NET。程式沒有簽署，SmartScreen 可能會提示，按「更多資訊 → 仍要執行」。

有新版時 App 會提醒，不會自動下載或安裝。更新時用新版取代舊的程式，資料存在別處，會保留。兩個平台各自發版，標籤是 `macos-v…` 和 `windows-v…`。

### Windows 版的現況

Windows 正在換成和 Mac 相同的核心。換好的新版已經在 `main`，**還沒有發行**，想先試的人可以[自己建置](#windows)。

Releases 上的 Windows 0.3.0 是換核之前的版本，已停止維護，沒有指揮室，也不支援 DeepSeek Harness。下面的功能說明以 Mac 版和 Windows 新版為準。

## 準備成員程式

至少準備一個。AI Room 會自己找已安裝的程式，也可以在設定裡指定路徑。

| 程式 | 怎麼準備 | 限制 |
| --- | --- | --- |
| Claude Code | 安裝 Claude App 並開過一次「Code」分頁，或另外安裝 `claude` | |
| Codex | 安裝 ChatGPT App，或另外安裝 `codex` | |
| Antigravity | 另外安裝 `agy`（[官方說明](https://antigravity.google/docs/getting-started?tab=cli)），和 Antigravity App 共用登入 | |
| DeepSeek Harness | 安裝 DeepSeek Harness，在它的設定裡存好 API 金鑰 | 只收文字，不收圖片和 PDF。Windows 不會找 App 附帶的 `dsh`，要放在 PATH 或指定路徑 |
| ZCode（GLM） | **目前暫停接入** | ZCode 4 改了登入資料的格式，AI Room 讀不到。ZCode 的 Start 方案也只能在官方 App 裡使用（[#223](https://github.com/GangeWang/AI-Room-Native/issues/223)） |

有些工作只有特定程式做得到：指揮官、直播時自己操控聲音和動作的成員，必須用 Claude Code 或 Codex。茶歇室的畫圖只有 Codex 能做。

## 能做什麼

| 房間 | 適合的事 | 怎麼進行 |
| --- | --- | --- |
| 成員工位 | 一對一問答、起草、整理資料、小任務 | 多個話題、草稿、附件，每個話題可以選模型。個人資料夾直接修改，其他資料夾在副本修改，由你套用或撤銷 |
| 茶歇室 | 閒聊、開會、請 Codex 畫圖 | 成員依內容接話、@ 點名、舉手、整理會議紀要 |
| 圓桌 | 評審、比稿、方案比較 | 各自獨立準備 → 公開 → 互評 → 問題清單 → 審議 → 由你採用並確認結論，可以帶回專案 |
| 專案 | 範圍明確、要驗收的多任務工作 | 討論 → 選負責人 → 方案 → 執行與複核 → 驗收後寫回。複核分深入、標準、快速三種，意見不合時由你裁定 |
| 指揮室 | 需要邊做邊調整的 Git 工作 | 把目標和預算交給指揮官，由它派工、追問、收回結果。成員在專案裡的獨立副本改檔，推送和開 PR 都要你核准 |
| 直播間（實驗中） | 讓成員開台、聊天給觀眾看 | 念出發言並驅動 Live2D 形象，可以插話、加入觀眾留言，也能控制 OBS 錄影和推流 |

[指揮室的流程與限制](docs/COMMAND_ROOM.md) · [直播舞台的設定](docs/LIVE_STAGE.md) · [和原版的逐項對照](docs/FEATURE_PARITY.md)

其他功能：

- **人物卡**：名字、稱呼、代表色、立繪與頭像、預設模型、長期記憶、作息與成員關係。有 Claudia、GPTia、DS、Gemini、Kimi、GLM 六種形象可以選，好幾位成員可以共用同一個程式。
- **待你處理**：成員的問題、要你決定的事和待驗收的成果集中在一處。
- **排程與自動對話**：每天、一次或固定間隔的提醒與成員發言，還有每日開場和低頻閒聊，可以全部暫停。
- **用量與額度**：向官方程式查詢 5 小時與每週剩餘額度，並統計 AI Room 自己的呼叫次數。
- **備份與搬家**：備份可以先預覽再還原。換電腦時用密碼匯出成一個加密檔，Mac 和 Windows 之間也能搬。

## 資料與隱私

- **存在哪裡**：對話、人物卡和設定只存在你的電腦，以 AES-256-GCM 加密。

  | 版本 | 位置 | 金鑰 |
  | --- | --- | --- |
  | macOS | `~/Library/Application Support/AIROOMNative` | 登入鑰匙圈 |
  | Windows 新版 | `%LOCALAPPDATA%\AI Room` | DPAPI 保護的本機金鑰 |
  | Windows 0.3.0 | `%APPDATA%\AIROOMNative` | DPAPI 保護的本機金鑰 |

- **備份綁定這台電腦**，不能直接拿到另一台還原。換電腦請用密碼匯出，登入憑證不會包含在內，要重新登入。
- **會送出去的內容**：你傳給成員的內容會送到那位成員的服務商（Anthropic、OpenAI、Google、DeepSeek 或 Z.AI）。同一個房間裡已完成的發言會當成共同上下文，送給其他成員的服務商。
- **更新檢查**每天最多向 GitHub 讀一次公開的版本清單，不傳送你的資料，可以在設定關閉。
- **登入**都用官方程式自己的流程，AI Room 不保存登入憑證。ZCode 是例外：它要求由 AI Room 轉交登入權杖，所以執行時會在記憶體解開 ZCode 存在本機的權杖，只交給 ZCode 自己的程序。
- **副本不是沙箱**：除了成員的個人資料夾，改檔都在副本進行，由你確認後才寫回。成員程式仍以你的使用者權限執行，可能讀到副本以外的檔案，也能連網。副本本身沒有加密。

完整的安全邊界與已知風險見 [SECURITY.md](macos/SECURITY.md)。

## 從原始碼建置

所有 `swift` 指令都在倉庫根目錄執行。預設的測試使用替身，不會呼叫真正的 AI，也不花額度。

### macOS

需要 Apple Silicon Mac 和 Xcode 26 以上。

```zsh
swift test                         # 測試核心和 Mac App
cd macos
./Scripts/package-app.sh           # 產生 dist/AI Room Native.app
./Scripts/install-app.sh --open    # 安裝並開啟，舊版會移到垃圾桶
./Scripts/make-dmg.sh              # 產生可拖曳安裝的 DMG
```

簽章方式和各腳本的用途見 [macos/README.md](macos/README.md)。

### Windows

需要 Swift 6.4.4、.NET SDK 10、Visual Studio 2022 的 C++ x64 建置工具、Windows SDK 和 PowerShell 7.5 以上。

- [建置新版的 ZIP](windows/README.md#使用共用-swift-核心的-windows-x64-候選版)
- [執行完整測試](windows/Scripts/windows-tests.md)
- [從 0.3.0 切換和退回](windows/Scripts/Packaging/Cutover.zh-Hant.md)

直接開啟建好的 `AIROOM.exe` 會使用目前帳號的資料。只想試用請照[隔離驗收](windows/Scripts/Packaging/README.md)的步驟。

### Linux

沒有 Linux 版 App。共用核心可以在 Linux 建置和測試：

```sh
swift build --target AIROOMCore
swift test
```

### 會用到真實帳號的測試

這些測試預設不執行：

- `AIROOM_LIVE_CLI=1 swift test` 會用已登入的成員程式實際送出請求，會消耗額度。
- `AIROOM_LIVE_VTS=1 swift test` 會在 Mac 上開啟 VTube Studio。

不要執行 `windows/AIROOMCore.Tests` 和 `windows/Scripts/build.ps1`，除非你清楚後果。它們屬於舊的 Windows 版，就算沒有設定上面的變數，也可能讀取 ZCode 的登入資料並送出請求。

## 專案結構

房間流程、提示詞、存檔、執行成員程式和直播控制都在共用核心，兩個平台只各自負責畫面和系統整合。核心不依賴任何 UI 框架，成員程式、Git 等外部依賴在測試中可以換成替身。

```mermaid
flowchart LR
    mac["Mac App<br>SwiftUI"] --> core["共用核心<br>core/（Swift）"]
    win["Windows App<br>WinUI 3"] -- 標準輸入輸出 --> host["airoom-host<br>cli/"] --> core
    core --> out["官方成員程式<br>Git、OBS、VTube Studio"]
```

| 資料夾 | 內容 |
| --- | --- |
| [`core/`](core/README.md) | 共用核心和它的測試，在 macOS、Linux、Windows 都能建置 |
| [`macos/`](macos/README.md) | Mac App（SwiftUI／AppKit）、鑰匙圈、PDF、語音，以及打包腳本 |
| `cli/` | 把核心包成獨立程式 `airoom-host`，給 Windows 介面使用 |
| [`windows/AIROOMDesktop`](windows/AIROOMDesktop/README.md) | Windows 新版介面（WinUI 3、.NET 10） |
| `windows/Sources` | Windows 的存檔保護、語音、PDF、舞台和指揮室工具 |
| `windows/AIROOMApp`、`windows/AIROOMCore` | 換核前的舊版，停止維護，只留作切換和退回時核對 |
| [`docs/`](docs) | 設計、設定和驗收紀錄 |

開發相關的文件：

- [AGENTS.md](AGENTS.md)：程式碼規則、PR 流程和 CI 的使用方式。
- [TODO.md](TODO.md)：待辦、已知問題和認領規則。
- [docs/PROMPTS.md](docs/PROMPTS.md)：送給模型的所有提示詞。
- [docs/RELEASING.md](docs/RELEASING.md)：版號和發版步驟。

## 和原版的差別

- **原生介面**：不使用 Electron 或 Node.js。2026 年 11 月用 0.2.x 實測，剛啟動時的記憶體大約是原版的一半，[詳細數字](docs/RESOURCE_USAGE.md)。
- **支援的程式不同**：原版另外支援的 Qwen、Kimi 等執行端還沒有接上。Kimi 目前只有形象，由其他程式代跑。
- **新增**：指揮室、直播間，以及用密碼匯出搬到另一台電腦。

## 素材與授權

- **圖片素材**：都沿用原版 AIROOM，本專案沒有修改這些圖片，只用於免費、非商業的用途。各部分的授權依據如下：
  - **人物立繪**（Claudia、GPTia、Gemini、Kimi、GLM 等）：作者 ZipZipPipe，出自 Pixiv 作品〈[AI娘化](https://www.pixiv.net/artworks/148186519)〉。作者在說明中寫明可供所有人取用，但**需要標註作者、不可商用**。
  - **鯨魚娘**（DS，`ds.webp`）：ZipZipPipe 以 上善无形 的原創角色「鯨魚娘」所做的二次創作，依 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hant)（姓名標示－非商業性－相同方式分享）授權。出處：ZipZipPipe 在 Bilibili 的[素材來源與使用聲明](https://t.bilibili.com/1231980045693616162)，以及上面的 Pixiv 作品說明。
  - **茶歇室背景**（早、午、晚、夜四張）與**程式圖示**：取自原版 AIROOM，作者與授權**尚待確認**，以上兩個出處都沒有提到它們。
  - **人像遮罩**（`*-mask.png`）：本專案從上述立繪產生的去背遮罩，只用來顯示卡片上的人像，沿用原立繪的條件（標註作者、不可商用；DS 的遮罩依 CC BY-NC-SA 4.0）。
  - 任何人使用或再散布這些圖片，都必須標示作者，而且不得用於商業用途。
  - 以上條件只適用於圖片，不適用於本專案的程式碼。
- **程式碼**：本專案的程式碼是獨立重寫的，沒有使用原版的程式碼，依 [PolyForm Noncommercial License 1.0.0](LICENSE.md) 授權（[官方說明](https://polyformproject.org/licenses/noncommercial/1.0.0)）。
  - 可以自由閱讀、使用、修改和再散布，只限非商業用途；個人學習、研究、興趣專案，以及學校、公益與政府機構的使用都算在內。
  - 再散布時要附上授權條款（或它的網址），以及 `LICENSE.md` 開頭的 `Required Notice:` 那一行。
  - 想用於商業用途，請另外聯絡作者。
  - 這是「原始碼公開、限非商業使用」的授權，不屬於 OSI 定義的開源授權。
  - 這份授權只涵蓋程式碼，不涵蓋上面的圖片素材。
  - 原版 [tonyAmadeus/offAice](https://github.com/tonyAmadeus/offAice) 沒有指定授權條款，本專案的授權與原版無關。

## 致謝

感謝 [@tonyAmadeus](https://github.com/tonyAmadeus) 設計並公開 AIROOM，也感謝 ZipZipPipe 繪製人物立繪，以及 上善无形 創作鯨魚娘原角色。本專案的產品構想、工作流程與介面設計都來自原版。
