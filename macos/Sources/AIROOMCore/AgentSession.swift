import Foundation

/// How an MCP server AI Room provides (a member's body, or the command tools)
/// is started by the member's own CLI.
public struct MCPServerLaunch: Sendable, Equatable {
    public var command: String
    public var arguments: [String]
    public var environment: [String: String]
    public init(command: String, arguments: [String], environment: [String: String]) {
        self.command = command; self.arguments = arguments; self.environment = environment
    }
}

/// Command lines and configuration for a long-lived agent session whose MCP
/// tools come from AI Room. Pure, so the isolation rules are unit-tested.
public enum AgentSessionArguments {
    /// MCP tools can take as long as a spoken line, or a command room's `wait`.
    public static let toolTimeoutSeconds = 180

    /// Codex features that bring their own tools. A live session turns all of them off.
    public static let codexToolFeatures = [
        "plugins", "apps", "computer_use", "browser_use", "browser_use_external", "in_app_browser",
        "multi_agent", "shell_tool", "unified_exec", "image_generation", "code_mode_host", "hooks",
        "skill_mcp_dependency_install", "tool_suggest", "goals", "sleep_tool", "web_search_request",
    ]

    /// A Claude Code session whose only MCP server is `server`. `builtInTools`
    /// is Claude Code's `--tools` list; built-in tools that need no permission
    /// (reading inside the working folder) work, others are refused.
    public static func claude(server: String, launch: MCPServerLaunch, builtInTools: String,
                              model: String, effort: String) -> [String] {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--tools", builtInTools] + claudeOnlyServer(server, launch: launch)
        if !model.isEmpty { args += ["--model", model] }
        if !effort.isEmpty { args += ["--effort", effort] }
        return args
    }

    /// Claude Code options that load `server` as its only MCP server and allow
    /// its tools without asking (AI Room checks every call itself).
    static func claudeOnlyServer(_ server: String, launch: MCPServerLaunch) -> [String] {
        var entry: [String: Any] = ["command": launch.command, "args": launch.arguments]
        if !launch.environment.isEmpty {
            // Claude Code expands these references from its own environment.
            entry["env"] = Dictionary(uniqueKeysWithValues: launch.environment.keys.map { ($0, "${\($0)}") })
        }
        let config = ["mcpServers": [server: entry]]
        let json = (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? #"{"mcpServers":{}}"#
        return ["--strict-mcp-config", "--mcp-config", json, "--allowedTools", "mcp__\(server)"]
    }

    /// Codex `thread/start` config whose only MCP server is `server`. `userServers`
    /// are the MCP servers in the user's own Codex config (from
    /// `codex -c features.plugins=false mcp list --json`); each is turned off.
    public static func codexThreadConfig(server: String, launch: MCPServerLaunch, userServers: [String],
                                         featuresOff: [String]) -> [String: Any] {
        var config: [String: Any] = ["web_search": "disabled"]
        for feature in featuresOff { config["features.\(feature)"] = false }
        for name in userServers where name != server { config["mcp_servers.\(name).enabled"] = false }
        let key = "mcp_servers.\(server)"
        config["\(key).command"] = launch.command
        config["\(key).args"] = launch.arguments
        if !launch.environment.isEmpty { config["\(key).env"] = launch.environment }
        config["\(key).tool_timeout_sec"] = toolTimeoutSeconds
        // AI Room's own tools are checked by AI Room itself. Without this, Codex
        // asks for approval on every tool not marked read-only, and with no one
        // to ask (approval policy "never") refuses dispatch, say and the rest.
        config["\(key).default_tools_approval_mode"] = "approve"
        return config
    }

    /// Enabled servers from `codex mcp list --json`.
    public static func enabledCodexServers(fromListJSON data: Data) throws -> [String] {
        struct Server: Decodable {
            let name: String
            let enabled: Bool?
        }
        guard let list = try? JSONDecoder().decode([Server].self, from: data),
              list.allSatisfy({ !$0.name.isEmpty }) else { throw AgentSessionError.serverListInvalid }
        return list.filter { $0.enabled != false }.map(\.name)
    }

    public static func claudeUserMessage(_ text: String) -> Data {
        let object: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }
}

/// How a long-lived agent session is started: its Claude Code arguments, its
/// Codex thread config (given the user's own Codex MCP servers), and the one
/// MCP server AI Room provides, whose startup is watched.
public struct AgentSessionPlan: @unchecked Sendable {
    public var claudeArguments: [String]
    public var claudeEnvironment: [String: String]
    public var codexThreadConfig: @Sendable ([String]) -> [String: Any]
    public var server: String
    let codexWorktreeTools: Bool

    public init(claudeArguments: [String], claudeEnvironment: [String: String] = [:],
                codexThreadConfig: @escaping @Sendable ([String]) -> [String: Any], server: String,
                codexWorktreeTools: Bool = false) {
        self.claudeArguments = claudeArguments
        self.claudeEnvironment = claudeEnvironment
        self.codexThreadConfig = codexThreadConfig
        self.server = server
        self.codexWorktreeTools = codexWorktreeTools
    }
}

public enum AgentSessionError: Error, LocalizedError, Equatable {
    case serverListTimedOut(Int)
    case serverListFailed
    case serverListInvalid
    case alreadyStarted

    public var errorDescription: String? {
        switch self {
        case .serverListTimedOut(let seconds):
            return "Codex 在 \(seconds) 秒內沒有列出它的 MCP 伺服器，已停止啟動。可以在終端機執行 `codex mcp list` 看是哪裡卡住。"
        case .serverListFailed:
            return "Codex 無法列出 MCP 伺服器，已停止啟動。通常是 ~/.codex/config.toml 裡有 MCP 設定讀不了；請在終端機執行 `codex mcp list` 看錯誤訊息。"
        case .serverListInvalid:
            return "Codex 回傳的 MCP 伺服器清單格式不符，已停止啟動。請在終端機執行 `codex mcp list --json` 確認輸出，或更新 Codex。"
        case .alreadyStarted:
            return "這個代理工作階段已經啟動。"
        }
    }
}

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
    private let plan: AgentSessionPlan
    private let model: String
    private let effort: String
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
    // Codex
    private var nextID = 10
    private var threadID: String?
    private var turnStartRequestID: Int?
    private var userServers: [String] = []
    private var codexReply: [String] = []
    private struct SubAgentTurn: Hashable, Sendable {
        let thread: String
        let turn: String
    }
    private struct SubAgentStop {
        enum Phase { case queued, awaitingEnd, uncertain }
        let requestID: Int
        var phase: Phase = .queued
    }
    private var subAgentStops: [SubAgentTurn: SubAgentStop] = [:]
    private var interruptRequests: [Int: SubAgentTurn] = [:]
    private let subAgentStopTimeout: TimeInterval
    private let callbacks = DispatchQueue(label: "AIROOM agent session callbacks")
    private var codexWorktreeReader: CommandWorktreeReader?

    /// Callbacks from the session arrive in submission order.
    public var onExit: (@Sendable (String) -> Void)?
    public var onNote: (@Sendable (String) -> Void)?
    /// The agent's own text at the end of each turn (a commander's answer to the owner).
    public var onReply: (@Sendable (String) -> Void)?

    /// How long `codex mcp list` may take before starting gives up.
    private let serverListTimeout: TimeInterval
    private var serverInventory: CodexServerInventory?

    /// `model` and `effort` are sent with each Codex turn; for Claude Code they belong in the plan's arguments.
    public init(kind: Kind, binary: URL, cwd: URL, plan: AgentSessionPlan, model: String = "", effort: String = "",
                serverListTimeout: TimeInterval = 20, subAgentStopTimeout: TimeInterval = 15) {
        // A write that reaches a CLI which has just exited must fail, not end the app.
        _ = signal(SIGPIPE, SIG_IGN)
        self.kind = kind; self.binary = binary; self.cwd = cwd; self.plan = plan
        self.model = model; self.effort = effort
        self.subAgentStopTimeout = subAgentStopTimeout
        self.serverListTimeout = serverListTimeout
    }

    public var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return busy || !pending.isEmpty }

    public func start() async throws {
        try Task.checkCancellation()
        let inventory = kind == .codex ? CodexServerInventory() : nil
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            guard process == nil, serverInventory == nil else { throw AgentSessionError.alreadyStarted }
            serverInventory = inventory
        }
        defer {
            if let inventory {
                lock.withLock {
                    if serverInventory === inventory { serverInventory = nil }
                }
            }
        }

        let servers: [String]
        if let inventory {
            let output = try await inventory.read(binary: binary, cwd: cwd, timeout: serverListTimeout)
            servers = try AgentSessionArguments.enabledCodexServers(fromListJSON: output)
        } else {
            servers = []
        }
        try Task.checkCancellation()
        try launch(userServers: servers)
    }

    private func launch(userServers: [String]) throws {
        let worktreeReader = kind == .codex && plan.codexWorktreeTools ? try CommandWorktreeReader(root: cwd) : nil
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = cwd
        var environment = PrivacyGuard.cliEnvironment(from: ProcessInfo.processInfo.environment, executable: binary)
        environment["MCP_TOOL_TIMEOUT"] = String(AgentSessionArguments.toolTimeoutSeconds * 1000)
        switch kind {
        case .claude:
            process.arguments = plan.claudeArguments
            environment.merge(plan.claudeEnvironment) { _, plannedValue in plannedValue }
        case .codex:
            process.arguments = ["app-server", "--listen", "stdio://"]
        }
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
            self.userServers = userServers
            self.codexWorktreeReader = worktreeReader
        }
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        let fd = stdout.fileHandleForReading.fileDescriptor
        let reader = Thread { [weak self] in self?.readLoop(fd: fd) }
        reader.name = "AIROOM agent session"
        reader.start()
        switch kind {
        case .claude:
            lock.lock(); ready = true; lock.unlock()
            pump()
        case .codex:
            var params: [String: Any] = ["clientInfo": ["name": "airoom_native", "title": "AI Room Native", "version": "0.2.0"]]
            if plan.codexWorktreeTools { params["capabilities"] = ["experimentalApi": true] }
            write(Self.codexLine(["id": 1, "method": "initialize", "params": params]))
        }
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
        let inventory = serverInventory
        let all = stopDelivery()
        lock.unlock()
        inventory?.cancel()
        for (waiter, outcome) in all { waiter.finish(outcome) }
        if let process, process.isRunning {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    // MARK: Delivery

    private func pump() {
        lock.lock()
        guard ready, !busy, !stopped, !pending.isEmpty else { lock.unlock(); return }
        let batch = pending; pending = []
        busy = true
        let turn = batch.map(\.id)
        inFlight = turn
        let text = batch.map(\.text).joined(separator: "\n")
        lock.unlock()
        switch kind {
        case .claude:
            write(AgentSessionArguments.claudeUserMessage(text), turn: turn)
        case .codex:
            lock.lock()
            guard !stopped, let thread = threadID else { lock.unlock(); return }
            let id = nextID; nextID += 1
            turnStartRequestID = id
            lock.unlock()
            var params: [String: Any] = ["threadId": thread, "input": [["type": "text", "text": text]]]
            if !model.isEmpty { params["model"] = model }
            if !effort.isEmpty { params["effort"] = effort }
            write(Self.codexLine(["id": id, "method": "turn/start", "params": params]), turn: turn)
        }
    }

    private func turnEnded(_ outcome: AgentTurnOutcome = .completed) {
        lock.lock()
        busy = false
        turnStartRequestID = nil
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
        turnStartRequestID = nil
        interruptRequests.removeAll()
        subAgentStops.removeAll()
        let all = waiters.map { ($0.value, unsent.contains($0.key) ? AgentTurnOutcome.notSent : .completionUnconfirmed) }
        waiters.removeAll()
        return all
    }

    private func finished(_ reason: String, unsentTurn: [UUID] = []) {
        lock.lock()
        let wasStopped = stopped
        let all = stopDelivery(unsentTurn: unsentTurn)
        lock.unlock()
        if !wasStopped { callbacks.sync { onExit?(reason) } }
        for (waiter, outcome) in all { waiter.finish(outcome) }
    }

    private func write(_ data: Data, turn: [UUID] = [], sent: (@Sendable () -> Void)? = nil) {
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
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { handle(object) }
            }
        }
    }

    private func handle(_ event: [String: Any]) {
        switch kind {
        case .claude:
            let type = event["type"] as? String
            if type == "result" {
                let subtype = event["subtype"] as? String
                let text = event["result"] as? String
                if event["is_error"] as? Bool == true || subtype?.hasPrefix("error") == true {
                    let reason = text ?? (event["errors"] as? [String])?.joined(separator: "\n") ?? subtype ?? "Claude turn failed"
                    turnEnded(.failed(reason))
                } else {
                    if subtype == "success", let text, !text.isEmpty { reportReply(text) }
                    turnEnded()
                }
            }
            if type == "system", event["subtype"] as? String == "init",
               let servers = event["mcp_servers"] as? [[String: Any]] {
                let tools = servers.first { $0["name"] as? String == plan.server }
                if (tools?["status"] as? String) != "connected" { reportNote("\(plan.server) tool not connected: \(tools?["status"] ?? "missing")") }
            }
        case .codex:
            handleCodex(event)
        }
    }

    private func handleCodex(_ frame: [String: Any]) {
        if let method = frame["method"] as? String, let id = frame["id"] {
            if method == "item/tool/call", let reader = codexWorktreeReader,
               let params = frame["params"] as? [String: Any],
               let requestThread = params["threadId"] as? String,
               requestThread == lock.withLock({ stopped ? nil : threadID }) {
                write(Self.codexLine(["id": id, "result": reader.reply(to: params)]))
                return
            }
            // Other server requests (approval, elicitation) are never granted.
            if let line = try? CodexServerWire.rejectServerRequest(id: id, method: method) { write(line) }
            return
        }
        if let id = frame["id"] as? Int {
            if handleInterruptResponse(id: id, error: frame["error"] as? [String: Any]) { return }
            let isTurnStart = lock.withLock {
                guard turnStartRequestID == id else { return false }
                turnStartRequestID = nil
                return true
            }
            if let error = frame["error"] as? [String: Any] {
                guard id == 1 || id == 2 || isTurnStart else { return }
                let reason = String(describing: error["message"] ?? error)
                reportNote("codex error: \(reason)")
                if id == 1 || id == 2 {
                    finished(id == 1 ? "initialize failed" : "thread/start failed")
                    stop()
                } else {
                    _ = takeCodexReply()
                    turnEnded(.failed(reason))
                }
                return
            }
            if id == 1 {
                write(Self.codexLine(["method": "initialized"]))
                write(Self.codexLine(["id": 2, "method": "thread/start", "params": codexThreadParameters()]))
            } else if id == 2 {
                guard let result = frame["result"] as? [String: Any],
                      let thread = (result["thread"] as? [String: Any])?["id"] as? String else {
                    finished("Codex 未回傳工作階段")
                    stop()
                    return
                }
                lock.lock(); threadID = thread; ready = true; lock.unlock()
                pump()
            }
            return
        }
        // Sub-agents Codex starts on its own report through the same stream.
        // Their messages and turn ends are not this session's.
        if let eventThread = (frame["params"] as? [String: Any])?["threadId"] as? String,
           eventThread != lock.withLock({ threadID }) {
            // No setting turns Codex's sub-agents off (tried 2026-12-05), so each
            // of their turns is interrupted as it starts: they would spend the
            // owner's quota outside AI Room's view.
            let turn = (frame["params"] as? [String: Any])?["turn"] as? [String: Any]
            switch frame["method"] as? String {
            case "turn/started":
                if let id = turn?["id"] as? String { interruptSubAgent(SubAgentTurn(thread: eventThread, turn: id)) }
            case "turn/completed":
                if let id = turn?["id"] as? String {
                    subAgentEnded(SubAgentTurn(thread: eventThread, turn: id), status: turn?["status"] as? String ?? "unknown")
                }
            default: break
            }
            return
        }
        switch frame["method"] as? String {
        case "item/completed":
            if let item = (frame["params"] as? [String: Any])?["item"] as? [String: Any],
               item["type"] as? String == "agentMessage", let text = item["text"] as? String, !text.isEmpty {
                lock.lock(); codexReply.append(text); lock.unlock()
            }
        case "turn/completed":
            let reply = takeCodexReply()
            let turn = (frame["params"] as? [String: Any])?["turn"] as? [String: Any]
            if turn?["status"] as? String == "completed", !reply.isEmpty { reportReply(reply) }
            if turn?["status"] as? String == "failed" {
                let reason = (turn?["error"] as? [String: Any])?["message"] as? String ?? "Codex turn failed"
                reportNote("codex error: \(reason)")
                turnEnded(.failed(reason))
            } else {
                turnEnded()
            }
        case "mcpServer/startupStatus/updated":
            if let params = frame["params"] as? [String: Any], params["name"] as? String == plan.server,
               params["status"] as? String == "failed" {
                reportNote("\(plan.server) tool failed to start")
            }
        default: break
        }
    }

    private func codexThreadParameters() -> [String: Any] {
        var params: [String: Any] = [
            "cwd": cwd.path, "approvalPolicy": "never", "ephemeral": true, "sandbox": "read-only",
            "config": plan.codexThreadConfig(userServers),
        ]
        if plan.codexWorktreeTools {
            params["dynamicTools"] = CommandWorktreeReader.tools
            params["environments"] = []
        }
        return params
    }

    private func interruptSubAgent(_ turn: SubAgentTurn) {
        let id: Int? = lock.withLock {
            guard !stopped, subAgentStops[turn] == nil else { return nil }
            let id = nextID; nextID += 1
            interruptRequests[id] = turn
            subAgentStops[turn] = SubAgentStop(requestID: id)
            noteSubAgent("Codex 開了子代理，AI Room 正在中斷它。")
            return id
        }
        guard let id else { return }
        write(Self.codexLine(["id": id, "method": "turn/interrupt", "params": ["threadId": turn.thread, "turnId": turn.turn]])) { [weak self] in
            self?.interruptWasSent(id: id, turn: turn)
        }
    }

    private func interruptWasSent(id: Int, turn: SubAgentTurn) {
        let waiting = lock.withLock {
            guard !stopped, let stop = subAgentStops[turn],
                  stop.requestID == id, stop.phase == .queued else { return false }
            subAgentStops[turn]?.phase = .awaitingEnd
            return true
        }
        guard waiting else { return }

        let timeout = subAgentStopTimeout
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard !self.stopped, let stop = self.subAgentStops[turn],
                      stop.requestID == id, stop.phase == .awaitingEnd else { return }
                self.subAgentStops[turn]?.phase = .uncertain
                self.interruptRequests.removeValue(forKey: id)
                self.noteSubAgent("AI Room 在 \(Int(timeout.rounded())) 秒內沒等到 Codex 的子代理停下，它可能還在執行並用掉額度。")
            }
        }
    }

    private func handleInterruptResponse(id: Int, error: [String: Any]?) -> Bool {
        lock.withLock {
            guard let turn = interruptRequests.removeValue(forKey: id) else { return false }
            if let error, subAgentStops[turn]?.requestID == id {
                subAgentStops[turn]?.phase = .uncertain
                noteSubAgent("AI Room 無法中斷 Codex 的子代理（\(error["message"] ?? "未知錯誤")），它可能還在執行並用掉額度。")
            }
            return true
        }
    }

    private func subAgentEnded(_ turn: SubAgentTurn, status: String) {
        lock.withLock {
            guard let stop = subAgentStops.removeValue(forKey: turn) else { return }
            interruptRequests.removeValue(forKey: stop.requestID)
            noteSubAgent(status == "interrupted" ? "已中斷 Codex 開的子代理。"
                                               : "Codex 的子代理在中斷生效前就結束了（\(status)）。")
        }
    }

    private func reportReply(_ text: String) {
        callbacks.sync { onReply?(text) }
    }

    private func reportNote(_ text: String) {
        callbacks.sync { onNote?(text) }
    }

    /// Sub-agent state changes submit notes while holding the state lock.
    /// Enqueue without waiting so callbacks can safely call back into the session.
    private func noteSubAgent(_ text: String) {
        callbacks.async { [weak self] in self?.onNote?(text) }
    }

    private func takeCodexReply() -> String {
        lock.lock(); defer { lock.unlock() }
        let reply = codexReply.joined(separator: "\n\n")
        codexReply.removeAll()
        return reply
    }

    private static func codexLine(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }
}
