# AI Room Native — 開發說明

這裡是 AI Room Native 的 Swift 套件。產品介紹、下載與原出處見[根目錄的 README](../README.md)；和原版 [tonyAmadeus/offAice](https://github.com/tonyAmadeus/offAice) 的逐項對照見 [docs/FEATURE_PARITY.md](../docs/FEATURE_PARITY.md)。

- 純 SwiftUI／AppKit + Foundation：沒有 Electron、WebView 或 Node.js，也沒有第三方 Swift 套件。
- 只支援 Apple Silicon（arm64）、macOS 14 以上。
- 介面可在「設定 → 介面語言」切換繁體中文和英文。

## 建置與安裝

需要 Apple Silicon Mac、Xcode 與 Swift 工具鏈。

```zsh
cd macos
swift test                        # 單元測試（不呼叫真正的 AI，不花額度）
./Scripts/package-app.sh          # 建置 dist/AI Room Native.app
./Scripts/install-app.sh --open   # 安裝到 /Applications 並開啟
./Scripts/make-dmg.sh             # 產生 dist/AI-Room-Native-<版本>.dmg
./Scripts/audit-arm64.sh          # 確認 App 只含 arm64
```

| 腳本 | 作用 |
| --- | --- |
| `package-app.sh` | 下載並驗證原版圖片素材、以 release 模式建置、組出 `.app`、簽章。版本號讀 repo 根目錄的 `VERSION`（Mac 和 Windows 共用，格式錯誤會擋下打包），build 號是 commit 數。 |
| `fetch-original-assets.sh` | 從原版鎖定的 commit 下載立繪、背景與圖示，並比對 Git blob hash；已存在且正確的檔案不會重新下載。 |
| `install-app.sh` | 安裝到 /Applications；舊版移到垃圾桶（可還原），不碰使用者資料與鑰匙圈金鑰。 |
| `make-dmg.sh` | 把 `.app` 包成可拖曳安裝的 DMG，用同一個身分簽章，但不經公證。 |
| `audit-arm64.sh` | 用 `lipo` 確認執行檔只有 arm64。 |

**簽章**：`package-app.sh` 依序找鑰匙圈裡的「Apple Development」憑證、名為「AIROOM Local Signing」的自簽憑證，都沒有才改用臨時（ad hoc）簽章。也可以用 `AIROOM_SIGN_IDENTITY` 指定。臨時簽章每次建置的身分都不同，鑰匙圈會在每次更新後再問一次是否允許存取加密金鑰；用固定憑證就不會。

**真機 CLI 測試**：`AIROOM_LIVE_CLI=1 swift test` 會另外測試這台 Mac 上已登入的 Claude Code 和 Codex（只讀模型清單，不送出對話）。

## 從其他 Swift 套件使用畫面文字

外部程式原先若只用 `import AIROOMCore` 取得 `LocalizedUI`，升級時也要加入 `AIROOMPresentation` 產品並匯入同名模組。只用 Core 的呼叫端不必加上畫面模組。以下範例假設 `Consumer` 與 `AIROOMNative` 是相鄰資料夾。先建立 `Consumer/Package.swift`。

```swift
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Consumer",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../AIROOMNative/macos")],
    targets: [
        .executableTarget(name: "Consumer", dependencies: [
            .product(name: "AIROOMCore", package: "macos"),
            .product(name: "AIROOMPresentation", package: "macos")
        ])
    ]
)
```

接著在 `Consumer/Sources/Consumer/main.swift` 加入下列程式，從 `Consumer` 目錄執行 `swift run Consumer`。

```swift
import AIROOMCore
import AIROOMPresentation

print(LocalizedUI.text("茶歇室", language: .english))  // Lounge
print(LocalizedUI.text("你", language: .english))      // You
```

Core 用 `InterfaceLanguage.archiveText(for:)` 提供既有紀錄的雙語用語。找不到對應值時回傳 `nil`，由呈現端保留原字串。這個查詢不更動存檔。若未來把呈現端搬到獨立套件，也能經由同一個公開入口取得這些用語。

在 `macos` 目錄執行 `bash Scripts/test-swiftpm-consumers.sh` 或 `bash Scripts/test-swiftpm-consumers.sh release`。測試以獨立的外部程式驗證已匯出的產品，也把呈現端原始碼複製到消費端的獨立目標，確認只使用 Core 的公開介面就能取得一致的結果。

## 升級 AIROOMCore 的呼叫端

[#428](https://github.com/GangeWang/AI-Room-Native/pull/428) 改了四處公開介面。目前確認下列寫法升級後要改寫才能編譯，存檔格式沒有改。

| 原本的寫法 | 改成 | 不再提供的能力 |
| --- | --- | --- |
| `WorkstationServices(runner: r, stage: …, broadcast: …)`<br>`WorkstationHost(store: s, services: services)` | `WorkstationServices(stage: …, broadcast: …)`<br>`WorkstationHost(store: s, runner: r, services: services)` | 不能再從 `WorkstationServices` 讀取或替換 `runner`，請由宿主自己保留。全部房間只用交給 `WorkstationHost` 的那一個。 |
| `runner.setDefaults(id, executor: .codex, …)` | `runner.setDefaults(id, executorName: Executor.codex.rawValue, …)` | 自行實作 `CLIRunning` 的型別要實作 `executorName:` 版。它收到存檔裡的原名，認不得時可自行轉成 `.unavailable`。直接使用 `CLIProcessRunner` 的呼叫端仍可用 `executor:`。 |
| `QuotaWire(agent: .codex)` 與 `receive(_:)` | `AccountQuotaReader().query(agent:settings:timeout:)` | 不再公開官方 CLI 額度查詢的封包與交握。已經拿到額度內容的呼叫端仍可用 `QuotaProjection.codex(_:)`、`QuotaProjection.claude(_:)` 轉成額度視窗。 |
| `LiveStageSetup(…, stage: { .init(…) }, obs: .init(…))` | `LiveStageSetup(…, stage: { LiveStageDirector(…) }, obs: OBSShowDirector(…))` | 這兩個參數改收協定，不能再省略型別名。傳入現成的物件、閉包，或把 `LiveStageSetup.init` 當成函式使用，都不用改。 |

`test-swiftpm-consumers.sh` 會用新的寫法，從套件外組裝並載入一個工作站。

[#429](https://github.com/GangeWang/AI-Room-Native/pull/429) 的公開介面變動如下，存檔格式同樣沒有改。

- **要改才能編譯**：`LiveReport` 多了 `agentExited(name:reason:)` 和 `nobodyCanSpeak(name:reason:)`，`LiveBodyNote` 多了 `turnFailed(reason:)`。用 `switch` 逐一列出所有分支、又沒有 `default` 的呼叫端要補上。
- **不改也能編譯**：`LiveAgentSession` 多了 `exitReason`，預設是 `nil`。沒有實作時，程式自己結束仍會報成沒有在時間內說完。要分辨兩者，請在喚醒等待中的回合之前記下原因，由 `stop()` 結束的不用填。
- **呼叫時機改變**：`LiveShowServices.makeSession` 會先替每位主持人各呼叫一次，再逐一呼叫 `start()`。請在 `start()` 才啟動程式，並允許沒有啟動過的工作階段收到 `stop()`。
- **自行組裝 `LiveShowServices` 時**：額度仍由 `quotaExhausted` 依成員回答。直播中若允許成員換程式，請回答他本場工作階段使用的程式，而不是剛換上的那個。使用 `WorkstationHost` 的宿主不用處理。

## 在 Mac、Linux 與 Windows 驗證共用加密運算

在 `macos` 目錄下，三個平台的原生 Swift 工具鏈都可執行下列命令。

```sh
swift test --package-path Packages/AIROOMCrypto
swift build --target AIROOMCrypto
```

`Packages/AIROOMCrypto` 獨立測試整份與串流 SHA-256、分離式 AES-GCM 密文和驗證標記。Mac 使用系統 CryptoKit。Linux 和 Windows 由 SwiftPM 取用 Apple Swift Crypto 3.15.1，首次解析需要網路，無需 Apple SDK 或登入模型帳號。請保留 `macos/Packages` 與 `macos/Package.swift` 的相對位置。既有呼叫端仍可從 AIROOMCore 使用 `ContentHash`、`SHA256Hashing` 與 `SHA256Stream`。

完整核心另以 `swift build --target AIROOMCore` 檢查。非 Mac 平台仍須處理檔案與媒體相依。上述測試不啟動 ZCode，亦不會替換 Windows 應用程式現用的 .NET 核心。

## 三平台檔案操作

從 `macos` 目錄用各平台的原生 Swift 執行下列命令，無需登入或開啟正式存檔。

```sh
swift test --package-path Packages/AIROOMFiles
swift build --target AIROOMFiles
```

請將 `Packages/AIROOMFiles` 和 `Packages/AIROOMCrypto` 隨主套件一起保留。原有宿主仍可透過 `AIROOMCore.ScopedFileAccess` 注入選檔服務。預設在 Mac 取得 URL 授權後，依序於讀取成功或拋錯時釋放。未取得額外授權的普通 URL、Linux 與 Windows 使用行程原有的檔案權限，實際讀取失敗會回報錯誤。

`AIROOMFiles` 也提供使用者資料目錄查詢與同磁碟區的檔案替換。呼叫端應先在目的檔所在磁碟區備妥內容及權限。Core 負責在主檔替換前安裝附件，失敗時只回收本次交易的連結。獨立套件測試不代表整個 Core 或 Windows App 已完成換核。

## 程式結構

在 `macos` 目錄執行 `swift test --filter DeskReplayTests` 可重播 Mac 工位與還原基準，會跑到兩個宿主：`AIROOMNativeTests` 走 Mac 的 `MacReplayHost`，`AIROOMCoreTests` 走 Core 的 `CoreReplayHost`。Linux 的整套 `swift test` 沒有 App 目標，只跑後者。再執行 `bash Scripts/test-headless.sh`，就能在只含 Core 和測試替身的獨立套件中對照同一份資料，並檢查測試執行檔沒有直接連結 UI 框架。兩者都不需登入模型帳號。詳見[檢查點、反向驗證與操作盤點](../docs/verification/DeskReplay.md)。

沒有視窗的呼叫端從 [`WorkstationHost`](Sources/AIROOMCore/WorkstationHost.swift) 進入：它組好存檔、工作狀態和每個房間，自己跑啟動序列、還原和全部中止；存檔和執行器直接交給它，其餘外部服務（舞台和 OBS、時鐘、家目錄、環境變數）由 `WorkstationServices` 注入。`swift test --filter WorkstationHostTests` 只用公開介面從啟動跑到結束，三個平台都會跑。只需要工位的呼叫端可以繼續用範圍較小的 `HeadlessDeskHost`。詳見 [WorkstationHost.md](../docs/verification/WorkstationHost.md)。

桌面 App 和需要實際建立 `CLIProcessRunner()`、`CodexAppServerRunner()` 的測試，在 `import AIROOMCore` 之外也要 `import AIROOMApplePDF`，並在 SwiftPM 目標加入同名依賴。這個模組負責注入 Apple 的 PDF 繪製器。兩個命令列工具只依賴核心。建置後可用 `otool -L .build/debug/airoom-body .build/debug/airoom-command` 確認兩者都沒有連結 PDFKit。

在 Mac 使用 `LocalStateStore()`、`KeychainStateProtector` 或密碼匯出的預設方法，請在 SwiftPM 加入 `AIROOMAppleStorage` 產品，並同時 `import AIROOMCore` 和 `import AIROOMAppleStorage`。舊的 `LocalStateStore(root:protector:)` 也由 Apple 模組組裝，自訂本機保護服務時仍使用 Mac 密碼加密。這項依賴從 Apple 模組指向 Core，兩個命令列工具都不需要引入它。

只依賴 Core 的宿主使用 `LocalStateStore(root:protector:exportCrypto:)`。本機保護服務必須可用。沒有密碼匯入匯出功能時可以明確傳入 `exportCrypto: nil`，這時要求開啟或建立可攜檔會得到 `cryptoUnavailable`。使用 `PortableExportCodec` 時以 `using:` 傳入同一服務。舊版明文存檔仍可遷移，新寫入一律經過本機保護服務。

SwiftPM 只在 macOS 加入 `AIROOMApplePDF`。需要驗證實際繪圖和正式執行器組裝的案例留在 Mac。共用測試透過 `CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())` 建立不該繪製 PDF 的執行器，一旦誤用繪製器就會失敗。工位、圓桌和 ZCode 離線測試從 `Tests/AIROOMCoreTests/Fixtures` 讀取合成附件。若要重新產生兩份 PDF 與圖表，請在 Mac 的專案根目錄執行 `swift docs/verification/MakeAttachmentFixtures.swift`。此指令會覆寫這三份測資，PDF 的建立時間和加密資料可能不同。

[Linux Core 檢查](../.github/workflows/core-linux.yml) 會核對套件目標與共用測試的匯入。獨立編譯 `swift build --target AIROOMCore` 在規劃 17 前僅記錄平台相依的阻擋原因。判讀結果時請分開看這兩個步驟。

```text
macos/
├── Package.swift
├── Scripts/                  # 建置、安裝、DMG、素材下載
├── Sources/AIROOMCore/       # 核心邏輯及平台服務介面，現有實作仍需部分 Apple 框架
├── Sources/AIROOMPresentation/ # 畫面字典、專案階段和變更標籤
├── Sources/AIROOMApplePDF/   # 用 PDFKit 繪製頁面，替桌面 App 組裝執行器
├── Sources/AIROOMNative/     # SwiftUI 介面與 App 狀態（WorkbenchModel）
│   └── Resources/            # 原版圖片素材與 ARTWORK_NOTICE.txt
└── Tests/AIROOMCoreTests/
```

`AIROOMCore` 的主要檔案：

| 檔案 | 內容 |
| --- | --- |
| `CLIProcessRunner.swift`、`CodexAppServer.swift`、`CLIEvents.swift` | 執行 Claude Code（stream-json、`--resume` 延續對話）與 Codex App Server（JSON-RPC、`thread/resume`） |
| `DesktopApps.swift` | 找 Claude Desktop 和 ChatGPT App 附帶的 CLI，找不到才找 PATH |
| `DeepSeekHarness.swift` | DeepSeek Harness：用 `dsh --profile headless --json` 執行，啟動時的設定覆蓋、模型、沙箱模式 |
| `Antigravity.swift` | Antigravity CLI：用 `agy` 的 stream-json 執行，權限模式、模型清單、登入判斷、續聊檢查 |
| `ZCode.swift`、`ZCodeAppServer.swift` | ZCode（GLM）：讀桌面版的登入與方案設定、驅動 `zcode.cjs app-server`、權限模式、回合完成判斷 |
| `MemberDesk.swift`、`DeskWorkspace.swift`、`WorkspaceStaging.swift` | 成員工位、話題、工作資料夾、副本與寫回 |
| `Lounge.swift` | 茶歇室接話、點名、舉手、會議與直播 |
| `Roundtable.swift` | 圓桌：各自準備、互評、問題清單、審議、結論 |
| `ProjectFlow.swift`、`ProjectFlowExtras.swift` | 專案會議室：方案、分輪執行、複核、異議裁定、額度等待、驗收 |
| `Collaboration.swift`、`MemberLife.swift`、`PortraitFraming.swift` | 人物卡、長期記憶、作息、立繪與頭像取景 |
| `Models.swift`（`MemberID`、`Executor`）、`TeamRoster.swift`、`MemberTemplates.swift` | 成員與執行端分開：新增、刪除、換程式，以及形象模板 |
| `Workstation.swift`、`WorkflowFeatures.swift` | 待你處理、排程 |
| `WorkstationHost.swift`、`WorkstationServices.swift` | 完整工作站的入口：組裝各房間、啟動序列、還原、全部中止；外部服務和回報的型別 |
| `AccountQuota.swift` | 向官方 CLI 查詢 5 小時與每週額度 |
| `LocalState.swift`、`StateProtector.swift`、`AIROOMAppleStorage/` | 加密存檔、備份與還原 |
| `PrivacyGuard.swift` | 子程序環境變數白名單、副本中的機密檔案過濾、輸出遮蔽 |
| `LiveStage.swift`、`VTubeStudio.swift` | 直播舞台：情緒標籤、TTS 事件、VTube Studio API（見 [docs/LIVE_STAGE.md](../docs/LIVE_STAGE.md)） |

送給模型的所有提示詞（用範例資料實際產生）見 [docs/PROMPTS.md](../docs/PROMPTS.md)。

## 資料

- 存放位置：`~/Library/Application Support/AIROOMNative`。
- 加密方式：對話與設定存在 `state.aesgcm`，以 AES-256-GCM 加密；金鑰是隨機產生的 256-bit，存在登入鑰匙圈。
- 金鑰取不到時：程式停止儲存，不會退回明文。
- 備份：綁定這台 Mac，不能直接拿到另一台還原。
- 不保存官方 CLI 的帳號憑證；登入一律交給官方 CLI 自己處理。

安全邊界與已知風險見 [SECURITY.md](SECURITY.md)。重點是：工作副本只是讓你檢查改動的機制，不是作業系統沙箱；CLI 仍以你的使用者權限執行，也能連網。

## 圖片素材

`Sources/AIROOMNative/Resources/` 裡的立繪、背景與圖示來自原版 AIROOM。人物立繪由 ZipZipPipe 繪製，需標註作者、不可商用；鯨魚娘（DS）另依 CC BY-NC-SA 4.0；背景與圖示的授權尚待確認。各部分的出處見[根目錄 README 的〈素材與授權〉](../README.md#素材與授權)與 [ARTWORK_NOTICE.txt](Sources/AIROOMNative/Resources/ARTWORK_NOTICE.txt)。這些條件只適用於圖片，不適用於程式碼。
