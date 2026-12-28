import AIROOMFiles
import AIROOMProcesses
import Foundation

/// The CLIs of Claude Code, Codex and Antigravity on Windows. DeepSeek Harness
/// and ZCode run only from a path the owner chose: how they behave there has
/// not been checked. Compiled everywhere, so that it is tested on every host.
struct WindowsCLIPlatform: CLIExecutableLookup, CLILoginPlanning {
    var environment: [String: String] = CLIHost.environment
    let pathSeparator = ";"
    var fallbackPATH: [String] { WindowsExecutableLayout(environment: environment, home: "").systemPath }

    func candidates(for agent: Executor, configured: String, environment: [String: String], home: String) throws -> [String] {
        if !configured.isEmpty {
            let isInHome = configured.hasPrefix("~/") || configured.hasPrefix("~\\")
            let path = isInHome ? PathRules.windows.join(home, String(configured.dropFirst(2))) : configured
            // These run through a shell, which would read a prompt's arguments again.
            if ["cmd", "bat", "ps1"].contains((path as NSString).pathExtension.lowercased()) { throw CLIPlatformError.scriptLauncher(path) }
            return PathRules.windows.isAbsolute(path) ? [path] : []
        }
        let layout = WindowsExecutableLayout(environment: environment, home: home)
        var installed: [String]
        switch agent {
        case .claude: installed = layout.claude
        case .codex: installed = [layout.variable("CODEX_CLI_PATH")].compactMap { $0 } + layout.codex
        case .antigravity: installed = layout.antigravity
        case .deepseek: installed = []
        case .zcode, .unavailable: return []
        }
        // A relative entry would search the work folder, where a member can put a program.
        installed += (layout.variable("PATH") ?? "").split(separator: ";").map { PathRules.windows.join(String($0), agent.executableName + ".exe") }
        return installed.filter(PathRules.windows.isAbsolute)
    }

    /// A batch file, opened in a window of its own by the host.
    func login(agent: Executor, executable: URL, language: InterfaceLanguage) throws -> LoginFile {
        func t(_ zh: String, _ en: String) -> String { language == .english ? en : zh }
        let command: String
        switch agent {
        case .claude: command = " auth login"
        case .codex: command = " login"
        case .antigravity: command = "" // agy asks for sign-in on its first interactive run
        case .deepseek, .zcode, .unavailable: throw CLIPlatformError.unsupportedLogin("Windows", agent)
        }
        // In quotes only the percent sign still means something to cmd.
        let program = PathRules.windows.native(executable.path).replacingOccurrences(of: "%", with: "%%")
        let lines = [
            "@echo off",
            "chcp 65001 >nul",
            "rem Keep the app's own Claude Code from installing a second copy.",
            "set DISABLE_AUTOUPDATER=1",
            "echo \(t("AIROOM：用官方程式登入 \(agent.rawValue)", "AIROOM: sign in to \(agent.rawValue) with its official program"))",
            "echo.",
            "\"\(program)\"\(command)",
            "echo.",
            "echo \(t("完成後可以關閉這個視窗，回到 AIROOM 按「重新檢查」。", "When it is done, close this window, go back to AIROOM and click Check again."))",
            "pause >nul",
        ]
        return LoginFile(name: "\(agent.executableName)-login.cmd", contents: lines.joined(separator: "\r\n") + "\r\n")
    }
}
