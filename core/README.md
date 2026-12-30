# 共用核心

這裡是各平台共用的核心：房間流程、提示詞、加密存檔、CLI 執行、直播與舞台控制的規則。它不匯入任何 UI 框架，在 Mac、Linux 和 Windows 都能建置和測試。

| 資料夾 | 內容 |
| --- | --- |
| `Sources/AIROOMCore` | 核心本體 |
| `Sources/AIROOMProcesses`、`AIROOMGit`、`AIROOMTransport`、`AIROOMCommandWire` | 啟動程式、Git、本機連線和指揮室工具的通訊 |
| `Sources/AIROOMStage`、`AIROOMIdentity` | 舞台控制的共用型別、成員識別 |
| `Sources/AIROOMPresentation` | 中英文畫面字典。只用核心的公開介面，其他套件也能使用 |
| `Sources/AIROOMWording` | 把核心的回報、錯誤、待辦和狀態寫成中英文句子。會用到核心內部的型別，只給這個套件裡的宿主使用 |
| `Packages/` | 雜湊與解密（AIROOMCrypto）、檔案操作（AIROOMFiles） |
| `Tests/`、`Scripts/` | 核心測試、共用測資和獨立套件的檢查 |

只屬於某個平台的實作放在那個平台的資料夾，例如 Mac 的鑰匙圈、PDF 和語音在 [macos/Sources](../macos/Sources)。

整個倉庫是同一個 Swift 套件，`Package.swift` 在根目錄，所有 `swift build`、`swift test` 都從根目錄執行。改了 `Package.swift` 要同步更新 `Package.resolved` 的 `originHash`（`Package.swift` 的 SHA-256），否則 Mac 建置時會刪掉 `Package.resolved`：

```sh
shasum -a 256 Package.swift
```

核心原本放在 `macos/`，2026-12-24 移到這裡。舊紀錄裡的 `macos/Sources/AIROOMCore`、`macos/Tests/AIROOMCoreTests`、`macos/Packages` 等路徑，對應 `core/` 底下的同名資料夾。以相鄰路徑引用這個套件的外部程式，要把 `AIROOMNative/macos` 改成倉庫根目錄。

## 從其他 Swift 套件使用畫面文字

外部程式原先若只用 `import AIROOMCore` 取得 `LocalizedUI`，升級時也要加入 `AIROOMPresentation` 產品並匯入同名模組。只用 Core 的呼叫端不必加上畫面模組。以下範例假設 `Consumer` 與 `AIROOMNative` 是相鄰資料夾。先建立 `Consumer/Package.swift`。

```swift
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Consumer",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../AIROOMNative")],
    targets: [
        .executableTarget(name: "Consumer", dependencies: [
            .product(name: "AIROOMCore", package: "AIROOMNative"),
            .product(name: "AIROOMPresentation", package: "AIROOMNative")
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

在倉庫根目錄執行 `bash core/Scripts/test-swiftpm-consumers.sh` 或 `bash core/Scripts/test-swiftpm-consumers.sh release`。測試以獨立的外部程式驗證已匯出的產品，也把呈現端原始碼複製到消費端的獨立目標，確認只使用 Core 的公開介面就能取得一致的結果。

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

在倉庫根目錄，三個平台的原生 Swift 工具鏈都可執行下列命令。

```sh
swift test --package-path core/Packages/AIROOMCrypto
swift build --target AIROOMCrypto
```

`core/Packages/AIROOMCrypto` 獨立測試整份與串流 SHA-256、分離式 AES-GCM 密文和驗證標記，也用舊版寫出的固定資料檢查存檔相容性。Mac 使用系統 CryptoKit。Linux 和 Windows 由 SwiftPM 取用 [Apple Swift Crypto 5.4.0](https://github.com/apple/swift-crypto/releases/tag/5.4.0)，[需要 Swift 6.2 以上](https://github.com/apple/swift-crypto/blob/5.4.0/Package.swift#L1)。首次解析需要網路，無需 Apple SDK 或登入模型帳號。請保留 `core/Packages` 與根目錄 `Package.swift` 的相對位置。既有呼叫端仍可從 AIROOMCore 使用 `ContentHash`、`SHA256Hashing` 與 `SHA256Stream`。

升級時在 Linux 或 Windows 更新 `core/Packages/AIROOMCrypto/Package.swift` 的版本，再從倉庫根目錄執行 `swift package resolve`，核對 `Package.resolved` 的 Swift Crypto 和 Swift ASN.1 版本。單獨測試子套件時，SwiftPM 不會讀取根目錄的鎖檔。Windows 封裝另會核對 Swift Crypto 內的 `Sources/CCryptoBoringSSL/hash.txt` 和 [BoringSSL 授權來源](../windows/Scripts/Packaging/Notices/sources.json)，升級時請一併檢查修訂與授權文字。

完整核心另以 `swift build --target AIROOMCore` 檢查。非 Mac 平台仍須處理檔案與媒體相依。上述測試不啟動 ZCode，亦不會替換 Windows 應用程式現用的 .NET 核心。

## 三平台檔案操作

從倉庫根目錄用各平台的原生 Swift 執行下列命令，無需登入或開啟正式存檔。

```sh
swift test --package-path core/Packages/AIROOMFiles
swift build --target AIROOMFiles
```

請將 `core/Packages/AIROOMFiles` 和 `core/Packages/AIROOMCrypto` 隨主套件一起保留。原有宿主仍可透過 `AIROOMCore.ScopedFileAccess` 注入選檔服務。預設在 Mac 取得 URL 授權後，依序於讀取成功或拋錯時釋放。未取得額外授權的普通 URL、Linux 與 Windows 使用行程原有的檔案權限，實際讀取失敗會回報錯誤。

`AIROOMFiles` 也提供使用者資料目錄查詢與同磁碟區的檔案替換。呼叫端應先在目的檔所在磁碟區備妥內容及權限。Core 負責在主檔替換前安裝附件，失敗時只回收本次交易的連結。獨立套件測試不代表整個 Core 或 Windows App 已完成換核。

## 程式結構

在倉庫根目錄執行 `swift test --filter DeskReplayTests` 可重播 Mac 工位與還原基準，會跑到兩個宿主：`AIROOMNativeTests` 走 Mac 的 `MacReplayHost`，`AIROOMCoreTests` 走 Core 的 `CoreReplayHost`。Linux 的整套 `swift test` 沒有 App 目標，只跑後者。再執行 `bash core/Scripts/test-headless.sh`，就能在只含 Core 和測試替身的獨立套件中對照同一份資料，並檢查測試執行檔沒有直接連結 UI 框架。兩者都不需登入模型帳號。詳見[檢查點、反向驗證與操作盤點](../docs/verification/DeskReplay.md)。

沒有視窗的呼叫端從 [`WorkstationHost`](Sources/AIROOMCore/WorkstationHost.swift) 進入：它組好存檔、工作狀態和每個房間，自己跑啟動序列、還原和全部中止；存檔和執行器直接交給它，其餘外部服務（舞台和 OBS、時鐘、家目錄、環境變數）由 `WorkstationServices` 注入。`swift test --filter WorkstationHostTests` 只用公開介面從啟動跑到結束，三個平台都會跑。只需要工位的呼叫端可以繼續用範圍較小的 `HeadlessDeskHost`。詳見 [WorkstationHost.md](../docs/verification/WorkstationHost.md)。

桌面 App 和需要實際建立 `CLIProcessRunner()`、`CodexAppServerRunner()` 的測試，在 `import AIROOMCore` 之外也要 `import AIROOMApplePDF`，並在 SwiftPM 目標加入同名依賴。這個模組負責注入 Apple 的 PDF 繪製器。兩個命令列工具只依賴核心。建置後可用 `otool -L .build/debug/airoom-body .build/debug/airoom-command` 確認兩者都沒有連結 PDFKit。

在 Mac 使用 `LocalStateStore()`、`KeychainStateProtector` 或密碼匯出的預設方法，請在 SwiftPM 加入 `AIROOMAppleStorage` 產品，並同時 `import AIROOMCore` 和 `import AIROOMAppleStorage`。舊的 `LocalStateStore(root:protector:)` 也由 Apple 模組組裝，自訂本機保護服務時仍使用 Mac 密碼加密。這項依賴從 Apple 模組指向 Core，兩個命令列工具都不需要引入它。

只依賴 Core 的宿主使用 `LocalStateStore(root:protector:exportCrypto:)`。本機保護服務必須可用。沒有密碼匯入匯出功能時可以明確傳入 `exportCrypto: nil`，這時要求開啟或建立可攜檔會得到 `cryptoUnavailable`。使用 `PortableExportCodec` 時以 `using:` 傳入同一服務。舊版明文存檔仍可遷移，新寫入一律經過本機保護服務。

SwiftPM 只在 macOS 加入 `AIROOMApplePDF`。需要驗證實際繪圖和正式執行器組裝的案例留在 Mac。共用測試透過 `CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())` 建立不該繪製 PDF 的執行器，一旦誤用繪製器就會失敗。工位、圓桌和 ZCode 離線測試從 `core/Tests/AIROOMCoreTests/Fixtures` 讀取合成附件。若要重新產生兩份 PDF 與圖表，請在 Mac 的專案根目錄執行 `swift docs/verification/MakeAttachmentFixtures.swift`。此指令會覆寫這三份測資，PDF 的建立時間和加密資料可能不同。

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
