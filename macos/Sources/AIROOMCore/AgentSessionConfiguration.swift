import Foundation

/// How an MCP server AI Room provides (a member's body, or the command tools)
/// is started by the member's own CLI.
public struct MCPServerLaunch: Sendable, Equatable {
    public var command: String
    public var arguments: [String]
    public var environment: [String: String]
    public init(command: String, arguments: [String], environment: [String: String]) {
        self.command = command; self.arguments = arguments; self.environment = environment
    }
}

/// Command lines and configuration for a long-lived agent session whose MCP
/// tools come from AI Room. Pure, so the isolation rules are unit-tested.
public enum AgentSessionArguments {
    /// MCP tools can take as long as a spoken line, or a command room's `wait`.
    public static let toolTimeoutSeconds = 180

    /// Codex features that bring their own tools. A live session turns all of them off.
    public static let codexToolFeatures = [
        "plugins", "apps", "computer_use", "browser_use", "browser_use_external", "in_app_browser",
        "multi_agent", "shell_tool", "unified_exec", "image_generation", "code_mode_host", "hooks",
        "skill_mcp_dependency_install", "tool_suggest", "goals", "sleep_tool", "web_search_request",
    ]

    /// A Claude Code session whose only MCP server is `server`. `builtInTools`
    /// is Claude Code's `--tools` list; built-in tools that need no permission
    /// (reading inside the working folder) work, others are refused.
    public static func claude(server: String, launch: MCPServerLaunch, builtInTools: String,
                              model: String, effort: String) -> [String] {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--tools", builtInTools] + claudeOnlyServer(server, launch: launch)
        if !model.isEmpty { args += ["--model", model] }
        if !effort.isEmpty { args += ["--effort", effort] }
        return args
    }

    /// Claude Code options that load `server` as its only MCP server and allow
    /// its tools without asking (AI Room checks every call itself).
    static func claudeOnlyServer(_ server: String, launch: MCPServerLaunch) -> [String] {
        var entry: [String: Any] = ["command": launch.command, "args": launch.arguments]
        if !launch.environment.isEmpty {
            // Claude Code expands these references from its own environment.
            entry["env"] = Dictionary(uniqueKeysWithValues: launch.environment.keys.map { ($0, "${\($0)}") })
        }
        let config = ["mcpServers": [server: entry]]
        let json = (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? #"{"mcpServers":{}}"#
        return ["--strict-mcp-config", "--mcp-config", json, "--allowedTools", "mcp__\(server)"]
    }

    /// Codex `thread/start` config whose only MCP server is `server`. `userServers`
    /// are the MCP servers in the user's own Codex config (from
    /// `codex -c features.plugins=false mcp list --json`); each is turned off.
    public static func codexThreadConfig(server: String, launch: MCPServerLaunch, userServers: [String],
                                         featuresOff: [String]) -> [String: Any] {
        var config: [String: Any] = ["web_search": "disabled"]
        for feature in featuresOff { config["features.\(feature)"] = false }
        for name in userServers where name != server { config["mcp_servers.\(name).enabled"] = false }
        let key = "mcp_servers.\(server)"
        config["\(key).command"] = launch.command
        config["\(key).args"] = launch.arguments
        if !launch.environment.isEmpty { config["\(key).env"] = launch.environment }
        config["\(key).tool_timeout_sec"] = toolTimeoutSeconds
        // AI Room's own tools are checked by AI Room itself. Without this, Codex
        // asks for approval on every tool not marked read-only, and with no one
        // to ask (approval policy "never") refuses dispatch, say and the rest.
        config["\(key).default_tools_approval_mode"] = "approve"
        return config
    }

    /// Enabled servers from `codex mcp list --json`.
    public static func enabledCodexServers(fromListJSON data: Data) throws -> [String] {
        struct Server: Decodable {
            let name: String
            let enabled: Bool?
        }
        guard let list = try? JSONDecoder().decode([Server].self, from: data),
              list.allSatisfy({ !$0.name.isEmpty }) else { throw AgentSessionError.serverListInvalid }
        return list.filter { $0.enabled != false }.map(\.name)
    }

    public static func claudeUserMessage(_ text: String) -> Data {
        let object: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }
}

/// How a long-lived agent session is started: its Claude Code arguments, its
/// Codex thread config (given the user's own Codex MCP servers), and the one
/// MCP server AI Room provides, whose startup is watched.
public struct AgentSessionPlan: @unchecked Sendable {
    public var claudeArguments: [String]
    public var claudeEnvironment: [String: String]
    public var codexThreadConfig: @Sendable ([String]) -> [String: Any]
    public var server: String
    let codexWorktreeTools: Bool

    public init(claudeArguments: [String], claudeEnvironment: [String: String] = [:],
                codexThreadConfig: @escaping @Sendable ([String]) -> [String: Any], server: String,
                codexWorktreeTools: Bool = false) {
        self.claudeArguments = claudeArguments
        self.claudeEnvironment = claudeEnvironment
        self.codexThreadConfig = codexThreadConfig
        self.server = server
        self.codexWorktreeTools = codexWorktreeTools
    }
}

public enum AgentSessionError: Error, LocalizedError, Equatable {
    case serverListTimedOut(Int)
    case serverListFailed
    case serverListInvalid
    case alreadyStarted

    public var errorDescription: String? {
        switch self {
        case .serverListTimedOut(let seconds):
            return "Codex 在 \(seconds) 秒內沒有列出它的 MCP 伺服器，已停止啟動。可以在終端機執行 `codex mcp list` 看是哪裡卡住。"
        case .serverListFailed:
            return "Codex 無法列出 MCP 伺服器，已停止啟動。通常是 ~/.codex/config.toml 裡有 MCP 設定讀不了；請在終端機執行 `codex mcp list` 看錯誤訊息。"
        case .serverListInvalid:
            return "Codex 回傳的 MCP 伺服器清單格式不符，已停止啟動。請在終端機執行 `codex mcp list --json` 確認輸出，或更新 Codex。"
        case .alreadyStarted:
            return "這個代理工作階段已經啟動。"
        }
    }
}
