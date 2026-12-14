import Foundation

/// One-shot, read-only CLI bridge. Does not depend on Electron, Node, a shell, or CLI internals.
/// It intentionally does not claim equivalence to AIROOM's original persistent sessions.
private final class ProtectedBytes {
    private let lock = NSLock()
    private var data = Data()
    func store(_ next: Data) { lock.lock(); data = next; lock.unlock() }
    func snapshot() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// Writes a run's stdin on its own thread, then closes it.
final class StdinWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let input: Data
    private let group = DispatchGroup()
    private let lock = NSLock()
    private let shouldWrite: @Sendable () -> Bool
    private let onWritten: @Sendable () -> Void
    private var succeeded = false
    init(handle: FileHandle, input: Data, shouldWrite: @escaping @Sendable () -> Bool = { true },
         onWritten: @escaping @Sendable () -> Void) {
        self.handle = handle; self.input = input; self.shouldWrite = shouldWrite; self.onWritten = onWritten
    }

    func start() {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let ok = shouldWrite() && (try? handle.write(contentsOf: input)) != nil
            if ok { onWritten() }
            try? handle.close()
            lock.lock(); succeeded = ok; lock.unlock()
            group.leave()
        }
    }
    func wait() { group.wait() }
    /// The whole prompt reached the CLI.
    var wrote: Bool { lock.lock(); defer { lock.unlock() }; return succeeded }
}

/// Set once when a prompt actually reaches the CLI.
final class DeliveryFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    /// Returns true only for the first call.
    func set() -> Bool { lock.lock(); defer { lock.unlock() }; let first = !value; value = true; return first }
}

public final class CLIProcessRunner: CLIRunning {
    private let lock = NSLock()
    private let runs = CLIRunRegistry()
    private let codexServer: CodexAppServerRunner
    /// DeepSeek read-only copies in use (see runBlocking).
    private var stableCopies: Set<String> = []
    /// Receives one attempt, at most one delivered, then completed / notSent /
    /// unknown for every request. Called from background threads.
    public var observer: (@Sendable (MemberID, CallEvent) -> Void)?

    /// Each member's program, default model and effort (used where a call doesn't choose).
    private var memberDefaults: [MemberID: (executor: Executor, model: String, effort: String)] = [:]

    /// A CLI that exits before reading its prompt closes the pipe; with SIGPIPE ignored
    /// that write fails with EPIPE instead of killing AIROOM.
    package init(pdfRenderer: any PDFPageRendering) {
        codexServer = CodexAppServerRunner(renderer: pdfRenderer)
        _ = signal(SIGPIPE, SIG_IGN)
    }

    public func setDefaults(_ agent: MemberID, executor: Executor? = nil, model: String, effort: String) {
        lock.lock()
        memberDefaults[agent] = (executor ?? memberDefaults[agent]?.executor ?? agent.builtInExecutor ?? .claude, model, effort)
        lock.unlock()
    }

    private func defaults(for agent: MemberID) -> (executor: Executor, model: String, effort: String) {
        lock.lock(); defer { lock.unlock() }
        return memberDefaults[agent] ?? (agent.builtInExecutor ?? .claude, "", "")
    }

    /// The program a member runs on.
    public func executor(for agent: MemberID) -> Executor { defaults(for: agent).executor }

    /// The member's chosen model and effort ("" = the CLI's default).
    public func modelChoice(for agent: MemberID) -> (model: String, effort: String) {
        let member = defaults(for: agent)
        return (member.model, member.effort)
    }

    /// Like `run`, with per-topic model/effort, image/PDF attachments, and the
    /// model the CLI reported back.
    public func runDetailed(
        id: UUID = UUID(), agent: MemberID, prompt: String, settings: NativeSettings,
        fallbackWorkspace: URL, access: ExecutionAccess = .readOnly, options: CLIRunOptions = CLIRunOptions(),
        onUpdate: @escaping (String) -> Void
    ) async throws -> CLIRunResult {
        let cancellation = runs.reserve(id)
        defer { runs.finish(id) }
        return try await withTaskCancellationHandler {
            try cancellation.check()
            try Self.validate(prompt)
            let member = options.workerSelection ?? defaults(for: agent)
            var options = options.inheriting(model: member.model, effort: member.effort)
            do {
                return try await runObserved(cancellation: cancellation, agent: agent, prompt: prompt, settings: settings,
                                             fallbackWorkspace: fallbackWorkspace, access: access, options: options, onUpdate: onUpdate)
            } catch is SessionUnavailable {
                // The original request never reached the model. Reuse the same cancellation state.
                try cancellation.check()
                guard let plan = options.session, plan.resumeID != nil else { throw SessionUnavailable() }
                try Self.validate(plan.fallbackPrompt)
                options.session = SessionPlan(resumeID: nil, fallbackPrompt: plan.fallbackPrompt)
                return try await runObserved(cancellation: cancellation, agent: agent, prompt: plan.fallbackPrompt, settings: settings,
                                             fallbackWorkspace: fallbackWorkspace, access: access, options: options, onUpdate: onUpdate)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// Reserve before asynchronous preparation in the UI, so Stop can cancel work
    /// that is still preparing its prompt. runDetailed finishes the reservation.
    public func reserve(_ id: UUID) { _ = runs.reserve(id) }

    private static func validate(_ prompt: String) throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.count <= CLIRunOptions.promptLimit else {
            throw NativeCLIError.invalidPrompt
        }
        try PrivacyGuard.validatePrompt(prompt)
    }

    private func runObserved(cancellation: CLIRunCancellation, agent: MemberID, prompt: String, settings: NativeSettings,
                             fallbackWorkspace: URL, access: ExecutionAccess, options: CLIRunOptions,
                             onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        try cancellation.check()
        let observer = self.observer
        let flag = DeliveryFlag()
        observer?(agent, .attempt)
        let delivered: @Sendable () -> Void = { if flag.set() { observer?(agent, .delivered) } }
        do {
            var result = try await perform(cancellation: cancellation, agent: agent, prompt: prompt, settings: settings,
                                           fallbackWorkspace: fallbackWorkspace, access: access, options: options,
                                           delivered: delivered, onUpdate: onUpdate)
            try cancellation.check()
            result.resumed = options.session?.resumeID != nil
            observer?(agent, .completed)
            return result
        } catch is SessionUnavailable {
            observer?(agent, flag.isSet ? .notReached : .notSent) // the model was not reached
            throw SessionUnavailable()
        } catch {
            // Sent but unconfirmed is "unknown": it may have been processed.
            observer?(agent, flag.isSet ? .unknown : .notSent)
            try cancellation.check()
            throw error
        }
    }

    private func perform(cancellation: CLIRunCancellation, agent: MemberID, prompt: String, settings: NativeSettings,
                         fallbackWorkspace: URL, access: ExecutionAccess, options: CLIRunOptions,
                         delivered: @escaping @Sendable () -> Void,
                         onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        let executor = options.workerSelection?.executor ?? executor(for: agent)
        let binary = try CommandPlan.resolveExecutable(agent: executor, settings: settings)
        let cwd = try CommandPlan.workingDirectory(settings: settings, fallback: fallbackWorkspace)
        if executor == .codex {
            return try await codexServer.runDetailed(cancellation: cancellation, binary: binary, cwd: cwd, prompt: prompt,
                                                     access: access, options: options, delivered: delivered,
                                                     onUpdate: onUpdate)
        }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.runBlocking(cancellation: cancellation, agent: executor, member: agent, binary: binary, cwd: cwd, prompt: prompt, language: settings.language,
                                                      access: access, options: options, delivered: delivered,
                                                      onUpdate: onUpdate)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runBlocking(cancellation: CLIRunCancellation, agent: Executor, member: MemberID, binary: URL, cwd: URL, prompt: String,
                             language: InterfaceLanguage,
                             access: ExecutionAccess, options: CLIRunOptions, delivered: @escaping @Sendable () -> Void,
                             onUpdate: (String) -> Void) throws -> CLIRunResult {
        if !agent.acceptsFiles, let file = options.attachments.first {
            throw AttachmentError.filesNotSupported(file.attachment.fileName)
        }
        let process = Process()
        // Read-only prompts execute against a temporary sanitised work copy.
        // This reduces accidental inclusion of .env/SSH/cloud files; it is
        // NOT an OS sandbox and cannot prevent a CLI reading other home paths.
        var actualCWD = cwd
        var scratch: URL?
        var claimed: String?
        if !access.editsInPlace {
            // DSH resumes a session only from the folder it started in, so a DeepSeek
            // member's copy of a folder always lands at the same path (fresh contents
            // each run). If that path is busy, a one-off copy is used and the session restarts.
            if agent == .deepseek {
                let key = DeepSeekHarness.copyKey(member: member, folder: cwd)
                lock.lock()
                if !stableCopies.contains(key) { stableCopies.insert(key); claimed = key }
                lock.unlock()
            }
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent(claimed.map { "airoom-readonly-dsh-\($0)" } ?? "airoom-readonly-\(UUID().uuidString)", isDirectory: true)
            if claimed != nil { try? FileManager.default.removeItem(at: temporary) }
            scratch = temporary
            do {
                let copy = try WorkspaceStaging(storage: temporary)
                actualCWD = try copy.prepare(id: claimed == nil ? UUID() : DeepSeekHarness.stableCopyID, source: cwd, checkCancellation: cancellation.check)
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                if let claimed { lock.lock(); stableCopies.remove(claimed); lock.unlock() }
                throw error
            }
        }
        defer {
            if let scratch { try? FileManager.default.removeItem(at: scratch) }
            if let claimed { lock.lock(); stableCopies.remove(claimed); lock.unlock() }
        }
        try cancellation.check()
        if agent == .zcode {
            guard let auth = ZCode.loadAuth(appVersion: ZCode.appVersion(for: binary)) else {
                throw NativeCLIError.processFailed(ZCode.hasUnreadableSignIn()
                    ? "ZCode 的登入改用新的加密格式（ZCode 4 起金鑰放在鑰匙圈），AIROOM 目前讀不了，ZCode 成員暫時不能用。"
                    : "ZCode 尚未登入：請先在 ZCode 桌面版登入 Z.AI。")
            }
            return try ZCode.runTurn(executable: binary, auth: auth, prompt: prompt, cwd: actualCWD,
                                     options: options, access: access,
                                     environment: PrivacyGuard.cliEnvironment(from: ProcessInfo.processInfo.environment, executable: binary),
                                     cancellation: cancellation,
                                     delivered: delivered, onUpdate: onUpdate)
        }
        // DSH reads its model and credential settings from a per-run overlay file.
        var patch: URL?
        if agent == .deepseek {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-dsh-\(UUID().uuidString).yml")
            try Data(DeepSeekHarness.patch(model: options.model).utf8).write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            patch = file
        }
        defer { if let patch { try? FileManager.default.removeItem(at: patch) } }
        process.executableURL = binary
        // A copied run must not read the original either: it holds what the copy filtered out.
        process.arguments = CommandPlan.arguments(for: agent, access: access, options: options, patch: patch?.path,
                                                  shielded: access.editsInPlace ? nil : cwd.path)
        let input = agent == .antigravity ? try Antigravity.userMessage(prompt: prompt, attachments: options.attachments)
            : options.attachments.isEmpty ? Data(prompt.utf8)
            : try ClaudeStreamInput.userMessage(prompt: prompt, attachments: options.attachments)
        process.currentDirectoryURL = actualCWD
        var environment = PrivacyGuard.cliEnvironment(
            from: ProcessInfo.processInfo.environment, executable: binary)
        // agy can treat its temporary directory as accessible even outside the workspace.
        // Never designate the entire user's temp directory as scratch space for a turn.
        var agyTemp: URL?
        if agent == .antigravity {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-agy-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            agyTemp = folder
            for key in ["TMPDIR", "TMP", "TEMP"] { environment[key] = folder.path }
        }
        defer { if let agyTemp { try? FileManager.default.removeItem(at: agyTemp) } }
        if agent == .deepseek { environment = DeepSeekHarness.environment(base: environment, access: access) }
        // A command room worker's tool server reads its secret from the CLI's environment.
        if access == .inPlace, agent == .claude { environment.merge(options.worker?.environment ?? [:]) { $1 } }
        process.environment = environment
        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try cancellation.launch(process)
        defer {
            cancellation.detach()
            try? stdin.fileHandleForWriting.close()
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
        }
        let errorGroup = DispatchGroup()
        let errorOutput = ProtectedBytes()
        errorGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            errorOutput.store(Data(data.prefix(32_768)))
            errorGroup.leave()
        }
        // Prompt is transmitted through stdin, not as an argument visible to other processes.
        // Written alongside the reads, never before them: a prompt (or an attachment) larger
        // than the pipe buffer would otherwise wait on a CLI that is itself waiting for us to
        // read its output. The throwing write turns a CLI that already quit (EPIPE) into a
        // failed run; the old `write(_:)` raised an Objective-C exception that aborted the app.
        let writer = StdinWriter(handle: stdin.fileHandleForWriting, input: input,
                                 shouldWrite: { !cancellation.isCancelled }, onWritten: delivered)
        writer.start()

        var parser = CLIEventAccumulator(agent: agent)
        var buffer = Data()
        var stdoutReadError: Error?
        do {
            while let chunk = try stdout.fileHandleForReading.read(upToCount: 8_192), !chunk.isEmpty {
                buffer.append(chunk)
                while let idx = buffer.firstIndex(of: 0x0A) {
                    let bytes = buffer.prefix(upTo: idx)
                    buffer.removeSubrange(...idx)
                    let line = String(decoding: bytes, as: UTF8.self)
                    if let text = parser.consume(line: line) { onUpdate(PrivacyGuard.redact(text)) }
                }
                // Bound untrusted output if a program never emits a newline.
                if buffer.count > 4 * 1_024 * 1_024 {
                    stdoutReadError = NativeCLIError.processFailed("CLI 輸出單行過長，已停止執行")
                    process.terminate()
                    break
                }
            }
            if !buffer.isEmpty, let text = parser.consume(line: String(decoding: buffer, as: UTF8.self)) {
                onUpdate(PrivacyGuard.redact(text))
            }
        } catch {
            stdoutReadError = error
            if process.isRunning { process.terminate() }
        }
        process.waitUntilExit()
        errorGroup.wait()
        writer.wait()
        try cancellation.check()
        if let stdoutReadError { throw stdoutReadError }
        if process.terminationStatus != 0 || parser.failure != nil {
            let stderrText = String(decoding: errorOutput.snapshot(), as: UTF8.self)
            if let resumeID = options.session?.resumeID, parser.rejectedSession(resumeID, stderr: stderrText) {
                throw SessionUnavailable()
            }
            let message = parser.failure ?? stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NativeCLIError.processFailed("\(agent.rawValue) 執行失敗（exit \(process.terminationStatus)）：\(String(PrivacyGuard.redact(message).prefix(2_000)))")
        }
        // A turn ending without an answer may omit its id too. Only an explicit
        // pre-model rejection (above) can justify replaying history in this case.
        if parser.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if agent == .antigravity {
                throw NativeCLIError.geminiNoResponse(language)
            }
            throw NativeCLIError.noResponse(agent.rawValue)
        }
        if agent == .antigravity, Antigravity.lostConversation(resumeID: options.session?.resumeID, reported: parser.sessionID) {
            throw SessionUnavailable()
        }
        let model = parser.model ?? (agent == .deepseek ? (options.model.isEmpty ? DeepSeekHarness.defaultModel : options.model)
                                     : agent == .antigravity && !options.model.isEmpty ? options.model : nil)
        return CLIRunResult(text: PrivacyGuard.redact(parser.text), model: model, sessionID: parser.sessionID)
    }

    public func codexModels(settings: NativeSettings) async throws -> [ModelChoice] {
        try await codexServer.listModels(binary: CommandPlan.resolveExecutable(agent: .codex, settings: settings))
    }

    /// Asks Claude Code for its model catalog through the SDK `initialize`
    /// control request. No user message is sent and no tokens are spent.
    public func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] {
        let binary = try CommandPlan.resolveExecutable(agent: .antigravity, settings: settings)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let process = Process()
                    process.executableURL = binary
                    process.arguments = ["models"]
                    process.currentDirectoryURL = FileManager.default.temporaryDirectory
                    process.environment = PrivacyGuard.cliEnvironment(from: ProcessInfo.processInfo.environment, executable: binary)
                    let output = Pipe()
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    watchdog.cancel()
                    continuation.resume(returning: Antigravity.parseModels(String(decoding: data, as: UTF8.self)))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    public func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] {
        let binary = try CommandPlan.resolveExecutable(agent: .claude, settings: settings)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do { continuation.resume(returning: try Self.claudeModelsBlocking(binary: binary, timeout: timeout)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func claudeModelsBlocking(binary: URL, timeout: TimeInterval) throws -> [ModelChoice] {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["-p", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json",
                             "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.environment = PrivacyGuard.cliEnvironment(from: ProcessInfo.processInfo.environment, executable: binary)
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            output.fileHandleForReading.readabilityHandler = nil
        }
        let lines = LineCollector()
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            lines.append(chunk)
        }
        let requestID = UUID().uuidString
        let request: [String: Any] = ["type": "control_request", "request_id": requestID, "request": ["subtype": "initialize"]]
        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(0x0a)
        try input.fileHandleForWriting.write(contentsOf: line)
        let frame = try lines.waitFor(timeout: timeout) {
            $0["type"] as? String == "control_response"
                && ($0["response"] as? [String: Any])?["request_id"] as? String == requestID
        }
        let response = (frame["response"] as? [String: Any])?["response"] as? [String: Any]
        return ModelCatalog.claudeModels(from: response?["models"] as? [[String: Any]] ?? [])
    }

    /// Stops the direct CLI process. Descendant process cleanup is NOT yet guaranteed in this MVP.
    @discardableResult public func cancel(id: UUID) -> Bool { runs.cancel(id) }
}
