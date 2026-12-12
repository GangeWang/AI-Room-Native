import Foundation

/// ZCode (GLM) runs headless through its own `zcode.cjs app-server`: a line protocol
/// on stdio (not JSON-RPC), driven the way the ZCode desktop app drives it. The
/// recipe was worked out on Windows (docs: windows/ZCODE-NOTES.md on PR #3).
///
/// Unlike the other programs, this needs AIROOM to hand the sign-in over: the
/// desktop keeps a ZCode token in `~/.zcode/v2/credentials.json`, and app-server
/// asks its host for it before each model request. AIROOM decrypts it in memory
/// for the run, passes it only to ZCode's own process over a pipe, and never
/// stores, logs or shows it.
public enum ZCode {
    /// The account provider of the owner's Z.AI Start Plan.
    public static let providerID = "account:zai-start-plan"
    public static let defaultModel = "GLM-5.3-Flash"
    public static let efforts = ["low", "medium", "high", "max"]
    static let fallbackModelIDs = ["GLM-5.3-Flash", "GLM-5.3", "GLM-5.2", "GLM-5-Turbo"]

    /// What a run needs from the desktop's shared state.
    public struct Auth: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let token: String
        public let deviceMid: String
        public let builtinFile: URL
        public let basedOnRevision: String
        public let modelIDs: [String]
        public let appVersion: String
        // Never print the token, even by accident.
        public var description: String { "ZCode.Auth(builtin: \(builtinFile.lastPathComponent), models: \(modelIDs.count))" }
        public var debugDescription: String { description }
    }

    // MARK: Install

    /// The desktop app, in /Applications or ~/Applications.
    public static func appCandidates(home: String = NSHomeDirectory()) -> [String] {
        ["/Applications/ZCode.app/Contents/MacOS/ZCode", "\(home)/Applications/ZCode.app/Contents/MacOS/ZCode"]
    }

    /// `ZCode.app/Contents/MacOS/ZCode` → `ZCode.app/Contents/Resources/glm/zcode.cjs`.
    public static func script(for executable: URL) -> URL {
        executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/glm/zcode.cjs")
    }

    /// What runs zcode.cjs. ZCode's own executable can (as Node, via ELECTRON_RUN_AS_NODE),
    /// but then app-server and each of the tool servers it starts (about six per turn)
    /// show up in the Dock as separate apps. A plain Node.js doesn't, so one is used
    /// when installed (v22 or newer); the desktop app's executable is the fallback.
    public struct Runtime: Equatable, Sendable {
        public let executable: URL
        public let isElectron: Bool
    }

    public static func nodeCandidates(home: String = NSHomeDirectory()) -> [String] {
        ["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.volta/bin/node", "\(home)/.local/bin/node"]
    }

    public static func runtime(app executable: URL, home: String = NSHomeDirectory(),
                               nodeVersion: (URL) -> String? = installedNodeVersion) -> Runtime {
        for path in nodeCandidates(home: home) where FileManager.default.isExecutableFile(atPath: path) {
            let node = URL(fileURLWithPath: path)
            if let version = nodeVersion(node), nodeMajor(version).map({ $0 >= 22 }) == true {
                return Runtime(executable: node, isElectron: false)
            }
        }
        return Runtime(executable: executable, isElectron: true)
    }

    /// "v26.13.0" → 26.
    static func nodeMajor(_ version: String) -> Int? {
        let digits = version.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "v" })
        return digits.split(separator: ".").first.flatMap { Int($0) }
    }

    public static func installedNodeVersion(_ node: URL) -> String? {
        let process = Process()
        process.executableURL = node
        process.arguments = ["--version"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return process.terminationStatus == 0 ? String(decoding: data.prefix(64), as: UTF8.self) : nil
    }

    /// The desktop build's version, which the plan gateway expects to see.
    public static func appVersion(for executable: URL) -> String {
        let plist = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        let info = (try? Data(contentsOf: plist)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
        return info?["CFBundleShortVersionString"] as? String ?? "3.17.2"
    }

    // MARK: Shared state

    static func v2(_ home: URL) -> URL { home.appendingPathComponent(".zcode/v2", isDirectory: true) }

    /// Whether the desktop has signed in here. Opens the token to be sure, then drops it.
    public static func isSignedIn(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  user: String = NSUserName()) -> Bool {
        loadAuth(home: home, user: user, appVersion: "") != nil
    }

    /// The desktop has a saved sign-in, but in an encryption format AIROOM can't open
    /// (ZCode 4 keeps its key in the Keychain: `enc:v2:os:`). Reads the format prefix only.
    public static func hasUnreadableSignIn(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let data = try? Data(contentsOf: v2(home).appendingPathComponent("credentials.json")),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sealed = record["zcodejwttoken"] as? String else { return false }
        return isUnreadableFormat(sealed)
    }

    /// An encrypted value in any format other than `enc:v1:`.
    static func isUnreadableFormat(_ value: String) -> Bool {
        value.hasPrefix("enc:") && !value.hasPrefix("enc:v1:")
    }

    /// Nil when the desktop has never signed in, or its files can't be read.
    public static func loadAuth(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                user: String = NSUserName(), appVersion: String) -> Auth? {
        let dir = v2(home)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("credentials.json")),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sealed = record["zcodejwttoken"] as? String,
              let token = try? decrypt(sealed, home: home.path, user: user),
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let builtin = newestBuiltinFile(v2: dir),
              let basedOn = try? basedOnRevision(builtin) else { return nil }
        let telemetry = (try? Data(contentsOf: dir.appendingPathComponent("telemetry-state.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let models = builtinModelIDs(builtin, provider: providerID) ?? fallbackModelIDs
        return Auth(token: token, deviceMid: telemetry?["deviceMid"] as? String ?? "", builtinFile: builtin,
                    basedOnRevision: basedOn, modelIDs: models.isEmpty ? fallbackModelIDs : models, appVersion: appVersion)
    }

    /// The models of the plan, read from the builtin provider config (no sign-in needed).
    public static func modelChoices(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ModelChoice] {
        let ids = newestBuiltinFile(v2: v2(home)).flatMap { builtinModelIDs($0, provider: providerID) } ?? fallbackModelIDs
        return (ids.isEmpty ? fallbackModelIDs : ids).map { ModelChoice(id: $0, title: $0, efforts: efforts, isDefault: $0 == defaultModel) }
    }

    /// The newest builtin provider config the desktop downloaded:
    /// `~/.zcode/v2/runtime/provider/<platform>/<version>/endpoint-*/zcode-builtin.json`.
    static func newestBuiltinFile(v2: URL) -> URL? {
        let root = v2.appendingPathComponent("runtime/provider", isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        var best: (URL, Date)?
        for case let file as URL in walker where file.lastPathComponent == "zcode-builtin.json" {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if best == nil || date > best!.1 { best = (file, date) }
        }
        return best?.0
    }

    /// `zcode-builtin:<revision>:<sha256 of the file's full path>`: the registry drops
    /// a pushed account config whose basedOn doesn't match the file it loaded.
    static func basedOnRevision(_ file: URL) throws -> String {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let revision = (object?["revision"] as? NSNumber)?.intValue ?? 0
        return "zcode-builtin:\(revision):\(sha256Hex(Data(file.standardizedFileURL.path.utf8)))"
    }

    static func builtinModelIDs(_ file: URL, provider: String) -> [String]? {
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rules = ((object["config"] as? [String: Any])?["providerConfigRules"] as? [String: Any])?["providerRules"] as? [[String: Any]],
              let rule = rules.first(where: { $0["providerId"] as? String == provider }),
              let ids = (rule["config"] as? [String: Any])?["builtinModelIds"] as? [String] else { return nil }
        return ids.filter { !$0.isEmpty }
    }

    // MARK: Guards

    /// Network tools are switched off for every turn: ZCode's read-only "plan" mode would
    /// otherwise let a member fetch or search the web, and reads there are not limited to
    /// the workspace, so a read file could leave the machine. ZCode drops these tools from
    /// the turn (session/send `toolDenylist`, which ZCode turns into the turn's tool disallowlist,
    /// matched by tool name).
    public static let disallowedTools = ["WebFetch", "WebSearch"]

    /// The answer to `interaction/requestProviderRuntimeHeaders`. The Z.AI token goes only to
    /// the plan this member runs on; a request naming any other provider (or a model
    /// selection for another provider) is refused, so the token never reaches another endpoint.
    static func runtimeHeadersAnswer(params: [String: Any], token: String) -> [String: Any] {
        let provider = params["providerId"] as? String
        let selected = (params["modelSelection"] as? [String: Any])?["providerId"] as? String
        guard provider == providerID, selected == nil || selected == providerID, !token.isEmpty else {
            return ["headersApplied": false, "errorMessage": "AIROOM 只把 Z.AI 權杖交給 \(providerID)。"]
        }
        return ["headersApplied": true, "requestAuth": ["apiKey": token, "headers": ["Authorization": "Bearer \(token)"]]]
    }

    // MARK: Access

    /// Read-only tasks run in ZCode's read-only "plan" mode. Writing tasks run in "build",
    /// where every change asks its host first: ZCode's own "edit" mode would apply edits
    /// to any path the owner can write, far outside the member's folder.
    public static func mode(for access: ExecutionAccess) -> String { access.writes ? "build" : "plan" }

    /// AIROOM's answer to a ZCode permission request. Only the two file tools are ever
    /// allowed, only in a writing task, and only for a path inside the workspace.
    /// Shell commands, MCP tools and everything else are refused.
    static func allows(tool: String, input: [String: Any], workspace: URL, access: ExecutionAccess) -> Bool {
        guard access.writes, tool == "Write" || tool == "Edit",
              let path = input["file_path"] as? String else { return false }
        return isWritable(path, in: workspace)
    }

    /// Inside the workspace, with no symlink on the way (a link could point anywhere,
    /// even one whose target doesn't exist yet) and no hidden file or folder: a
    /// `.zcode`, `.claude-plugin` or `.git` written by the model could grant it more
    /// on its next turn.
    static func isWritable(_ path: String, in workspace: URL) -> Bool {
        guard !path.isEmpty, !path.contains("\0") else { return false }
        let target = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : workspace.appendingPathComponent(path))
            .standardizedFileURL.pathComponents
        let roots = [workspace.standardizedFileURL, workspace.resolvingSymlinksInPath().standardizedFileURL].map(\.pathComponents)
        guard let root = roots.first(where: { target.count > $0.count && Array(target.prefix($0.count)) == $0 }) else { return false }
        var current = URL(fileURLWithPath: NSString.path(withComponents: root))
        for component in target.dropFirst(root.count) {
            guard !component.hasPrefix(".") else { return false }
            current.appendPathComponent(component)
            // attributesOfItem doesn't follow links, so a dangling link is still seen.
            if let type = (try? FileManager.default.attributesOfItem(atPath: current.path))?[.type] as? FileAttributeType,
               type == .typeSymbolicLink { return false }
        }
        return true
    }

    // MARK: Turn messages

    /// The reply of the turn, read from the message list (this server build never sends
    /// `turn.completed`). Only assistant messages created after the turn's own user
    /// message count, and only the LAST one decides whether the turn is done: a
    /// narration before tool calls is not the reply and must not end the turn early.
    /// A reply takes two shapes: plain text, or (ZCode's plan mode) the plan handed to
    /// the ExitPlanMode tool call with no text at all. A handed plan outranks the
    /// narration that follows it.
    static func turnResult(_ snapshot: [String: Any]) -> (done: Bool, text: String) {
        let messages = snapshot["messages"] as? [[String: Any]] ?? []
        func created(_ info: [String: Any]?) -> Int64? { ((info?["time"] as? [String: Any])?["created"] as? NSNumber)?.int64Value }
        var lastUser = Int64.min
        for message in messages {
            let info = message["info"] as? [String: Any]
            if info?["role"] as? String == "user", let at = created(info) { lastUser = max(lastUser, at) }
        }
        var final: [String: Any]?
        var plan: String?
        for message in messages {
            guard let info = message["info"] as? [String: Any], info["role"] as? String == "assistant",
                  (created(info) ?? .min) > lastUser else { continue }
            final = message
            if let handed = toolPlan(message), !handed.isEmpty { plan = handed }
        }
        guard let final else { return (false, "") }
        let body = textParts(final)
        let completed = ((final["info"] as? [String: Any])?["time"] as? [String: Any])?["completed"] is NSNumber
        guard completed else { return (false, body) }
        if let plan { return (true, plan) }
        return (!body.isEmpty, body)
    }

    /// The plan a plan-mode model hands to ExitPlanMode. Tool parts are named
    /// `tool-<name>` (other shapes carry `toolName`); the plan travels as the call's
    /// `input.plan`, or sits on the part itself.
    static func toolPlan(_ message: [String: Any]) -> String? {
        for part in message["parts"] as? [[String: Any]] ?? [] {
            guard let kind = part["type"] as? String else { continue }
            guard kind.hasPrefix("tool-") || part["toolName"] as? String == "ExitPlanMode" else { continue }
            if let plan = (part["input"] as? [String: Any])?["plan"] as? String { return plan }
            if let plan = part["plan"] as? String { return plan }
        }
        return nil
    }

    static func textParts(_ message: [String: Any]) -> String {
        (message["parts"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
    }

    // MARK: Crypto

    static func sha256Hex(_ data: Data) -> String { ContentHash.sha256Hex(data) }
}

#if canImport(CryptoKit)
import CryptoKit

extension ZCode {
    /// Values are `enc:v1:<iv>.<tag>.<data>` (base64url), AES-256-GCM under
    /// sha256("zcode-credential-fallback:<platform>:<home>:<user>"), the key ZCode
    /// itself uses when no secret is configured. Plain values pass through. Any other
    /// `enc:` format is refused: passing it on would send ciphertext as the token.
    static func decrypt(_ value: String, home: String, user: String, platform: String = "darwin") throws -> String {
        guard !isUnreadableFormat(value) else { throw StateProtectionError.invalidCiphertext }
        guard value.hasPrefix("enc:v1:") else { return value }
        let parts = value.dropFirst("enc:v1:".count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let iv = base64URL(parts[0]), let tag = base64URL(parts[1]),
              let body = base64URL(parts[2]), iv.count == 12, tag.count == 16 else { throw StateProtectionError.invalidCiphertext }
        let key = SymmetricKey(data: ContentHash.sha256(Data("zcode-credential-fallback:\(platform):\(home):\(user)".utf8)))
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: body, tag: tag)
        guard let text = String(data: try AES.GCM.open(box, using: key), encoding: .utf8) else { throw StateProtectionError.invalidCiphertext }
        return text
    }

    /// For tests: seal a value the way ZCode does.
    static func encrypt(_ value: String, home: String, user: String, platform: String = "darwin") throws -> String {
        let key = SymmetricKey(data: ContentHash.sha256(Data("zcode-credential-fallback:\(platform):\(home):\(user)".utf8)))
        let box = try AES.GCM.seal(Data(value.utf8), using: key)
        func url(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "enc:v1:\(url(Data(box.nonce))).\(url(box.tag)).\(url(box.ciphertext))"
    }

    static func base64URL(_ text: Substring) -> Data? {
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        return Data(base64Encoded: value)
    }
}
#else
extension ZCode {
    static func decrypt(_ value: String, home: String, user: String, platform: String = "linux") throws -> String {
        throw StateProtectionError.encryptionUnavailable
    }
}
#endif
