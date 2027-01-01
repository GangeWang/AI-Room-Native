import Foundation
#if os(Windows)
import AIROOMFiles
import AIROOMProcesses
#endif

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

    init(codex: CodexAppServerRunner, stream: CLIStream = .system, zcode: ZCodeCLI, deepSeekTemporary: URL? = nil,
         resolve: @escaping (Executor, NativeSettings) throws -> URL = { try CommandPlan.resolveExecutable(agent: $0, settings: $1) }) {
        self.codex = codex
        self.resolve = resolve
        let deepSeek = DeepSeekCLI(stream: stream, temporary: deepSeekTemporary)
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
    func copy(for attempt: CLIAttempt) throws -> CLICopy
    func run(_ attempt: CLIAttempt, in folder: URL) throws -> CLIRunResult
}

extension StagedCLI {
    func copy(for attempt: CLIAttempt) -> CLICopy { CLICopy() }
}

/// A filtered copy reduces accidental inclusion of private files. This
/// isn't an OS sandbox. The lease covers preparation failures as well.
final class CLICopy {
    let storage: URL
    private let id: UUID
    private let release: () -> Void
    #if os(Windows)
    private let compact: Bool
    private let isDeepSeek: Bool
    let rememberSession: (String) -> Bool
    private var owned: TransactionFiles.Entry?
    private var lease: WindowsDeepSeekLeases.Claim?
    #endif

    init(temporary: URL = FileManager.default.temporaryDirectory, deepSeekKey: String? = nil,
         alternate: UInt32 = 0, rememberSession: @escaping (String) -> Bool = { _ in true },
         release: @escaping () -> Void = {}) {
        let id = deepSeekKey == nil ? UUID() : DeepSeekHarness.stableCopyID
        let previous = deepSeekKey.map { "airoom-readonly-dsh-\($0)" }
        #if os(Windows)
        // dsh binds a saved session to its original directory. Keep the entire old path
        // whenever Windows could have started a session there, not just its hash.
        self.rememberSession = rememberSession
        isDeepSeek = deepSeekKey != nil
        if alternate > 0, let deepSeekKey {
            compact = true
            // Old names are part of dsh's session identity. Keep extra slots
            // short even when their random numeric key has ten digits.
            let name = alternate <= 16 ? "ad\(alternate)-\(deepSeekKey)"
                : "ax-" + ContentHash.hex(ContentHash.sha256(Data("\(alternate):\(deepSeekKey)".utf8)).prefix(8))
            storage = temporary.appendingPathComponent(name, isDirectory: true)
        } else if let previous, WindowsWorkingDirectoryLimit(temporary.appendingPathComponent(previous)
            .appendingPathComponent(id.uuidString).appendingPathComponent("work")) == nil {
            compact = false
            storage = temporary.appendingPathComponent(previous, isDirectory: true)
        } else {
            compact = true
            let name = deepSeekKey.map { "ad-\($0)" } ?? "ar-" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20))
            storage = temporary.appendingPathComponent(name, isDirectory: true)
        }
        #else
        storage = temporary.appendingPathComponent(previous ?? "airoom-readonly-\(UUID())", isDirectory: true)
        if deepSeekKey != nil { try? FileManager.default.removeItem(at: storage) }
        #endif
        self.id = id
        self.release = release
    }

    #if os(Windows)
    /// Never adopt a directory that another process or an interrupted request left behind.
    func reserve(source: URL, cancellation: CLIRunCancellation, lease: WindowsDeepSeekLeases.Claim? = nil) throws -> Bool {
        try cancellation.check()
        let files = TransactionFiles()
        guard try files.entry(at: storage) == nil else { return false }
        let copies = WorkspaceCopies()
        let staging = WorkspaceStaging(reading: storage, copies: copies, shortNames: compact)
        try WindowsCopyBudget.check(directory: staging.workingDirectory(id))
        guard !copies.overlaps(source, storage) else { throw WorkspaceError.unsafeFile(FailureNote.copyInsideProject.text()) }
        do {
            if let lease, let entry = lease.place() {
                owned = entry
                self.lease = lease
            } else {
                // Held until its identity is known, so this can only be the folder made here.
                let folder = try WindowsNewDirectory(storage)
                defer { folder.close() }
                guard let entry = try files.entry(at: storage), folder.stamp.matches(entry) else { throw WorkspaceError.unsafeFile(storage.path) }
                try folder.keep()
                owned = entry
            }
        } catch {
            if try files.entry(at: storage) != nil { return false }
            throw error
        }
        return true
    }
    #endif

    func prepare(source: URL, cancellation: CLIRunCancellation) throws -> URL {
        #if os(Windows)
        if owned == nil, try !reserve(source: source, cancellation: cancellation) {
            throw WorkspaceError.unsafeFile(storage.path)
        }
        guard let owned, try TransactionFiles().entry(at: storage) == owned else { throw WorkspaceError.unsafeFile(storage.path) }
        // dsh can read long children in both the original and alternate folders.
        // reserve() always enforces the process working directory limit.
        let staging = WorkspaceStaging(reading: storage, copies: WorkspaceCopies(), shortNames: compact)
        return try staging.prepareChecked(id: id, source: source, checkCancellation: cancellation.check,
                                          checkChildPaths: !isDeepSeek)
        #else
        return try WorkspaceStaging(storage: storage).prepare(id: id, source: source, checkCancellation: cancellation.check)
        #endif
    }

    func remove() {
        #if os(Windows)
        // Only release a root that this request created, including on cancellation.
        if let lease { lease.removeFolder() }
        else if let owned, (try? TransactionFiles().entry(at: storage)) == owned { try? WorkspaceCopies().remove(storage) }
        owned = nil
        // Keeps the record of a copy that could not be removed completely.
        lease?.end()
        lease = nil
        #else
        try? FileManager.default.removeItem(at: storage)
        #endif
        release()
    }
}

private final class DeepSeekCLI: StagedCLI, @unchecked Sendable {
    let agent = Executor.deepseek
    private let stream: CLIStream

    #if os(Windows)
    private let copies: WindowsDeepSeekCopies
    #else
    private let lock = NSLock()
    private var active: Set<String> = []
    #endif

    init(stream: CLIStream, temporary: URL?) {
        self.stream = stream
        #if os(Windows)
        copies = WindowsDeepSeekCopies(temporary: temporary ?? FileManager.default.temporaryDirectory)
        #endif
    }

    func copy(for attempt: CLIAttempt) throws -> CLICopy {
        #if os(Windows)
        return try copies.reserve(for: attempt)
        #else
        let key = DeepSeekHarness.copyKey(member: attempt.member, folder: attempt.cwd)
        guard lock.withLock({ active.insert(key).inserted }) else { return CLICopy() }
        return CLICopy(deepSeekKey: key, release: { [self] in
            lock.withLock { _ = active.remove(key) }
        })
        #endif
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
                ? FailureNote.zcodeSignInUnsupported.text()
                : FailureNote.zcodeSignedOut.text())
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
