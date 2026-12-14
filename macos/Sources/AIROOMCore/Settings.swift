import Foundation

public enum InterfaceLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case zhTW = "zh-Hant"
    case english = "en"
    public var id: String { rawValue }
    public var title: String { self == .zhTW ? "繁體中文" : "English" }
}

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
        }
    }

    public mutating func setPath(_ path: String, for agent: Executor) {
        switch agent {
        case .claude: claudePath = path
        case .codex: codexPath = path
        case .deepseek: deepseekPath = path
        case .antigravity: antigravityPath = path
        case .zcode: zcodePath = path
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
            if name == "claude" {
                return "找不到 Claude Code。請先在 Claude Desktop 開啟 Code 分頁安裝內附執行端，或在設定指定 claude 的完整執行檔路徑。"
            }
            if name == "dsh" {
                return "找不到 DeepSeek Harness。請安裝 DeepSeek Harness.app，或在設定指定 dsh 的完整路徑。"
            }
            return "找不到可執行的 \(name)。可使用 ChatGPT.app / Codex.app 內附的 codex-cli，或在設定指定完整執行檔路徑。"
        case .invalidWorkspace(let directory): return "工作資料夾不存在：\(directory)"
        case .invalidPrompt: return "請輸入內容（最多 30,000 字）。"
        case .cancelled: return "已停止"
        case .processFailed(let message): return message
        case .geminiNoResponse(let language):
            return language == .english
                ? "Gemini returned no text. AI Room cannot approve requests during a turn. If a file is needed, attach it or select its workspace. An empty reply will not trigger a retry."
                : "Gemini 沒有回傳文字。AI Room 無法在執行中核准操作。若需要讀檔，請附上檔案或選擇所在的工作資料夾。空回覆不會觸發自動重送。"
        case .noResponse(let name): return "\(name) 未輸出可辨識的回覆，沒有自動重送請求。"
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
    public static let fallbackPATH = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/opt/local/bin"]

    /// The desktop product moved from Codex.app to ChatGPT.app, and newer
    /// macOS builds package the command inside CodexCLI.app. Prefer the vendor's
    /// launcher (which resolves its own resources) over the nested Mach-O.
    /// Do not scan arbitrary user directories or start the GUI application.
    /// DeepSeek Harness.app ships its CLI launcher (a shell script that runs the
    /// app's own Node runtime) inside the bundle.
    public static func bundledDeepSeekPaths(home: String = NSHomeDirectory()) -> [String] {
        ["/Applications/DeepSeek Harness.app", "\(home)/Applications/DeepSeek Harness.app"]
            .map { "\($0)/Contents/Resources/runtime/cli/bin/dsh" }
    }

    public static func bundledCodexPaths(home: String = NSHomeDirectory()) -> [String] {
        let apps = ["/Applications/ChatGPT.app", "\(home)/Applications/ChatGPT.app",
                    "/Applications/Codex.app", "\(home)/Applications/Codex.app"]
        return apps.flatMap { app in
            ["\(app)/Contents/Resources/codex-cli/bin/codex",
             "\(app)/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
             "\(app)/Contents/Resources/codex"]
        }
    }

    /// Claude Desktop installs an independent, versioned Claude Code executable
    /// after its Code tab has been used. The location is intentionally distinct
    /// from /Applications/Claude.app, which is the Electron GUI, not a CLI.
    /// Use the latest numeric version and re-resolve on each invocation, because
    /// the desktop updater can replace/remove a version directory.
    public static func bundledClaudePaths(home: String = NSHomeDirectory(),
                                           fileManager: FileManager = .default) -> [String] {
        let parent = (home as NSString).appendingPathComponent("Library/Application Support/Claude/claude-code")
        guard let entries = try? fileManager.contentsOfDirectory(atPath: parent) else { return [] }
        func version(_ name: String) -> [Int]? {
            let pieces = name.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count >= 2, pieces.count <= 4,
                  pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
            let nums = pieces.compactMap { Int($0) }
            return nums.count == pieces.count ? nums : nil
        }
        let ordered = entries.compactMap { name -> (String, [Int])? in
            guard let parsed = version(name) else { return nil }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: (parent as NSString).appendingPathComponent(name),
                                         isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return (name, parsed)
        }.sorted { a, b in
            for index in 0..<max(a.1.count, b.1.count) {
                let left = index < a.1.count ? a.1[index] : 0
                let right = index < b.1.count ? b.1[index] : 0
                if left != right { return left > right }
            }
            return a.0 > b.0
        }
        return ordered.flatMap { name, _ in
            let base = (parent as NSString).appendingPathComponent(name)
            // Newer desktop builds add a content-hash level:
            // <version>/<hash>/claude.app. Prefer hashes the updater marked `.verified`.
            let hashes = ((try? fileManager.contentsOfDirectory(atPath: base)) ?? []).filter { hash in
                var isDirectory: ObjCBool = false
                return !hash.isEmpty && hash.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
                    && fileManager.fileExists(atPath: (base as NSString).appendingPathComponent(hash),
                                              isDirectory: &isDirectory) && isDirectory.boolValue
            }.sorted { a, b in
                let verifiedA = fileManager.fileExists(atPath: "\(base)/\(a)/.verified")
                let verifiedB = fileManager.fileExists(atPath: "\(base)/\(b)/.verified")
                return verifiedA != verifiedB ? verifiedA : a < b
            }
            return hashes.map { "\(base)/\($0)/claude.app/Contents/MacOS/claude" }
                + ["\(base)/claude.app/Contents/MacOS/claude", "\(base)/claude"]
        }
    }

    public static func resolveExecutable(agent: Executor, settings: NativeSettings,
                                         environment: [String: String] = ProcessInfo.processInfo.environment,
                                         home: String = NSHomeDirectory()) throws -> URL {
        let configured = settings.configuredPath(for: agent).trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates: [String]
        if !configured.isEmpty {
            let expanded = (configured as NSString).expandingTildeInPath
            // A Finder path to CodexCLI.app is a bundle directory, not executable.
            // Resolve only this known official CLI bundle naming convention.
            if agent == .codex && expanded.hasSuffix("/CodexCLI.app") {
                candidates = [expanded + "/Contents/MacOS/codex"]
            } else if agent == .zcode && expanded.hasSuffix(".app") {
                candidates = [expanded + "/Contents/MacOS/ZCode"]
            } else if agent == .claude && (expanded.hasSuffix("/claude.app") || expanded.hasSuffix("/ClaudeCode.app")) {
                candidates = [expanded + "/Contents/MacOS/claude"]
            } else {
                candidates = [expanded]
            }
        } else {
            let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            let homeDirs = ["\(home)/.local/bin", "\(home)/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin"]
            let bundled: [String]
            switch agent {
            case .codex: bundled = bundledCodexPaths(home: home)
            case .claude: bundled = bundledClaudePaths(home: home)
            case .deepseek: bundled = bundledDeepSeekPaths(home: home)
            case .antigravity: bundled = [] // installed on its own, in ~/.local/bin
            case .zcode: bundled = ZCode.appCandidates(home: home)
            }
            candidates = bundled + (path + fallbackPATH + homeDirs).map {
                ($0 as NSString).appendingPathComponent(agent.executableName)
            }
        }
        for candidate in candidates {
            let expanded = (candidate as NSString).expandingTildeInPath
            let absolute = URL(fileURLWithPath: expanded).standardizedFileURL
            if FileManager.default.isExecutableFile(atPath: absolute.path) &&
                !((try? absolute.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? true) {
                let resolved = absolute.resolvingSymlinksInPath()
                try ArchitectureGuard.verifyDirectExecutable(resolved)
                return resolved
            }
        }
        throw NativeCLIError.executableMissing(agent.executableName)
    }

    /// `shielded`: the original folder a copied run works from. Claude is denied reading it
    /// (Read tool and, inside the sandbox, Bash): it holds the files the copy filtered out.
    public static func arguments(for agent: Executor, access: ExecutionAccess = .readOnly,
                                 options: CLIRunOptions = CLIRunOptions(), patch: String? = nil,
                                 shielded: String? = nil) -> [String] {
        switch agent {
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
            // What Claude must not read: the original a copy came from, or what a
            // command room worker is shielded from around its WIP area.
            let hidden = access == .stagedWrite ? [] : access == .inPlace ? options.worker?.shielded ?? []
                : shielded.map { [$0] } ?? []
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
                let shell = !hidden.contains(where: hasGlobCharacters)
                claude += ["--tools", shell ? "Bash,Read,Edit,Write,Glob,Grep" : "Read,Edit,Write,Glob,Grep",
                           "--permission-mode", "acceptEdits"]
            }
            if access != .readOnly, let settings = claudeSettings(sandbox: access == .scratch || access == .inPlace,
                                                                  shielded: hidden) {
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

    static func claudeSettings(sandbox: Bool, shielded: [String]) -> String? {
        var settings: [String: Any] = [:]
        if sandbox {
            settings["sandbox"] = ["enabled": true, "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false]
        }
        var deny: [String] = []
        for shielded in shielded where shielded.hasPrefix("/") && shielded.count > 1 {
            // "//" marks an absolute path in a permission rule. Glob characters are escaped:
            // that keeps the Read, Grep and Glob tools out (verified with "odd[1]{x}"), but the
            // sandbox still reads them as a pattern and lets Bash in, hence no shell then.
            let trimmed = shielded.hasSuffix("/") ? String(shielded.dropLast()) : shielded
            let path = trimmed.reduce(into: "") { out, character in
                if globCharacters.contains(character) { out.append("\\") }
                out.append(character)
            }
            deny += ["Read(/\(path))", "Read(/\(path)/**)"]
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
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw NativeCLIError.invalidWorkspace(path)
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}
