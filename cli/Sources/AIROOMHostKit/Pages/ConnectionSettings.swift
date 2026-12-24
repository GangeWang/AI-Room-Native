import AIROOMCore
import AIROOMIdentity
import Foundation

/// 連接與版本: the official programs, where they are and whether they are signed in.
@MainActor
struct ConnectionSettings {
    struct Program: Encodable, Equatable {
        let name: String, command: String, path: String, isSupported: Bool
        /// `OfficialCLIStatus`, and what it means in words. Nil: not looked at yet.
        let status: String?, statusWords: String?
        let connection: String, note: String
        /// Whether its desktop app can be opened from here.
        let opensDesktopApp: Bool
    }
    private struct Which: Decodable { let program: String }
    private struct Place: Decodable { let program: String, path: String }

    #if os(Windows)
    /// How DeepSeek Harness and ZCode behave on Windows has not been checked (`WindowsCLIPlatform`).
    static let supported: Set<Executor> = [.claude, .codex, .antigravity]
    #else
    static let supported = Set(Executor.allCases)
    #endif

    let host: WorkstationHost
    let loginFolder: URL

    var entries: [ViewContent.Entry] {
        let words = HostWords(host), settings = host.archive.settings
        return Executor.allCases.map { program in
            let isSupported = Self.supported.contains(program), status = isSupported ? host.cliAccounts.statuses[program] : nil
            return ViewContent.Entry(program.rawValue, Program(
                name: program.rawValue, command: program.executableName, path: settings.configuredPath(for: program), isSupported: isSupported,
                status: status?.rawValue, statusWords: status.map { words.signIn($0, program) },
                connection: words.connection(program), note: words.setupNote(program),
                opensDesktopApp: isSupported && (try? DesktopAppHandoff.newCodeSession(agent: program)) != nil))
        }
    }

    func add(to commands: HostCommands) {
        commands.onAsk("settings.setProgramPath") { (with: Place) in
            let program = try supported(with.program)
            try host.mustBeEditable()
            host.preferences.setExecutablePath(with.path, for: program)
            return host.archive.settings.configuredPath(for: program)
        }
        commands.on("settings.checkProgram") { (with: Which) in
            let program = try supported(with.program)
            guard host.cliAccounts.statuses[program] != .checking else { throw HostError("alreadyChecking") }
            host.cliAccounts.check(program, settings: host.archive.settings)
        }
        // Returns the script; the client opens it in a window of its own.
        commands.onAsk("settings.loginScript") { (with: Which) in
            let program = try supported(with.program), settings = host.archive.settings
            return try inWords {
                let executable = try CommandPlan.resolveExecutable(agent: program, settings: settings)
                return try LoginScript.write(agent: program, executable: executable, in: loginFolder, language: settings.language).path
            }
        }
        commands.onAsk("settings.desktopLink") { (with: Which) in
            let program = try supported(with.program)
            return try inWords { try DesktopAppHandoff.newCodeSession(agent: program, selectedWorkspace: host.archive.settings.workspacePath).absoluteString }
        }
    }

    private func supported(_ name: String) throws -> Executor {
        guard let program = Executor.allCases.first(where: { $0.rawValue == name }) else { throw HostError("noSuchProgram") }
        guard Self.supported.contains(program) else {
            throw HostError("unsupported", HostWords(host).either("這一版 Windows 還不支援 \(name)。", "\(name) is not supported on this version for Windows yet."))
        }
        return program
    }

    private func inWords(_ body: () throws -> String) throws -> String {
        do { return try body() } catch { throw HostError("failed", HostWords(host).error(error)) }
    }
}
