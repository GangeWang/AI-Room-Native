import AIROOMIdentity
import AIROOMFiles
import Foundation

/// One file the owner released into work copies. Keyed by content: the release ends as
/// soon as the file changes. Folder and path are only for showing and revoking it.
public struct ReleasedFile: Codable, Equatable, Hashable, Sendable {
    public var folder: String
    public var path: String
    public var digest: String
    public var releasedAt: Date
    public init(folder: String, path: String, digest: String, releasedAt: Date = .now) {
        self.folder = folder; self.path = path; self.digest = digest; self.releasedAt = releasedAt
    }
}

public struct NativeSettings: Codable, Equatable, Sendable {
    public var claudePath: String
    public var codexPath: String
    /// The `dsh` launcher; empty finds the one inside DeepSeek Harness.app.
    public var deepseekPath: String
    public var antigravityPath: String
    public var zcodePath: String
    public var workspacePath: String
    public var language: InterfaceLanguage
    /// How members address the user (設定 → 個人資料). Empty = a neutral default.
    public var userName: String {
        didSet {
            if userName != oldValue { userName = Self.limitedUserName(userName) }
        }
    }

    /// Limit edits by grapheme cluster. Loading an older name must preserve it until edited.
    private static func limitedUserName(_ name: String) -> String { String(name.prefix(40)) }
    /// Look for a newer release on GitHub (at most once a day).
    public var checkForUpdates: Bool
    /// Files the owner let into work copies although they looked like secrets (by content).
    public var releasedFiles: [ReleasedFile]

    public init(claudePath: String = "", codexPath: String = "", deepseekPath: String = "", antigravityPath: String = "", zcodePath: String = "", workspacePath: String = "",
                language: InterfaceLanguage = .zhTW, userName: String = "") {
        self.claudePath = claudePath
        self.codexPath = codexPath
        self.deepseekPath = deepseekPath
        self.antigravityPath = antigravityPath
        self.zcodePath = zcodePath
        self.workspacePath = workspacePath
        self.language = language
        self.userName = Self.limitedUserName(userName)
        checkForUpdates = true
        releasedFiles = []
    }

    private enum CodingKeys: String, CodingKey {
        case claudePath, codexPath, deepseekPath, antigravityPath, zcodePath, workspacePath, language, userName, checkForUpdates,
             releasedFiles
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        claudePath = try box.decodeIfPresent(String.self, forKey: .claudePath) ?? ""
        codexPath = try box.decodeIfPresent(String.self, forKey: .codexPath) ?? ""
        deepseekPath = (try? box.decodeIfPresent(String.self, forKey: .deepseekPath)) ?? ""
        antigravityPath = (try? box.decodeIfPresent(String.self, forKey: .antigravityPath)) ?? ""
        zcodePath = (try? box.decodeIfPresent(String.self, forKey: .zcodePath)) ?? ""
        workspacePath = try box.decodeIfPresent(String.self, forKey: .workspacePath) ?? ""
        language = try box.decodeIfPresent(InterfaceLanguage.self, forKey: .language) ?? .zhTW
        userName = try box.decodeIfPresent(String.self, forKey: .userName) ?? ""
        checkForUpdates = (try? box.decodeIfPresent(Bool.self, forKey: .checkForUpdates)) ?? true
        releasedFiles = (try? box.decodeIfPresent([ReleasedFile].self, forKey: .releasedFiles)) ?? []
    }

    /// Whether this content of a file in `folder` is released.
    public func isReleased(_ file: WithheldFile) -> Bool {
        guard let digest = file.digest else { return false }
        return releasedFiles.contains { $0.digest == digest }
    }

    /// Name used in prompts for the human owner.
    public var ownerName: String {
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? (language == .english ? "the user" : "使用者") : name
    }

    public func configuredPath(for agent: Executor) -> String {
        switch agent {
        case .claude: return claudePath
        case .codex: return codexPath
        case .deepseek: return deepseekPath
        case .antigravity: return antigravityPath
        case .zcode: return zcodePath
        case .unavailable: return ""
        }
    }

    public mutating func setPath(_ path: String, for agent: Executor) {
        switch agent {
        case .claude: claudePath = path
        case .codex: codexPath = path
        case .deepseek: deepseekPath = path
        case .antigravity: antigravityPath = path
        case .zcode: zcodePath = path
        case .unavailable: break
        }
    }
}

public enum NativeCLIError: Error, LocalizedError {
    case executableMissing(String)
    case invalidWorkspace(String)
    case invalidPrompt
    case cancelled
    case processFailed(String)
    case noResponse(String)
    case geminiNoResponse(InterfaceLanguage)

    public var errorDescription: String? {
        switch self {
        case .executableMissing(let name):
            #if os(macOS)
            if name == "claude" {
                return FailureNote.claudeMissing.text()
            }
            if name == "dsh" {
                return FailureNote.deepSeekMissing.text()
            }
            return FailureNote.programMissing.text(name)
            #else
            return "Executable \(name) not found. Check PATH or configure its full path."
            #endif
        case .invalidWorkspace(let directory): return FailureNote.workFolderMissing.text(directory)
        case .invalidPrompt: return FailureNote.invalidPrompt.text()
        case .cancelled: return FailureNote.stopped.text()
        case .processFailed(let message): return message
        case .geminiNoResponse(let language):
            return language == .english
                ? "Gemini returned no text. AI Room cannot approve requests during a turn. If a file is needed, attach it or select its workspace. An empty reply will not trigger a retry."
                : FailureNote.geminiSilent.text()
        case .noResponse(let name): return FailureNote.unreadableReply.text(name)
        }
    }
}

/// readOnly: no tools. readFiles: may read the (copied) working folder. stagedWrite: may edit it.
/// scratch: everything a normal agent run has (read, edit, shell commands such as a build or
/// the tests) on a throwaway filtered copy; nothing is written back. Shell commands run only
/// where the executor sandboxes them to that copy (Claude: Claude Code's sandbox; Codex and
/// DeepSeek: their workspace-write sandbox); ZCode and Antigravity edit the copy without a shell.
/// inPlace: what scratch allows, in the working folder itself (a command room's WIP area, which
/// AIROOM owns): nothing is copied, and edits stay.
public enum ExecutionAccess: Sendable {
    case readOnly, readFiles, stagedWrite, scratch, inPlace
    /// May change files in its working directory (an AIROOM-owned folder or copy, never the owner's own).
    public var writes: Bool { self == .stagedWrite || self == .scratch || self == .inPlace }
    /// Runs in the working folder itself instead of a filtered copy of it.
    public var editsInPlace: Bool { self == .stagedWrite || self == .inPlace }
}

public enum CommandPlan {
    public static let fallbackPATH = CLIHost.current.fallbackPATH

    /// Explicit queries for the macOS installer layouts. Normal execution selects the host below.
    public static func bundledDeepSeekPaths(home: String = CLIHost.homePath) -> [String] {
        CLIHost.macLayout?.bundledDeepSeekPaths(home: home) ?? []
    }

    public static func bundledCodexPaths(home: String = CLIHost.homePath) -> [String] {
        CLIHost.macLayout?.bundledCodexPaths(home: home) ?? []
    }

    public static func bundledClaudePaths(home: String = CLIHost.homePath, fileManager: FileManager = .default) -> [String] {
        CLIHost.macLayout?.bundledClaudePaths(home: home, fileManager: fileManager) ?? []
    }

    public static func resolveExecutable(agent: Executor, settings: NativeSettings,
                                         environment: [String: String] = CLIHost.environment,
                                         home: String? = nil) throws -> URL {
        try resolveExecutable(agent: agent, settings: settings, environment: environment, home: home,
                              platform: CLIHost.current)
    }

    static func resolveExecutable(agent: Executor, settings: NativeSettings,
                                  environment: [String: String] = CLIHost.environment, home: String? = nil,
                                  platform: any CLIExecutableLookup) throws -> URL {
        guard agent != .unavailable else { throw UnavailableProgramError(language: settings.language) }
        let home = CLIHost.resolvedHome(home, in: environment)
        let configured = settings.configuredPath(for: agent).trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = try platform.candidates(for: agent, configured: configured, environment: environment, home: home)
        if let binary = try ExecutableDiscovery.firstExecutable(candidates) { return binary }
        throw NativeCLIError.executableMissing(agent.executableName)
    }

    /// `shielded`: the original folder a copied run works from. Claude is denied reading it
    /// (Read tool and, inside the sandbox, Bash): it holds the files the copy filtered out.
    public static func arguments(for agent: Executor, access: ExecutionAccess = .readOnly,
                                 options: CLIRunOptions = CLIRunOptions(), patch: String? = nil,
                                 shielded: String? = nil, rules: PathRules = .current) -> [String] {
        switch agent {
        case .unavailable: return []
        case .zcode:
            return ["app-server"] // ZCode runs through ZCodeAppServer, with zcode.cjs first
        case .antigravity:
            return Antigravity.arguments(access: access, options: options)
        case .deepseek:
            // One task per run through the headless profile; the prompt arrives on stdin.
            // Access is enforced by DSH's own sandbox (DSH_PERMISSION_MODE).
            var dsh = ["--profile", "headless"]
            if let patch { dsh += ["--patch", patch] }
            dsh += ["--json"]
            if let resume = options.session?.resumeID { dsh += ["--session-id", resume] }
            return dsh + ["-"]
        case .codex:
            // Explicitly read-only. No --full-auto / --dangerously-bypass flags.
            return ["exec", "--json", "--sandbox", access.writes ? "workspace-write" : "read-only", "--skip-git-repo-check", "-"]
        case .claude:
            let hidden = hiddenFromClaude(access: access, options: options, shielded: shielded)
            // Print mode via stdin; empty tools list disables tool execution for MVP.
            // Read-only runs get no tools. Writing runs (member desk folders) get
            // file tools only — no Bash or network — and edits are auto-accepted
            // inside the working directory; anything outside it is denied.
            var claude = ["--print", "--output-format", "stream-json", "--include-partial-messages", "--verbose"]
            switch access {
            case .readOnly: claude += ["--tools", ""]
            case .readFiles: claude += ["--tools", "Read,Glob,Grep"]
            case .stagedWrite: claude += ["--tools", "Read,Edit,Write,Glob,Grep", "--permission-mode", "acceptEdits"]
            case .scratch, .inPlace:
                // Bash only inside Claude Code's sandbox: commands may write to the working
                // folder (and temp folders) but nowhere else, and a command the sandbox can't
                // run is refused rather than retried outside it. No web tools. When a
                // shielded path has glob characters the sandbox can't be told to hide it
                // from Bash (see claudeSettings), so that run goes without a shell.
                // Windows has no such sandbox: there the same settings would let
                // commands run without one, so no run gets a shell.
                let shell = rules == .posix && !hidden.contains(where: hasGlobCharacters)
                claude += ["--tools", shell ? "Bash,Read,Edit,Write,Glob,Grep" : "Read,Edit,Write,Glob,Grep",
                           "--permission-mode", "acceptEdits"]
            }
            if access != .readOnly, let settings = claudeSettings(sandbox: rules == .posix && (access == .scratch || access == .inPlace),
                                                                  shielded: hidden, rules: rules) {
                claude += ["--settings", settings]
            }
            if access == .inPlace, let tools = options.worker?.tools {
                // The worker's own lock and commit tools, and no MCP server of the owner's.
                claude += CommandWorkerRun.claudeArguments(tools)
            }
            if !options.model.isEmpty { claude += ["--model", options.model] }
            if !options.effort.isEmpty { claude += ["--effort", options.effort] }
            if let resume = options.session?.resumeID { claude += ["--resume", resume] }
            // Images and PDFs travel as content blocks in one stream-json user message.
            if !options.attachments.isEmpty { claude += ["--input-format", "stream-json"] }
            return claude
        }
    }

    /// Per-run Claude Code settings. Verified with 2.1.334: in the sandbox `touch ~/x` fails
    /// with "Operation not permitted"; with the Read deny rule, `ls`/`head` on the shielded
    /// folder fail the same way in Bash and the Read tool refuses it.
    static let globCharacters: Set<Character> = ["*", "?", "[", "]", "{", "}", "\\"]
    static func hasGlobCharacters(_ path: String) -> Bool { path.contains(where: globCharacters.contains) }

    static func claudeSettings(sandbox: Bool, shielded: String?) -> String? {
        claudeSettings(sandbox: sandbox, shielded: shielded.map { [$0] } ?? [])
    }

    /// What Claude must not read: the original a copy came from, or what a command
    /// room worker is shielded from around its WIP area.
    private static func hiddenFromClaude(access: ExecutionAccess, options: CLIRunOptions, shielded: String?) -> [String] {
        access == .stagedWrite ? [] : access == .inPlace ? options.worker?.shielded ?? [] : shielded.map { [$0] } ?? []
    }

    /// A path this run must hide but no rule can name, such as one on a network
    /// share. Without the rule Claude could read it, so the run must not start.
    static func unshieldablePath(for agent: Executor, access: ExecutionAccess, options: CLIRunOptions, shielded: String?,
                                 rules: PathRules = .current) -> String? {
        guard agent == .claude, access != .readOnly, rules == .windows else { return nil }
        return hiddenFromClaude(access: access, options: options, shielded: shielded).first { claudeRulePath($0, rules: rules) == nil }
    }

    /// An absolute path as Claude Code's permission rules spell it: `//Users/me/x`,
    /// where "//" marks it as absolute, and `//c/Users/me/x` for `C:\Users\me\x`.
    static func claudeRulePath(_ path: String, rules: PathRules = .current) -> String? {
        switch rules {
        case .posix:
            guard path.hasPrefix("/"), path.count > 1 else { return nil }
            // Glob characters are escaped: that keeps the Read, Grep and Glob tools out
            // (verified with "odd[1]{x}"), but the sandbox still reads them as a pattern
            // and lets Bash in, hence no shell then.
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            return "/" + trimmed.reduce(into: "") { out, character in
                if globCharacters.contains(character) { out.append("\\") }
                out.append(character)
            }
        case .windows:
            guard let (root, names) = rules.rooted(path), !rules.startsWithSeparator(root) else { return nil }
            // `\` is a separator there, so it cannot escape anything. "?" stands for
            // the one glob character it replaces, and at worst hides a little more.
            return "/" + (["", root.prefix(1).lowercased()] + names).joined(separator: "/")
                .map { globCharacters.contains($0) ? "?" : String($0) }.joined()
        }
    }

    static func claudeSettings(sandbox: Bool, shielded: [String], rules: PathRules = .current) -> String? {
        var settings: [String: Any] = [:]
        if sandbox {
            settings["sandbox"] = ["enabled": true, "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false]
        }
        var deny: [String] = []
        for path in shielded {
            guard let rule = claudeRulePath(path, rules: rules) else { continue }
            var named = [rule]
            #if os(Windows)
            // There a rule that names a link does not cover the folder behind it.
            if rules == .windows, let landing = WindowsLandingPath.of(path).flatMap({ claudeRulePath($0, rules: rules) }),
               landing != rule { named.append(landing) }
            #endif
            for path in named { deny += ["Read(\(path))", "Read(\(path)/**)"] }
        }
        if !deny.isEmpty { settings["permissions"] = ["deny": deny] }
        guard !settings.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func workingDirectory(settings: NativeSettings, fallback: URL) throws -> URL {
        let value = settings.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = value.isEmpty ? fallback.path : (value as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        // On Windows a folder saved on a Mac (`/Users/me/x`) would mean the current drive.
        guard PathRules.current == .posix || PathRules.windows.isAbsolute(path),
              FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw NativeCLIError.invalidWorkspace(path)
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}
