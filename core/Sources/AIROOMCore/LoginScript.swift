import AIROOMIdentity
import Foundation

private func shellPath(_ executable: URL) -> String {
    "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

extension MacCLIPlatform: CLILoginPlanning {
    func login(agent: Executor, executable: URL, language: InterfaceLanguage) -> LoginFile {
        func t(_ zh: String, _ en: String) -> String { language == .english ? en : zh }
        let quoted = shellPath(executable)
        let command: String
        switch agent {
        case .claude: command = "\(quoted) auth login"
        case .codex: command = "\(quoted) login"
        case .antigravity: command = quoted // agy asks for sign-in on its first interactive run
        case .deepseek: command = "open -a 'DeepSeek Harness'; echo '\(t("請在 DeepSeek Harness 的設定裡填好 API 金鑰。", "Enter the API key in the DeepSeek Harness settings."))'"
        case .unavailable: return LoginFile(name: "", contents: "")
        case .zcode: command = "open -a 'ZCode'; echo '\(t("請在 ZCode 桌面版登入 Z.AI。", "Sign in to Z.AI in the ZCode desktop app."))'"
        }
        let contents = """
        #!/bin/zsh
        # Keep the app-bundled Claude Code from installing a standalone copy into ~/.local.
        export DISABLE_AUTOUPDATER=1
        echo "\(t("AIROOM：用官方程式登入 \(agent.rawValue)", "AIROOM: sign in to \(agent.rawValue) with its official program"))"
        echo
        \(command)
        echo
        echo "\(t("完成後可以關閉這個視窗，回到 AIROOM 按「重新檢查」。", "When it is done, close this window, go back to AIROOM and click Check again."))"
        """
        return LoginFile(name: "\(agent.executableName)-login.command", contents: contents)
    }
}

extension LinuxCLIPlatform: CLILoginPlanning {
    func login(agent: Executor, executable: URL, language: InterfaceLanguage) throws -> LoginFile {
        let command: String
        let quoted = shellPath(executable)
        switch agent {
        case .claude: command = "\(quoted) auth login"
        case .codex: command = "\(quoted) login"
        case .antigravity: command = quoted
        case .deepseek, .zcode, .unavailable:
            throw CLIPlatformError.unsupportedLogin("Linux", agent)
        }
        let contents = """
        #!/bin/sh
        export DISABLE_AUTOUPDATER=1
        exec \(command)
        """
        return LoginFile(name: "\(agent.executableName)-login.sh", contents: contents)
    }
}

/// Generates a command for the owner to run. Never launches it or handles credentials.
public enum LoginScript {
    #if os(macOS)
    // Preserve the Mac client's nonthrowing preview. All five Mac actions are available.
    public static func contents(agent: Executor, executable: URL, language: InterfaceLanguage = .zhTW) -> String {
        CLIHost.current.login(agent: agent, executable: executable, language: language).contents
    }
    #else
    /// Unsupported login methods fail here as well as in write(), before any file is created.
    public static func contents(agent: Executor, executable: URL, language: InterfaceLanguage = .zhTW) throws -> String {
        try CLIHost.current.login(agent: agent, executable: executable, language: language).contents
    }
    #endif

    public static let defaultFolder: URL = {
        #if os(Linux) || os(Windows)
        // Keep sign-in files apart from predictable paths or another running copy.
        let name = "airoom-login-\(UUID().uuidString)"
        #else
        let name = "airoom-login"
        #endif
        return FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    }()

    public static func write(agent: Executor, executable: URL, in folder: URL = defaultFolder,
                             language: InterfaceLanguage = .zhTW) throws -> URL {
        try write(agent: agent, executable: executable, in: folder, platform: CLIHost.current, language: language)
    }

    static func write(agent: Executor, executable: URL, in folder: URL, platform: any CLILoginPlanning,
                      language: InterfaceLanguage = .zhTW) throws -> URL {
        guard agent != .unavailable else { throw NativeCLIError.executableMissing(agent.rawValue) }
        let file = try platform.login(agent: agent, executable: executable, language: language)
        #if os(Windows)
        return try WindowsLoginScript.write(file, in: folder)
        #else
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let script = folder.appendingPathComponent(file.name)
        try file.contents.write(to: script, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
        #endif
    }
}
