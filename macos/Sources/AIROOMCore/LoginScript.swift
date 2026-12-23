import Foundation

private func shellPath(_ executable: URL) -> String {
    "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

extension MacCLIPlatform: CLILoginPlanning {
    func login(agent: Executor, executable: URL) -> LoginFile {
        let quoted = shellPath(executable)
        let command: String
        switch agent {
        case .claude: command = "\(quoted) auth login"
        case .codex: command = "\(quoted) login"
        case .antigravity: command = quoted // agy asks for sign-in on its first interactive run
        case .deepseek: command = "open -a 'DeepSeek Harness'; echo '請在 DeepSeek Harness 的設定裡填好 API 金鑰。'"
        case .unavailable: return LoginFile(name: "", contents: "")
        case .zcode: command = "open -a 'ZCode'; echo '請在 ZCode 桌面版登入 Z.AI。'"
        }
        let contents = """
        #!/bin/zsh
        # Keep the app-bundled Claude Code from installing a standalone copy into ~/.local.
        export DISABLE_AUTOUPDATER=1
        echo "AIROOM：用官方程式登入 \(agent.rawValue)"
        echo
        \(command)
        echo
        echo "完成後可以關閉這個視窗，回到 AIROOM 按「重新檢查」。"
        """
        return LoginFile(name: "\(agent.executableName)-login.command", contents: contents)
    }
}

extension LinuxCLIPlatform: CLILoginPlanning {
    func login(agent: Executor, executable: URL) throws -> LoginFile {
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
    public static func contents(agent: Executor, executable: URL) -> String {
        CLIHost.current.login(agent: agent, executable: executable).contents
    }
    #else
    /// Unsupported login methods fail here as well as in write(), before any file is created.
    public static func contents(agent: Executor, executable: URL) throws -> String {
        try CLIHost.current.login(agent: agent, executable: executable).contents
    }
    #endif

    public static let defaultFolder: URL = {
        #if os(Linux)
        // Reuse one process-private directory. A shared, predictable Linux path is unsafe.
        let name = "airoom-login-\(UUID().uuidString)"
        #else
        let name = "airoom-login"
        #endif
        return FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    }()

    public static func write(agent: Executor, executable: URL, in folder: URL = defaultFolder) throws -> URL {
        try write(agent: agent, executable: executable, in: folder, platform: CLIHost.current)
    }

    static func write(agent: Executor, executable: URL, in folder: URL, platform: any CLILoginPlanning) throws -> URL {
        guard agent != .unavailable else { throw NativeCLIError.executableMissing(agent.rawValue) }
        let file = try platform.login(agent: agent, executable: executable)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let script = folder.appendingPathComponent(file.name)
        try file.contents.write(to: script, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }
}
