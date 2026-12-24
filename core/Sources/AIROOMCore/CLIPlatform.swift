import Foundation

/// A host can inspect the failure before trying to launch a child or write a command file.
public enum CLIPlatformError: Error, LocalizedError, Equatable {
    case unsupportedDiscovery(String)
    case unsupportedLogin(String, Executor)
    /// A batch file or script stands in front of the program.
    case scriptLauncher(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedDiscovery(let system):
            return "\(system) does not support CLI executable discovery in AI Room yet."
        case .unsupportedLogin(let system, let agent):
            return "\(system) does not support \(agent.rawValue) login scripts in AI Room."
        case .scriptLauncher(let path):
            return "這是指令檔，AI Room 只能啟動程式本身，請改選 .exe：\(path) / Choose the program (.exe), not the script that starts it."
        }
    }
}

/// Installation layout and the child process' trusted search roots are separate from
/// the user's PATH. The latter is used only to select the requested executable.
protocol CLIExecutableLookup: Sendable {
    var fallbackPATH: [String] { get }
    var pathSeparator: String { get }
    func candidates(for agent: Executor, configured: String, environment: [String: String], home: String) throws -> [String]
}

protocol CLILoginPlanning: Sendable {
    func login(agent: Executor, executable: URL, language: InterfaceLanguage) throws -> LoginFile
}

struct LoginFile {
    let name: String
    let contents: String
}

@usableFromInline
enum CLIHost {
    #if os(macOS)
    static let current = MacCLIPlatform()
    #elseif os(Linux)
    static let current = LinuxCLIPlatform()
    #elseif os(Windows)
    static let current = WindowsCLIPlatform()
    #else
    static let current = UnsupportedCLIPlatform(system: "This platform")
    #endif

    static var macLayout: MacExecutableLayout.Type? {
        #if os(macOS)
        return MacExecutableLayout.self
        #else
        return nil
        #endif
    }

    @usableFromInline static var environment: [String: String] { ProcessInfo.processInfo.environment }

    #if os(macOS)
    @usableFromInline static var homeDirectory: URL { FileManager.default.homeDirectoryForCurrentUser }
    @usableFromInline static var homePath: String { NSHomeDirectory() }
    #else
    @usableFromInline static var homeDirectory: URL {
        homeDirectory(in: environment, fallback: FileManager.default.homeDirectoryForCurrentUser)
    }

    @usableFromInline static var homePath: String { homeDirectory.path }
    #endif

    /// Files belonging to a CLI profile follow the same absolute home as discovery.
    /// Keep Foundation's account directory as the fallback, never as a second search path.
    @usableFromInline static var profileHome: URL {
        homeDirectory(in: environment, fallback: homeDirectory)
    }

    /// Discovery and account checks must expand paths against the same home.
    static func resolvedHome(_ explicit: String?, in environment: [String: String]) -> String {
        explicit ?? homeDirectory(in: environment, fallback: homeDirectory).path
    }

    static func homeDirectory(in source: [String: String], fallback: @autoclosure () -> URL) -> URL {
        #if os(Windows)
        let path = source["USERPROFILE"]
        #else
        let path = source["HOME"]
        #endif
        guard let path = absoluteHome(path) else { return fallback() }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func absoluteHome(_ path: String?) -> String? {
        // HOME is a literal directory, not a shell expression such as ~/profile.
        guard let path, !path.isEmpty, !path.hasPrefix("~") else { return nil }
        #if os(Windows)
        return path.hasPrefix("/") || (path as NSString).isAbsolutePath ? path : nil
        #else
        return path.hasPrefix("/") ? path : nil
        #endif
    }
}

struct MacCLIPlatform: CLIExecutableLookup {
    let fallbackPATH = MacExecutableLayout.fallbackPATH
    let pathSeparator = ":"

    /// The owner may choose the app itself; the program to run is inside it.
    private func program(of agent: Executor, insideApp path: String) -> String? {
        let apps: [String], name: String
        switch agent {
        case .codex: (apps, name) = (["/CodexCLI.app"], "codex")
        case .zcode: (apps, name) = ([".app"], "ZCode")
        case .claude: (apps, name) = (["/claude.app", "/ClaudeCode.app"], "claude")
        case .deepseek, .antigravity, .unavailable: return nil
        }
        return apps.contains(where: path.hasSuffix) ? path + "/Contents/MacOS/" + name : nil
    }

    func candidates(for agent: Executor, configured: String, environment: [String: String], home: String) -> [String] {
        if !configured.isEmpty {
            let expanded = configured.hasPrefix("~/")
                ? (home as NSString).appendingPathComponent(String(configured.dropFirst(2)))
                : (configured as NSString).expandingTildeInPath
            return [program(of: agent, insideApp: expanded) ?? expanded]
        }
        let bundled: [String]
        switch agent {
        case .codex: bundled = MacExecutableLayout.bundledCodexPaths(home: home)
        case .claude: bundled = MacExecutableLayout.bundledClaudePaths(home: home)
        case .deepseek: bundled = MacExecutableLayout.bundledDeepSeekPaths(home: home)
        case .antigravity: bundled = []
        case .zcode: bundled = MacExecutableLayout.zcodePaths(home: home)
        case .unavailable: return []
        }
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let homeDirs = ["\(home)/.local/bin", "\(home)/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin"]
        return bundled + (path + fallbackPATH + homeDirs).map {
            ($0 as NSString).appendingPathComponent(agent.executableName)
        }
    }
}

struct LinuxCLIPlatform: CLIExecutableLookup {
    let fallbackPATH = ["/usr/local/bin", "/usr/bin", "/bin"]
    let pathSeparator = ":"

    func candidates(for agent: Executor, configured: String, environment: [String: String], home: String) -> [String] {
        if !configured.isEmpty {
            if configured.hasPrefix("~/") {
                return [(home as NSString).appendingPathComponent(String(configured.dropFirst(2)))]
            }
            return [configured]
        }
        return searchPaths(for: agent.executableName, environment: environment, home: home)
    }

    func searchPaths(for name: String, environment: [String: String], home: String) -> [String] {
        // Do not discover programs in the work copy via empty or relative PATH components.
        let path = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        let homeDirs = home.hasPrefix("/") ? ["\(home)/.local/bin", "\(home)/bin"] : []
        return (path + fallbackPATH + homeDirs).map { ($0 as NSString).appendingPathComponent(name) }
    }
}

/// A system without its own implementation. Do not probe Unix paths or treat an
/// explicitly configured file as evidence that this host can launch it.
struct UnsupportedCLIPlatform: CLIExecutableLookup, CLILoginPlanning {
    let system: String
    var fallbackPATH: [String] { [] }
    var pathSeparator: String { ";" }

    func candidates(for agent: Executor, configured: String, environment: [String: String], home: String) throws -> [String] {
        throw CLIPlatformError.unsupportedDiscovery(system)
    }

    func login(agent: Executor, executable: URL, language: InterfaceLanguage) throws -> LoginFile {
        throw CLIPlatformError.unsupportedLogin(system, agent)
    }
}
