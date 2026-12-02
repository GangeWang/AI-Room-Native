import CryptoKit
import Foundation

public enum PrivacyError: Error, LocalizedError {
    case sensitivePrompt
    case blockedPath(String)
    case unsafeExecutable(String)

    public var errorDescription: String? {
        switch self {
        case .sensitivePrompt: return "偵測到疑似 API Key、Token 或私鑰。請先移除機密資訊再送出。 / Possible credential detected in prompt."
        case .blockedPath(let name): return "禁止存取機密檔案：\(name) / Sensitive path blocked"
        case .unsafeExecutable(let name): return "執行檔來源無法驗證，拒絕執行：\(name)"
        }
    }
}

/// Why a file was left out of a work copy.
public enum WithholdReason: String, Codable, Sendable {
    /// A name or folder that holds keys or credentials (.env, id_rsa, .ssh…). Never released.
    case sensitivePath
    /// Text that looks like a credential.
    case secretContent
    /// Text too large to scan.
    case tooLargeToScan
    /// Dependencies, caches and editor state (node_modules, .venv, .idea…): noise, not secrets.
    case toolFolder
    /// The owner may release the file (by its content) to be copied anyway.
    public var releasable: Bool { self == .secretContent || self == .tooLargeToScan }
    public var title: String {
        switch self {
        case .sensitivePath: return "機密檔名或資料夾"
        case .secretContent: return "內容像金鑰或密碼"
        case .tooLargeToScan: return "太大無法檢查"
        case .toolFolder: return "相依套件或工具資料夾"
        }
    }
}

/// A file or folder a work copy left out, and why.
public struct WithheldFile: Codable, Hashable, Identifiable, Sendable {
    public var path: String
    public var reason: WithholdReason
    public var isDirectory: Bool
    /// Content digest, for releasable files.
    public var digest: String?
    public var id: String { path }
    public init(path: String, reason: WithholdReason, isDirectory: Bool = false, digest: String? = nil) {
        self.path = path; self.reason = reason; self.isDirectory = isDirectory; self.digest = digest
    }

    /// The line members get, so a review doesn't read a missing file as a clean one.
    public static func note(_ files: [WithheldFile], limit: Int = 40) -> String {
        guard !files.isEmpty else { return "" }
        let lines = files.prefix(limit).map { "- \($0.path)\($0.isDirectory ? "/" : "")（\($0.reason.title)）" }
        let more = files.count > limit ? "\n- ……另有 \(files.count - limit) 項" : ""
        return "下列檔案存在於原資料夾，但沒有放進你的副本（可能含機密）。不要假設它們沒有問題，也不要在副本裡建立同名檔案取代它們；需要時請說明你需要看什麼：\n"
            + lines.joined(separator: "\n") + more
    }
}

/// Content digests the owner released into work copies despite the content check.
/// Set from the saved settings; read wherever a copy is made.
public final class ReleasedFiles: @unchecked Sendable {
    public static let shared = ReleasedFiles()
    private let lock = NSLock()
    private var digests: Set<String> = []
    public init(_ digests: Set<String> = []) { self.digests = digests }
    public func replace(with next: Set<String>) { lock.lock(); digests = next; lock.unlock() }
    public func contains(_ digest: String) -> Bool { lock.lock(); defer { lock.unlock() }; return digests.contains(digest) }
}

/// A defense-in-depth guard, NOT a replacement for sandboxing or vendor CLI privacy controls.
public enum PrivacyGuard {
    private static let blockedDirectories: Set<String> = [
        ".git", ".ssh", ".gnupg", ".aws", ".azure", ".config/gcloud", ".kube", ".docker",
        ".npm", ".claude", ".codex", ".cursor", ".vscode", "secrets", "private", "credentials",
        "node_modules", ".env", ".venv", "venv", "__pycache__", ".idea"
    ]
    private static let blockedNames: Set<String> = [
        ".env", ".env.local", ".env.production", ".env.development", ".npmrc", ".netrc",
        ".pypirc", "id_rsa", "id_ed25519", "id_ecdsa", "known_hosts", "authorized_keys",
        "credentials.json", "auth.json", "secrets.json", "service-account.json", "service_account.json",
        "terraform.tfstate", "terraform.tfstate.backup", "keychain", "login.keychain-db"
    ]
    private static let blockedExtensions: Set<String> = ["pem", "p12", "pfx", "key", "jks", "keystore", "mobileprovision", "tfstate", "db", "sqlite", "sqlite3", "kdbx", "asc", "gpg"]
    /// Credentials by their own format: provider tokens, auth headers, private keys.
    /// These hold everywhere: prompts, replies, file contents.
    private static let tokenPatterns: [NSRegularExpression] = [
        #"(?i)\b(?:sk-(?:ant-|proj-)?[a-z0-9_-]{16,}|gh[opurs]_[a-z0-9_]{20,}|github_pat_[a-z0-9_]{20,}|xox[baprs]-[a-z0-9-]{15,}|AKIA[0-9A-Z]{16})\b"#,
        #"(?i)\b(?:Bearer|Basic)\s+[a-z0-9._~+/=-]{12,}"#,
        #"-----BEGIN (?:[A-Z ]+ )?PRIVATE KEY-----"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    /// A secret-named key given a literal value: a quoted string (`password = "hunter2hunter2"`,
    /// `"api_key": "…"`) or a .env line (`ACCESS_TOKEN=…` at the start of a line). Code that
    /// only passes such a value around (`let password = keychain.read()`) is not a match:
    /// the earlier rule took any 8 characters after the colon and withheld ordinary files.
    private static let assignmentPatterns: [NSRegularExpression] = [
        #"(?i)\b(?:api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|secret[_-]?key|auth[_-]?token|passw(?:or)?d)["']?\s*[:=]\s*["'][^"'\s]{8,}["']"#,
        #"(?m)^[ \t]*(?:export[ \t]+)?[A-Z0-9_]*(?:API_KEY|ACCESS_TOKEN|REFRESH_TOKEN|CLIENT_SECRET|SECRET_KEY|AUTH_TOKEN|PASSWORD)[ \t]*=[ \t]*["']?[^\s"']{8,}"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    /// The broad rule (any value after the key), only for configuration files, where a
    /// secret-named key with a value is the secret itself.
    private static let configPatterns: [NSRegularExpression] = [
        #"(?i)\b(?:API_KEY|ACCESS_TOKEN|REFRESH_TOKEN|CLIENT_SECRET|SECRET_KEY|PASSWORD|AUTH_TOKEN)["']?\s*[:=]\s*['\"]?[^\s'"]{8,}"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    private static let secretPatterns = tokenPatterns + assignmentPatterns
    private static let configExtensions: Set<String> = ["env", "ini", "yaml", "yml", "toml", "json", "properties", "conf", "cfg",
                                                        "config", "plist", "xcconfig"]

    private static let toolFolders: Set<String> = ["node_modules", ".venv", "venv", "__pycache__", ".idea", ".vscode", ".npm"]
    /// Why a blocked path is blocked: a tool folder, or something that may hold secrets.
    public static func blockReason(relativePath: String) -> WithholdReason {
        let last = (relativePath as NSString).lastPathComponent.lowercased()
        return toolFolders.contains(last) ? .toolFolder : .sensitivePath
    }

    public static func blocked(relativePath: String) -> Bool {
        let normalized = relativePath.replacingOccurrences(of: "\\", with: "/").lowercased()
        let components = normalized.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return false }
        for (index, part) in components.enumerated() {
            if blockedNames.contains(part) || blockedDirectories.contains(part) { return true }
            if part.hasPrefix(".env.") || part.hasSuffix(".secret") || part.hasSuffix(".secrets") { return true }
            if blockedExtensions.contains((part as NSString).pathExtension) { return true }
            if index > 0 && part == "config" && components[index - 1] == ".config" && index + 1 < components.count && components[index + 1] == "gcloud" { return true }
        }
        return false
    }

    private static let scannableText: Set<String> = ["txt", "md", "json", "yaml", "yml", "toml", "ini", "xml", "swift", "ts", "tsx", "js", "jsx", "py", "rb", "rs", "go", "c", "h", "cpp", "hpp", "java", "kt", "kts", "sh", "zsh", "env", "sql", "css", "html", "gradle", "properties", "conf", "cfg", "config", "plist", "xcconfig", "m", "mm", "cs", "php"]
    /// Text up to this size is scanned; larger text files can't be vouched for.
    public static let scanLimit = 8 * 1_048_576

    /// Why a file must not go into a vendor CLI work copy, judged by its content; nil when
    /// it may. Unknown large text is not considered safe just because its name looks innocent.
    public static func contentVerdict(of file: URL, size: Int) -> WithholdReason? {
        let ext = file.pathExtension.lowercased()
        if size > scanLimit { return scannableText.contains(ext) ? .tooLargeToScan : nil }
        guard let data = try? Data(contentsOf: file), !data.contains(0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        if containsSecrets(text) { return .secretContent }
        if configExtensions.contains(ext) || file.lastPathComponent.lowercased().hasPrefix(".env"),
           matches(configPatterns, text) { return .secretContent }
        return nil
    }

    /// A credential by its own format (token, auth header, private key). Used where a file
    /// a member wrote is checked before write-back: there the softer rules would trip over
    /// files the owner released, or edits to them.
    public static func containsCredential(of file: URL, size: Int) -> Bool {
        guard size <= scanLimit, let data = try? Data(contentsOf: file), !data.contains(0),
              let text = String(data: data, encoding: .utf8) else { return false }
        return matches(tokenPatterns, text)
    }

    /// SHA-256 of a file's bytes, read in chunks. Releases are keyed by it, so a released
    /// file stops being released as soon as its content changes.
    public static func digest(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            // nil (or empty) is the end of the file; only a thrown error is a failure.
            while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        } catch { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func matches(_ patterns: [NSRegularExpression], _ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    public static func containsSecrets(_ text: String) -> Bool { matches(secretPatterns, text) }

    public static func validatePrompt(_ text: String) throws {
        if containsSecrets(text) { throw PrivacyError.sensitivePrompt }
    }

    public static func redact(_ text: String) -> String {
        var value = text
        for expression in secretPatterns {
            value = expression.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value), withTemplate: "[REDACTED]")
        }
        return value
    }

    /// Explicit allowlist: do not inherit API keys, cookies, cloud credentials, SSH agents,
    /// DYLD injections, NODE_OPTIONS or host-app session tokens into agent processes.
    public static func cliEnvironment(
        from source: [String: String], executable: URL, home: String = NSHomeDirectory()
    ) -> [String: String] {
        let allowed = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "TERM", "NO_COLOR"]
        var env = source.filter { allowed.contains($0.key) }
        env["HOME"] = source["HOME"] ?? home
        env["PATH"] = ([executable.deletingLastPathComponent().path] + CommandPlan.fallbackPATH).joined(separator: ":")
        env["AIROOM_CLAUDE_DEBUG"] = "0" // Native app never enables upstream debug capture.
        // Claude Code run outside the Claude app self-updates by installing a standalone
        // copy into ~/.local. AIROOM only uses the app-bundled one, so keep it from doing that.
        // Set for every executor: only Claude Code reads it, and the source cannot override it.
        env["DISABLE_AUTOUPDATER"] = "1"
        return env
    }
}
