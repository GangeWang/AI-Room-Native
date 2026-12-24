# AI Room Native — 開發說明

這裡是 Mac App：SwiftUI 介面、Apple 專用的實作，以及打包腳本。共用核心在 [core](../core/README.md)，`Package.swift` 在倉庫根目錄。產品介紹、下載與原出處見[根目錄的 README](../README.md)；和原版 [tonyAmadeus/offAice](https://github.com/tonyAmadeus/offAice) 的逐項對照見 [docs/FEATURE_PARITY.md](../docs/FEATURE_PARITY.md)。

- 純 SwiftUI／AppKit + Foundation：沒有 Electron、WebView 或 Node.js，也沒有第三方 Swift 套件。
- 只支援 Apple Silicon（arm64）、macOS 14 以上。
- 介面可在「設定 → 介面語言」切換繁體中文和英文。

## 建置與安裝

需要 Apple Silicon Mac、Xcode 與 Swift 工具鏈。

```zsh
swift test                        # 在倉庫根目錄執行：單元測試（不呼叫真正的 AI，不花額度）
cd macos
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
