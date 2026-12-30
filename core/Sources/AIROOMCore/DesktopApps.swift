import AIROOMFiles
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

    /// The documented "new session" link and the name of its folder field, for the apps that have one.
    private static func sessionLink(_ agent: Executor) -> (url: String, folderKey: String)? {
        switch agent {
        case .claude: return ("claude://code/new", "folder")
        case .codex: return ("codex://threads/new", "path")
        case .deepseek, .antigravity, .zcode, .unavailable: return nil
        }
    }

    /// No prompt, transcript, API key, session token, or account identifier is
    /// ever added to these URLs. Workspace handoff only happens after the user
    /// explicitly chooses a folder and presses the corresponding button.
    public static func newCodeSession(agent: Executor, selectedWorkspace: String = "") throws -> URL {
        guard let link = sessionLink(agent) else { throw LinkError.noSessionLink(agent.rawValue) }
        guard var components = URLComponents(string: link.url) else {
            preconditionFailure("Invalid hardcoded official application URL")
        }
        let workspace = selectedWorkspace.trimmingCharacters(in: .whitespacesAndNewlines)
        if !workspace.isEmpty {
            let expanded = (workspace as NSString).expandingTildeInPath
            guard PathRules.current.isAbsolute(expanded), !expanded.contains("\0") else { throw LinkError.invalidDirectory(workspace) }
            #if os(Windows)
            // A folder on a drive, in the spelling Windows programs expect. Not a
            // network share, unless the owner gave it a drive letter.
            guard !PathRules.windows.startsWithSeparator(expanded), let landing = WindowsLandingPath.of(expanded) else {
                throw LinkError.invalidDirectory(workspace)
            }
            let folder = PathRules.windows.native(PathRules.windows.startsWithSeparator(landing) ? expanded : landing)
            #else
            let folder = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
            #endif
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &directory), directory.boolValue else {
                throw LinkError.invalidDirectory(workspace)
            }
            components.queryItems = [URLQueryItem(name: link.folderKey, value: folder)]
            // URLSearchParams decodes a literal plus as a space. Escape it
            // after URLComponents has encoded the original percent signs.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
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
        guard let probe = SignInProbe(agent) else { return .missingExecutable }
        let home = CLIHost.resolvedHome(home, in: environment)
        let executable: URL
        do {
            executable = try CommandPlan.resolveExecutable(agent: agent, settings: settings, environment: environment, home: home)
        } catch is CLIPlatformError {
            // Local file-based checks need no CLI launch. Preserve these for an explicitly
            // supplied installation, without ever running an unsupported executable.
            let path = settings.configuredPath(for: agent).trimmingCharacters(in: .whitespacesAndNewlines)
            guard case .savedSignIn(let status) = probe, !path.isEmpty,
                  ExecutableDiscovery.isExecutable(URL(fileURLWithPath: path)) else { return .unsupportedPlatform }
            return status(home)
        } catch { return .missingExecutable }
        let arguments: [String]
        var report: AccountProbeOutput
        switch probe {
        case .savedSignIn(let status): return status(home)
        case .status(let command): arguments = command; report = AccountProbeOutput(listsModels: false)
        case .modelList(let command): arguments = command; report = AccountProbeOutput(listsModels: true)
        }
        var probeEnvironment = PrivacyGuard.cliEnvironment(from: environment, executable: executable, home: home)
        probeEnvironment["HOME"] = home
        #if os(Windows)
        probeEnvironment["USERPROFILE"] = PathRules.windows.native(home)
        #endif
        let child = ChildProcess(executable: executable, arguments: arguments, environment: probeEnvironment)
        do {
            guard let code = try child.runReadingOutput(timeout: max(0.2, timeout), receive: { report.append($0) }) else {
                return .timedOut
            }
            return report.status(exitCode: code)
        } catch {
            return .notConfirmed
        }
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
