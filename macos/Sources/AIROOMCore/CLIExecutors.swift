import Foundation

/// The host composes one set per runner. The stable-copy pool is scoped to
/// that runner; no request-specific files or credentials are shared.
package struct CLIExecutors {
    let codex: CodexAppServerRunner
    let resolve: (Executor, NativeSettings) throws -> URL
    private enum Route { case appServer, staged(any StagedCLI) }
    private let select: (Executor) throws -> Route

    package init(pdfRenderer: any PDFPageRendering, inspector: any AttachmentInspecting) {
        self.init(codex: CodexAppServerRunner(renderer: pdfRenderer), zcode: ZCodeCLI(inspector: inspector))
    }

    init(codex: CodexAppServerRunner, stream: CLIStream = .system, zcode: ZCodeCLI,
         resolve: @escaping (Executor, NativeSettings) throws -> URL = { try CommandPlan.resolveExecutable(agent: $0, settings: $1) }) {
        self.codex = codex
        self.resolve = resolve
        let deepSeek = DeepSeekCLI(stream: stream)
        select = { executor in
            switch executor {
            case .codex: return .appServer // Native asynchronous App Server, with its own staging.
            case .claude: return .staged(ClaudeCLI(stream: stream))
            case .antigravity: return .staged(AntigravityCLI(stream: stream))
            case .deepseek: return .staged(deepSeek)
            case .zcode: return .staged(zcode)
            case .unavailable: throw NativeCLIError.executableMissing(executor.rawValue)
            }
        }
    }

    func run(_ executor: Executor, _ attempt: CLIAttempt) async throws -> CLIRunResult {
        guard case .staged(let backend) = try select(executor) else {
            return try await codex.runDetailed(cancellation: attempt.cancellation, binary: attempt.binary,
                                               cwd: attempt.cwd, prompt: attempt.prompt, access: attempt.access,
                                               options: attempt.options, delivered: attempt.delivered, onUpdate: attempt.onUpdate)
        }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try attempt.staged(backend) })
            }
        }
    }
}

protocol StagedCLI: Sendable {
    var agent: Executor { get }
    func copy(for attempt: CLIAttempt) -> CLICopy
    func run(_ attempt: CLIAttempt, in folder: URL) throws -> CLIRunResult
}

extension StagedCLI {
    func copy(for attempt: CLIAttempt) -> CLICopy { CLICopy() }
}

/// A filtered copy reduces accidental inclusion of private files. This
/// isn't an OS sandbox. The lease covers preparation failures as well.
struct CLICopy {
    private let storage: URL
    private let id: UUID
    private let release: () -> Void

    init(name: String = "airoom-readonly-\(UUID())", id: UUID = UUID(), clear: Bool = false, release: @escaping () -> Void = {}) {
        storage = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        if clear { try? FileManager.default.removeItem(at: storage) }
        self.id = id
        self.release = release
    }

    func prepare(source: URL, cancellation: CLIRunCancellation) throws -> URL {
        try WorkspaceStaging(storage: storage).prepare(id: id, source: source, checkCancellation: cancellation.check)
    }

    func remove() {
        try? FileManager.default.removeItem(at: storage)
        release()
    }
}

private final class DeepSeekCLI: StagedCLI, @unchecked Sendable {
    let agent = Executor.deepseek
    private let stream: CLIStream

    init(stream: CLIStream) { self.stream = stream }

    private let lock = NSLock()
    private var active: Set<String> = []

    func copy(for attempt: CLIAttempt) -> CLICopy {
        let key = DeepSeekHarness.copyKey(member: attempt.member, folder: attempt.cwd)
        guard lock.withLock({ active.insert(key).inserted }) else { return CLICopy() }
        return CLICopy(name: "airoom-readonly-dsh-\(key)", id: DeepSeekHarness.stableCopyID, clear: true) { [self] in
            lock.withLock { _ = active.remove(key) }
        }
    }

    func run(_ attempt: CLIAttempt, in folder: URL) throws -> CLIRunResult {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-dsh-\(UUID()).yml")
        try Data(DeepSeekHarness.patch(model: attempt.options.model).utf8).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        defer { try? FileManager.default.removeItem(at: file) }
        return try attempt.submit(agent, in: folder, input: Data(attempt.prompt.utf8),
                                  environment: DeepSeekHarness.environment(base: attempt.environment, access: attempt.access),
                                  patch: file, stream: stream)
    }
}

private struct AntigravityCLI: StagedCLI {
    let agent = Executor.antigravity
    let stream: CLIStream

    func run(_ attempt: CLIAttempt, in folder: URL) throws -> CLIRunResult {
        let input = try Antigravity.userMessage(prompt: attempt.prompt, attachments: attempt.options.attachments)
        // agy may access its temporary directory. Never grant the entire user's temp folder.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-agy-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        var environment = attempt.environment
        for key in ["TMPDIR", "TMP", "TEMP"] { environment[key] = temp.path }
        return try attempt.submit(agent, in: folder, input: input, environment: environment, stream: stream)
    }
}

private struct ClaudeCLI: StagedCLI {
    let agent = Executor.claude
    let stream: CLIStream

    func run(_ attempt: CLIAttempt, in folder: URL) throws -> CLIRunResult {
        let input = attempt.options.attachments.isEmpty ? Data(attempt.prompt.utf8)
            : try ClaudeStreamInput.userMessage(prompt: attempt.prompt, attachments: attempt.options.attachments)
        var environment = attempt.environment
        if attempt.access == .inPlace { environment.merge(attempt.options.worker?.environment ?? [:]) { $1 } }
        return try attempt.submit(agent, in: folder, input: input, environment: environment, stream: stream)
    }
}

struct ZCodeCLI: StagedCLI {
    let agent = Executor.zcode
    let turn: @Sendable (CLIAttempt, URL, ZCode.Auth) throws -> CLIRunResult
    var loadAuth: @Sendable (URL) -> ZCode.Auth? = { ZCode.loadAuth(appVersion: ZCode.appVersion(for: $0)) }
    var unreadable: @Sendable () -> Bool = { ZCode.hasUnreadableSignIn() }

    func run(_ attempt: CLIAttempt, in actualCWD: URL) throws -> CLIRunResult {
        let binary = attempt.binary
        guard let auth = loadAuth(binary) else {
            throw NativeCLIError.processFailed(unreadable()
                ? "ZCode 的登入改用新的加密格式（ZCode 4 起金鑰放在鑰匙圈），AIROOM 目前讀不了，ZCode 成員暫時不能用。"
                : "ZCode 尚未登入：請先在 ZCode 桌面版登入 Z.AI。")
        }
        return try turn(attempt, actualCWD, auth)
    }
}

extension ZCodeCLI {
    init(inspector: any AttachmentInspecting) {
        self.init(turn: { attempt, folder, auth in
            try ZCode.runTurn(inspector: inspector, executable: attempt.binary, auth: auth, prompt: attempt.prompt,
                              cwd: folder, options: attempt.options, access: attempt.access,
                              environment: attempt.environment, cancellation: attempt.cancellation,
                              delivered: attempt.delivered, onUpdate: attempt.onUpdate)
        })
    }
}
