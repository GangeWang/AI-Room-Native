import Foundation

/// Whether a request reached a terminal response, stayed local, or may have spent a call.
public enum AgentTurnOutcome: Equatable, Sendable {
    case completed
    case failed(String)
    case notSent
    case completionUnconfirmed
}

/// One agent, alive for a whole show or command room. AI Room feeds
/// it what happens; one message is in flight at a time and whatever arrives
/// meanwhile is delivered together when that turn ends. Codex runs read-only.
public final class AgentSession: @unchecked Sendable {
    public enum Kind: Sendable { case claude, codex }

    public let kind: Kind
    private let binary: URL
    private let cwd: URL
    private let wire: any AgentSessionWire
    private let lock = NSLock()
    private var process: Process?
    private var input: AgentSessionInput?
    private var ready = false
    private var busy = false
    private var stopped = false
    private var pending: [(id: UUID, text: String)] = []
    private var inFlight: [UUID] = []
    private struct TurnWaiter {
        let continuation: CheckedContinuation<AgentTurnOutcome, Never>
        let timer: Task<Void, Never>

        func finish(_ outcome: AgentTurnOutcome) {
            timer.cancel()
            continuation.resume(returning: outcome)
        }
    }
    private var waiters: [UUID: TurnWaiter] = [:]
    private let callbacks = DispatchQueue(label: "AIROOM agent session callbacks")

    /// Callbacks from the session arrive in submission order.
    public var onExit: (@Sendable (String) -> Void)?
    public var onNote: (@Sendable (String) -> Void)?
    /// The agent's own text at the end of each turn (a commander's answer to the owner).
    public var onReply: (@Sendable (String) -> Void)?

    private var startup: AgentSessionPreflight?

    /// `model` and `effort` are sent with each Codex turn; for Claude Code they belong in the plan's arguments.
    public init(kind: Kind, binary: URL, cwd: URL, plan: AgentSessionPlan, model: String = "", effort: String = "",
                serverListTimeout: TimeInterval = 20, subAgentStopTimeout: TimeInterval = 15) {
        // A write that reaches a CLI which has just exited must fail, not end the app.
        _ = signal(SIGPIPE, SIG_IGN)
        self.kind = kind
        self.binary = binary
        self.cwd = cwd
        switch kind {
        case .claude: wire = ClaudeSessionWire(plan: plan)
        case .codex:
            wire = CodexSessionWire(plan: plan, cwd: cwd, model: model, effort: effort,
                                    serverListTimeout: serverListTimeout, subAgentStopTimeout: subAgentStopTimeout)
        }
    }

    public var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return busy || !pending.isEmpty }

    public func start() async throws {
        try Task.checkCancellation()
        let preflight = wire.preflight(binary: binary)
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            guard process == nil, startup == nil else { throw AgentSessionError.alreadyStarted }
            startup = preflight
        }
        defer {
            if let preflight {
                lock.withLock {
                    if startup === preflight { startup = nil }
                }
            }
        }

        let discovered = try await preflight?.read() ?? []
        try Task.checkCancellation()
        try launch(options: wire.processOptions(discovered: discovered))
    }

    private func launch(options: AgentSessionProcessOptions) throws {
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = cwd
        var environment = PrivacyGuard.cliEnvironment(from: ProcessInfo.processInfo.environment, executable: binary)
        environment["MCP_TOOL_TIMEOUT"] = String(AgentSessionArguments.toolTimeoutSeconds * 1000)
        process.arguments = options.arguments
        environment.merge(options.environment) { _, plannedValue in plannedValue }
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        let input = try AgentSessionInput(stdin.fileHandleForWriting)
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] proc in
            self?.finished("exited (\(proc.terminationStatus))")
        }
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            guard self.process == nil else { throw AgentSessionError.alreadyStarted }
            try process.run()
            self.process = process
            self.input = input
            options.bindState()
        }
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        let fd = stdout.fileHandleForReading.fileDescriptor
        let reader = Thread { [weak self] in self?.readLoop(fd: fd) }
        reader.name = "AIROOM agent session"
        reader.start()
        wire.didLaunch(on: self)
    }

    /// Queues `text`; it is sent as soon as the agent is free.
    public func send(_ text: String) {
        lock.lock()
        if !stopped { pending.append((UUID(), text)) }
        lock.unlock()
        pump()
    }

    /// Compatibility for callers that only need to know if the turn ended.
    public func sendAndWait(_ text: String, timeout: TimeInterval) async -> Bool {
        switch await sendAndAwaitTurn(text, timeout: timeout) {
        case .completed, .failed: return true
        case .notSent, .completionUnconfirmed: return false
        }
    }

    /// Withdraws a request that is still queued at its deadline. A request
    /// given to the writer may already have reached the CLI.
    public func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !stopped, !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(returning: .notSent)
                    return
                }
                let timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(max(1, timeout))) }
                    catch { return }
                    self?.expire(id)
                }
                waiters[id] = TurnWaiter(continuation: continuation, timer: timer)
                pending.append((id, text))
                lock.unlock()
                pump()
            }
        } onCancel: {
            self.expire(id)
        }
    }

    public func stop() {
        lock.lock()
        let process = self.process
        let preflight = startup
        let all = stopDelivery()
        lock.unlock()
        preflight?.cancel()
        for (waiter, outcome) in all { waiter.finish(outcome) }
        if let process, process.isRunning {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    // MARK: Wire and delivery

    func withStateLock<T>(_ action: (_ stopped: Bool) -> T) -> T {
        lock.withLock { action(stopped) }
    }

    func readyToSend(updateWire: () -> Void = {}) {
        lock.withLock {
            updateWire()
            ready = true
        }
        pump()
    }

    private func pump() {
        lock.lock()
        guard ready, !busy, !stopped, !pending.isEmpty else { lock.unlock(); return }
        let batch = pending; pending = []
        busy = true
        let turn = batch.map(\.id)
        inFlight = turn
        let text = batch.map(\.text).joined(separator: "\n")
        lock.unlock()
        wire.send(text, turn: turn, on: self)
    }

    func turnEnded(_ outcome: AgentTurnOutcome = .completed) {
        lock.lock()
        busy = false
        wire.clearTurn()
        let done = inFlight.compactMap { waiters.removeValue(forKey: $0) }
        inFlight.removeAll()
        lock.unlock()
        for waiter in done { waiter.finish(outcome) }
        pump()
    }

    private func expire(_ id: UUID) {
        let (waiter, outcome) = lock.withLock { () -> (TurnWaiter?, AgentTurnOutcome) in
            guard let waiter = waiters.removeValue(forKey: id) else { return (nil, .notSent) }
            if let index = pending.firstIndex(where: { $0.id == id }) {
                pending.remove(at: index)
                return (waiter, .notSent)
            }
            return (waiter, .completionUnconfirmed)
        }
        waiter?.finish(outcome)
    }

    /// Called with the session lock held.
    private func stopDelivery(unsentTurn: [UUID] = []) -> [(TurnWaiter, AgentTurnOutcome)] {
        stopped = true
        input?.close()
        input = nil
        busy = false
        let unsent = Set(pending.map(\.id) + unsentTurn)
        pending.removeAll()
        inFlight.removeAll()
        wire.clearTurn()
        wire.didStop()
        let all = waiters.map { ($0.value, unsent.contains($0.key) ? AgentTurnOutcome.notSent : .completionUnconfirmed) }
        waiters.removeAll()
        return all
    }

    func finished(_ reason: String, unsentTurn: [UUID] = []) {
        lock.lock()
        let wasStopped = stopped
        let all = stopDelivery(unsentTurn: unsentTurn)
        lock.unlock()
        if !wasStopped { callbacks.sync { onExit?(reason) } }
        for (waiter, outcome) in all { waiter.finish(outcome) }
    }

    func write(_ data: Data, turn: [UUID] = [], sent: (@Sendable () -> Void)? = nil) {
        guard let input = lock.withLock({ stopped ? nil : self.input }) else { return }
        input.send(data) { [weak self] result in
            switch result {
            case .success:
                sent?()
            case .failure(let error):
                guard let self, !(error.underlying is CancellationError) else { return }
                self.finished("write failed: \(error.underlying.localizedDescription)", unsentTurn: error.bytesWritten == 0 ? turn : [])
                self.stop()
            }
        }
    }

    // MARK: Reading

    private func readLoop(fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { wire.receive(object, on: self) }
            }
        }
    }

    func reportReply(_ text: String) {
        callbacks.sync { onReply?(text) }
    }

    func reportNote(_ text: String) {
        callbacks.sync { onNote?(text) }
    }

    /// Sub-agent state changes submit notes while holding the state lock.
    /// Enqueue without waiting so callbacks can safely call back into the session.
    func enqueueNote(_ text: String) {
        callbacks.async { [weak self] in self?.onNote?(text) }
    }
}
