import Foundation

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
    private let executors: CLIExecutors
    /// Receives one attempt, at most one delivered, then completed / notSent /
    /// unknown for every request. Called from background threads.
    public var observer: (@Sendable (MemberID, CallEvent) -> Void)?

    /// Each member's program, default model and effort (used where a call doesn't choose).
    private typealias Defaults = (executorName: String, model: String, effort: String)
    private var memberDefaults: [MemberID: Defaults] = [:]

    /// A CLI that exits before reading its prompt closes the pipe; with SIGPIPE ignored
    /// that write fails with EPIPE instead of killing AIROOM.
    package init(executors: CLIExecutors) {
        self.executors = executors
        ChildProcess.ignoreBrokenPipe()
    }

    public func setDefaults(_ agent: MemberID, executor: Executor? = nil, model: String, effort: String) {
        lock.lock()
        let name = executor?.rawValue ?? memberDefaults[agent]?.executorName ?? (agent.builtInExecutor ?? .claude).rawValue
        memberDefaults[agent] = (name, model, effort)
        lock.unlock()
    }

    public func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String) {
        lock.lock(); defer { lock.unlock() }
        memberDefaults[agent] = (executorName, model, effort)
    }

    private func defaults(for agent: MemberID) -> Defaults {
        lock.lock(); defer { lock.unlock() }
        return memberDefaults[agent] ?? ((agent.builtInExecutor ?? .claude).rawValue, "", "")
    }

    /// The program a member runs on.
    public func executor(for agent: MemberID) -> Executor {
        Executor(rawValue: defaults(for: agent).executorName) ?? .unavailable
    }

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
            let member = defaults(for: agent)
            var options = options.inheriting(model: options.workerSelection?.model ?? member.model,
                                            effort: options.workerSelection?.effort ?? member.effort)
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
        let name = defaults(for: agent).executorName
        guard let program = Executor(rawValue: name), program != .unavailable else {
            throw UnavailableProgramError(name: name, language: settings.language)
        }
        let executor = options.workerSelection?.executor ?? program
        guard executor != .unavailable else { throw UnavailableProgramError(language: settings.language) }
        let binary = try executors.resolve(executor, settings)
        let cwd = try CommandPlan.workingDirectory(settings: settings, fallback: fallbackWorkspace)
        let attempt = CLIAttempt(member: agent, binary: binary, cwd: cwd, prompt: prompt,
                                 language: settings.language, access: access, options: options,
                                 cancellation: cancellation, delivered: delivered, onUpdate: onUpdate)
        return try await executors.run(executor, attempt)
    }

    public func codexModels(settings: NativeSettings) async throws -> [ModelChoice] {
        try await executors.codex.listModels(binary: executors.resolve(.codex, settings))
    }

    public func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] {
        let binary = try executors.resolve(.antigravity, settings)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let process = ChildProcess(executable: binary, arguments: ["models"], directory: FileManager.default.temporaryDirectory,
                                               environment: PrivacyGuard.cliEnvironment(from: CLIHost.environment, executable: binary))
                    let output = process.output()
                    try process.run()
                    let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
                    let data = output.readDataToEndOfFile()
                    process.waitUntilExit()
                    watchdog.cancel()
                    continuation.resume(returning: Antigravity.parseModels(String(decoding: data, as: UTF8.self)))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Asks Claude Code for its model catalog through the SDK `initialize`
    /// control request. No user message is sent and no tokens are spent.
    public func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] {
        let binary = try executors.resolve(.claude, settings)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do { continuation.resume(returning: try Self.claudeModelsBlocking(binary: binary, timeout: timeout)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func claudeModelsBlocking(binary: URL, timeout: TimeInterval) throws -> [ModelChoice] {
        let arguments = ["-p", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json",
                             "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#]
        let process = ChildProcess(executable: binary, arguments: arguments, directory: FileManager.default.temporaryDirectory,
                                   environment: PrivacyGuard.cliEnvironment(from: CLIHost.environment, executable: binary))
        let input = process.input(), output = process.output()
        try process.run()
        defer {
            try? input.close()
            if process.isRunning { process.terminate() }
            output.readabilityHandler = nil
        }
        let lines = LineCollector()
        output.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            lines.append(chunk)
        }
        let requestID = UUID().uuidString
        let request: [String: Any] = ["type": "control_request", "request_id": requestID, "request": ["subtype": "initialize"]]
        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(0x0a)
        try input.write(contentsOf: line)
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
