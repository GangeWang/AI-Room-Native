import AIROOMCore
import Foundation

/// What the owner reads about each official program. Every program states its own text here,
/// so adding one is a compile error until each sentence is written.
package struct ExecutorPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    /// Settings: how AIROOM reaches the program.
    package func connection(_ executor: Executor) -> String {
        switch executor {
        case .claude, .unavailable: return pick("自動使用 Claude Desktop 內附 Claude Code", "Auto-detect Claude Code bundled with Claude Desktop")
        case .codex: return pick("官方 App Server（自動使用 ChatGPT App 內附 Codex）", "Official App Server (uses bundled ChatGPT Codex)")
        case .deepseek: return pick("自動使用 DeepSeek Harness.app 內附的 dsh（headless）", "Uses the dsh bundled with DeepSeek Harness.app (headless)")
        case .antigravity: return pick("Google 官方 Antigravity CLI（agy，headless）", "Google's official Antigravity CLI (agy, headless)")
        case .zcode: return pick("使用 ZCode 桌面版內附的 app-server（GLM）", "Uses the app-server inside the ZCode desktop app (GLM)")
        }
    }

    /// Settings: where an empty path looks, and what is never read.
    package func setupNote(_ executor: Executor) -> String {
        switch executor {
        case .claude, .unavailable: return pick("Claude 路徑留空會先找 Claude Desktop Code 分頁安裝的最新 Claude Code，再找 PATH。檢查 CLI 登入不會讀取 Token，也不代表桌面 App 對話已同步。", "Leave the Claude path empty to use the latest Claude Code installed by Claude Desktop’s Code tab, falling back to PATH. Login checks never read tokens or sync desktop conversations.")
        case .codex: return pick("Codex 留空會先找 ChatGPT.app 內附的 codex-cli，再找 Codex.app 或 PATH。使用 App Server JSON-RPC；不會讀取 Token，也不會自動匯入桌面對話。", "Leave Codex path empty to prefer bundled ChatGPT.app codex-cli, then Codex.app or PATH. Uses App Server JSON-RPC; no token scraping or desktop transcript import.")
        case .deepseek: return pick("DeepSeek 留空會使用 DeepSeek Harness.app 內附的 dsh。API 金鑰請在 DeepSeek Harness 的設定裡填寫；AIROOM 不讀取也不保存金鑰，只檢查 DeepSeek Harness 是否已存過金鑰。", "Leave empty to use the dsh inside DeepSeek Harness.app. Set the API key in DeepSeek Harness; AIROOM never reads or stores it and only checks that one is saved.")
        case .antigravity: return pick("留空會找 ~/.local/bin/agy。agy 要另外安裝，和 Antigravity App 共用登入；AIROOM 不讀取登入資料。登入檢查是看它能不能列出模型。", "Leave empty to use ~/.local/bin/agy. agy is installed separately and shares its sign-in with the Antigravity app; AIROOM never reads it. The login check asks agy to list models.")
        case .zcode: return pick("留空會使用 /Applications/ZCode.app。請先在 ZCode 桌面版登入；執行時 AIROOM 會在記憶體裡解開桌面版存的登入權杖，只交給 ZCode 自己的程式，不儲存也不顯示。成員一律不能執行終端機指令。", "Leave empty to use /Applications/ZCode.app. Sign in in the ZCode app first; for each run AIROOM opens the app's saved sign-in in memory and hands it only to ZCode's own process, never storing or showing it. Members can never run terminal commands.")
        }
    }

    /// Quota page: where the numbers come from, or why there are none.
    package func quotaSource(_ executor: Executor) -> String {
        switch executor {
        case .claude, .unavailable: return "Claude Code · /usage"
        case .codex: return "Codex App Server · account/rateLimits/read"
        case .deepseek: return pick("DeepSeek API 按用量計費，沒有 5 小時或每週額度", "DeepSeek's API is pay-as-you-go: no 5-hour or weekly windows")
        case .antigravity: return pick("agy 不提供額度查詢；請到 Antigravity App 查看", "agy has no quota report; check the Antigravity app")
        case .zcode: return pick("ZCode 的額度請到 ZCode 桌面版查看", "Check ZCode's quota in the ZCode app")
        }
    }

    /// Member card: which files a memory import reads.
    package func memoryImport(_ executor: Executor) -> String {
        switch executor {
        case .claude, .unavailable: return pick("只讀取 ~/.claude/projects/*/memory/ 裡的記憶檔，不讀登入資料或對話紀錄。", "Only memory files in ~/.claude/projects/*/memory/ are read — never credentials or transcripts.")
        case .codex: return pick("只讀取 ~/.codex/memories/memory_summary.md 中關於你的段落（使用者畫像、偏好）。", "Only the sections about you in ~/.codex/memories/memory_summary.md are read.")
        case .deepseek: return pick("DeepSeek Harness 沒有可以匯入的記憶檔。", "DeepSeek Harness has no memory files to import.")
        case .antigravity: return pick("Antigravity 沒有可以匯入的記憶檔。", "Antigravity has no memory files to import.")
        case .zcode: return pick("ZCode 沒有可以匯入的記憶檔。", "ZCode has no memory files to import.")
        }
    }

    /// Settings: what the last sign-in check found.
    package func signIn(_ status: OfficialCLIStatus, _ executor: Executor) -> String {
        switch status {
        case .authenticated: return signedIn(executor)
        case .notLoggedIn: return signedOut(executor)
        case .unreadableSignIn: return pick("AIROOM 目前無法讀取 ZCode 儲存的登入格式。請先在 ZCode 官方 App 使用。",
                     "AIROOM can't read the saved ZCode sign-in format. Use the official ZCode app for now.")
        case .notConfirmed: return pick("CLI 登入尚未確認；請在終端機使用官方登入流程", "CLI sign-in not confirmed; sign in using the official terminal flow")
        case .unsupportedPlatform: return pick("此平台尚未支援 CLI 登入檢查", "CLI sign-in checks are unavailable on this platform")
        case .missingExecutable: return pick("找不到 CLI；桌面 App 仍可獨立使用", "CLI not found; the desktop app can still work separately")
        case .timedOut: return pick("CLI 登入檢查逾時，未變更任何登入資料", "CLI login check timed out; no credentials were changed")
        case .checking: return pick("檢查中…", "Checking…")
        }
    }

    private func signedIn(_ executor: Executor) -> String {
        switch executor {
        case .deepseek: return pick("DeepSeek Harness 已存好 API 金鑰（AIROOM 不讀取金鑰內容）", "DeepSeek Harness has a saved API key (AIROOM never reads it)")
        case .claude, .codex, .antigravity, .zcode, .unavailable:
            return pick("官方 CLI 已登入（不代表桌面 App 的對話可讀取）", "Official CLI signed in (desktop conversations are not imported)")
        }
    }

    private func signedOut(_ executor: Executor) -> String {
        switch executor {
        case .deepseek: return pick("DeepSeek Harness 還沒有存 API 金鑰：請打開 DeepSeek Harness，在設定的模型頁填好。", "DeepSeek Harness has no saved API key: open it and set one on its Models page.")
        case .antigravity: return pick("agy 尚未登入：請在 Antigravity App 登入，或在終端機執行一次 agy。", "agy is not signed in: sign in in the Antigravity app, or run agy once in Terminal.")
        case .zcode: return pick("ZCode 尚未登入：請打開 ZCode 桌面版登入 Z.AI。", "ZCode is not signed in: open the ZCode app and sign in to Z.AI.")
        case .claude, .codex, .unavailable:
            return pick("官方 CLI 尚未登入：Claude Desktop 的登入不會分享給其他 App。請在終端機執行一次 claude auth login（Codex 為 codex login）。", "Official CLI is not signed in: Claude Desktop does not share its sign-in with other apps. Run `claude auth login` (or `codex login`) once in Terminal.")
        }
    }
}
