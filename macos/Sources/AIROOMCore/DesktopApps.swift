import Foundation

/// Official, documented desktop deep links. These are *handoffs*, not an SDK and
/// not access to the desktop application's private state or credentials.
public enum DesktopAppHandoff {
    public enum LinkError: Error, LocalizedError {
        case invalidDirectory(String)
        case noSessionLink(String)

        public var errorDescription: String? {
            switch self {
            case .noSessionLink(let name):
                return "\(name) 沒有開新工作階段的連結，請直接打開它的 App。"
            case .invalidDirectory(let path):
                return "請先選取存在的本機工作資料夾：\(path) / Choose an existing local folder."
            }
        }
    }

    /// No prompt, transcript, API key, session token, or account identifier is
    /// ever added to these URLs. Workspace handoff only happens after the user
    /// explicitly chooses a folder and presses the corresponding button.
    public static func newCodeSession(agent: Executor, selectedWorkspace: String = "") throws -> URL {
        guard agent == .claude || agent == .codex else { throw LinkError.noSessionLink(agent.rawValue) }
        let destination = agent == .codex ? "codex://threads/new" : "claude://code/new"
        guard var components = URLComponents(string: destination) else {
            preconditionFailure("Invalid hardcoded official application URL")
        }
        let workspace = selectedWorkspace.trimmingCharacters(in: .whitespacesAndNewlines)
        if !workspace.isEmpty {
            let expanded = (workspace as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/"), !expanded.contains("\0") else { throw LinkError.invalidDirectory(workspace) }
            let resolved = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &directory), directory.boolValue else {
                throw LinkError.invalidDirectory(workspace)
            }
            components.queryItems = [URLQueryItem(name: agent == .codex ? "path" : "folder", value: resolved.path)]
        }
        guard let url = components.url else { preconditionFailure("Invalid desktop app URL encoding") }
        return url
    }
}

public enum OfficialCLIStatus: String, Equatable, Sendable {
    case checking, authenticated, notLoggedIn, unreadableSignIn, notConfirmed, missingExecutable, timedOut, unsupportedPlatform
}

/// Read-only status probes use the vendor's own public CLI commands. The app
/// never opens ~/.codex/auth.json, Claude credentials, browser cookies or the
/// Keychain. A successful CLI check does not prove the desktop GUI is signed
/// into the same account or that GUI threads are shared with AIROOM.
public enum OfficialCLIProbe {
    /// Lookup, local status and child processes share a home. The explicit argument wins,
    /// followed by absolute HOME (USERPROFILE on Windows) and finally the system default.
    public static func check(
        agent: Executor, settings: NativeSettings,
        environment: [String: String] = CLIHost.environment,
        home: String? = nil, timeout: TimeInterval = 8
    ) -> OfficialCLIStatus {
        let home = home ?? CLIHost.homeDirectory(in: environment, fallback: CLIHost.homeDirectory).path
        let executable: URL
        do {
            executable = try CommandPlan.resolveExecutable(agent: agent, settings: settings, environment: environment, home: home)
        } catch is CLIPlatformError {
            // Local file-based checks need no CLI launch. Preserve these for an explicitly
            // supplied installation, without ever running an unsupported executable.
            let path = settings.configuredPath(for: agent).trimmingCharacters(in: .whitespacesAndNewlines)
            guard agent == .zcode || agent == .deepseek, !path.isEmpty,
                  ExecutableDiscovery.isExecutable(URL(fileURLWithPath: path)) else { return .unsupportedPlatform }
            return fileStatus(agent, home: home)
        } catch { return .missingExecutable }
        if agent == .deepseek || agent == .zcode { return fileStatus(agent, home: home) }
        let arguments = agent == .antigravity ? ["models"] : agent == .codex ? ["login", "status"] : ["auth", "status"]
        var probeEnvironment = PrivacyGuard.cliEnvironment(from: environment, executable: executable, home: home)
        probeEnvironment["HOME"] = home
        let child = ChildProcess(executable: executable, arguments: arguments, environment: probeEnvironment)
        var report = AccountProbeOutput(agent: agent)
        do {
            guard let code = try child.runReadingOutput(timeout: max(0.2, timeout), receive: { report.append($0) }) else {
                return .timedOut
            }
            return report.status(exitCode: code)
        } catch {
            return .notConfirmed
        }
    }

    private static func fileStatus(_ agent: Executor, home: String) -> OfficialCLIStatus {
        // DSH has no status command: its key is saved by the DeepSeek Harness app.
        // Only the credential file's presence is checked, never its contents.
        if agent == .deepseek { return DeepSeekHarness.hasSavedCredentials(home: home) ? .authenticated : .notLoggedIn }
        // Keep both checks on the same injected home and off the settings view's render path.
        let directory = URL(fileURLWithPath: home, isDirectory: true)
        if ZCode.isSignedIn(home: directory) { return .authenticated }
        return ZCode.hasUnreadableSignIn(home: directory) ? .unreadableSignIn : .notLoggedIn
    }

    /// Claude Desktop authenticates its own Code tab by passing credentials to
    /// the child it launches; a standalone invocation of the same executable
    /// reports `"loggedIn": false` until `claude auth login` has been run once.
    public static func interpret(exitCode: Int32, output: Data) -> OfficialCLIStatus {
        if let report = try? JSONSerialization.jsonObject(with: output.prefix(AccountProbeOutput.limit)) as? [String: Any],
           let loggedIn = report["loggedIn"] as? Bool {
            return loggedIn ? .authenticated : .notLoggedIn
        }
        let text = String(decoding: output.prefix(4_000), as: UTF8.self).lowercased()
        if text.contains("not logged in") { return .notLoggedIn }
        return exitCode == 0 ? .authenticated : .notConfirmed
    }
}
