import AIROOMFiles
import Foundation

/// A bounded, fail-closed adapter for Codex's documented stdio JSONL app-server API.
/// AIROOM owns the cross-agent history; a fresh *ephemeral* Codex thread is used
/// for each call so a previous Codex-only thread cannot silently double-inject
/// history shared with Claude. Native persistent Codex threads are a later feature.
public struct CodexServerWire {
    public private(set) var stage: Stage = .initialize
    public private(set) var threadID: String?
    public private(set) var reply = ""
    public private(set) var completed = false
    public private(set) var failure: String?
    /// Model reported in the thread/start response.
    public private(set) var model: String?
    /// thread/resume was refused (the thread is gone); the model was not reached.
    public private(set) var resumeRefused = false
    /// Images from completed `imageGeneration` items, in order.
    public private(set) var images: [GeneratedImagePayload] = []
    /// What thread/start must report as its sandbox, where that is checked.
    private let requiredSandbox: String?

    public enum Stage: Equatable { case initialize, startThread, startTurn, waiting, finished }

    public init() { requiredSandbox = nil }

    /// Codex on Windows turns "workspace-write" into "read-only" without an error
    /// when its sandbox was never set up there, but reports what it really uses.
    init(access: ExecutionAccess, rules: PathRules = .current) {
        requiredSandbox = rules == .windows ? (access.writes ? "workspaceWrite" : "readOnly") : nil
    }

    public static func request(id: Int, method: String, params: [String: Any]) throws -> Data {
        try jsonLine(["id": id, "method": method, "params": params])
    }

    public static func notification(method: String) throws -> Data {
        try jsonLine(["method": method])
    }

    public static func rejectServerRequest(id: Any, method: String = "item/commandExecution/requestApproval") throws -> Data {
        // Never auto-accept shell commands, file patches, network access or MCP prompts.
        if method == "mcpServer/elicitation/request" {
            return try jsonLine(["id": id, "result": ["action": "decline"]])
        }
        if method.contains("requestApproval") {
            return try jsonLine(["id": id, "result": ["decision": "decline"]])
        }
        return try jsonLine(["id": id, "error": ["code": -32601, "message": "Unsupported request in AI Room Native"]])
    }

    private static func jsonLine(_ obj: [String: Any]) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        var line = data
        line.append(0x0a)
        return line
    }

    /// Handles one server JSONL frame; returns the updated display text, if any.
    /// An 'item completed' frame is NOT a successful turn; only turn/completed
    /// with status=completed can commit shared context to other AI agents.
    @discardableResult public mutating func receive(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let id = value["id"] as? Int, let error = value["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "Unknown JSON-RPC error"
            if id >= 1 && id <= 3 { failure = "Codex App Server: \(message)" }
            if id == 2 { resumeRefused = true }
            return nil
        }
        if let id = value["id"] as? Int, let result = value["result"] as? [String: Any] {
            switch (stage, id) {
            case (.initialize, 1): stage = .startThread
            case (.startThread, 2):
                model = result["model"] as? String
                guard let thread = result["thread"] as? [String: Any],
                      let value = thread["id"] as? String, !value.isEmpty else {
                    failure = RuntimeNote.codexNoThread.text()
                    return nil
                }
                if let requiredSandbox, (result["sandbox"] as? [String: Any])?["type"] as? String != requiredSandbox {
                    failure = RuntimeNote.codexSandboxMissing.text()
                    return nil
                }
                threadID = value
                stage = .startTurn
            case (.startTurn, 3): stage = .waiting
            default: break
            }
            return nil
        }
        guard let method = value["method"] as? String,
              let params = value["params"] as? [String: Any] else { return nil }
        if method == "item/agentMessage/delta", let delta = params["delta"] as? String {
            reply += delta
            // Bound untrusted model output that might otherwise exhaust RAM.
            if reply.utf8.count > 1_000_000 { failure = RuntimeNote.codexReplyTooLarge.text() }
            return reply
        }
        if method == "item/completed", let item = params["item"] as? [String: Any],
           let image = GeneratedImagePayload.parse(item) {
            switch image {
            case .success(let payload): if !images.contains(where: { $0.itemID == payload.itemID }) { images.append(payload) }
            case .failure(let error): failure = error.localizedDescription
            }
            return nil
        }
        if method == "item/completed", let item = params["item"] as? [String: Any],
           item["type"] as? String == "agentMessage", let final = item["text"] as? String {
            reply = final
            return reply
        }
        if method == "turn/completed" {
            let turn = params["turn"] as? [String: Any] ?? [:]
            let status = turn["status"] as? String ?? "unknown"
            if status == "completed" { completed = true }
            else {
                let error = turn["error"] as? [String: Any]
                failure = error?["codexErrorInfo"] as? String == "usageLimitExceeded"
                    ? (error?["message"] as? String).map { FailureNote.codexQuota.text($0) } ?? ImageGenerationError.quota.localizedDescription
                    : error?["message"] as? String ?? RuntimeNote.codexTurnEnded.text(status)
            }
            stage = .finished
            return nil
        }
        if method == "error" {
            // Some notifications are recoverable. Terminal turn status still controls success.
            return nil
        }
        return nil
    }
}

/// Starts an official Codex app-server process per AIROOM request. Does not
/// scrape Codex Desktop sessions, cookies or passwords, and needs no GUI process.
/// Shell and patch approval requests are denied, not silently accepted.
public final class CodexAppServerRunner: Sendable {
    private let runs = CLIRunRegistry()
    private let turnBuilder: CodexTurnInput
    #if os(Windows)
    private let scratchRoot: URL?
    #endif

    package convenience init(renderer: any PDFPageRendering) {
        self.init(pdfRenderer: renderer, pdfFiles: LocalPDFPageFiles())
    }

    init(pdfRenderer: any PDFPageRendering, pdfFiles: any PDFPageFiles, scratchRoot: URL? = nil) {
        #if os(Windows)
        self.scratchRoot = scratchRoot
        #endif
        turnBuilder = CodexTurnInput(renderer: pdfRenderer, files: pdfFiles)
        // A vendor binary may exit between a response and the next write.
        // Convert EPIPE to an error instead of allowing SIGPIPE to terminate AIROOM.
        ChildProcess.ignoreBrokenPipe()
    }

    /// How long the server may stay silent before a turn is given up.
    public static let idleTimeout: TimeInterval = 300
    /// The longest a turn may run even while the server keeps reporting.
    public static let turnLimit: TimeInterval = 3_600

    /// Why a turn should be given up now, if it should.
    static func timeout(now: TimeInterval, started: TimeInterval, lastHeard: TimeInterval, idle: TimeInterval) -> String? {
        if now - lastHeard >= max(1, idle) {
            return FailureNote.codexIdle.text("\(Int(max(1, idle) / 60))")
        }
        if now - started >= turnLimit {
            return FailureNote.codexTooLong.text("\(Int(turnLimit / 60))")
        }
        return nil
    }

    public func run(id: UUID, binary: URL, cwd: URL, prompt: String,
                    access: ExecutionAccess, timeoutSeconds: TimeInterval = CodexAppServerRunner.idleTimeout,
                    onUpdate: @escaping (String) -> Void) async throws -> String {
        try await runDetailed(id: id, binary: binary, cwd: cwd, prompt: prompt, access: access,
                              timeoutSeconds: timeoutSeconds, onUpdate: onUpdate).text
    }

    public func runDetailed(id: UUID, binary: URL, cwd: URL, prompt: String,
                            access: ExecutionAccess, options: CLIRunOptions = CLIRunOptions(),
                            timeoutSeconds: TimeInterval = CodexAppServerRunner.idleTimeout, delivered: @escaping @Sendable () -> Void = {},
                            onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        let cancellation = runs.reserve(id)
        defer { runs.finish(id) }
        return try await runDetailed(cancellation: cancellation, binary: binary, cwd: cwd, prompt: prompt, access: access,
                                     options: options, timeoutSeconds: timeoutSeconds, delivered: delivered, onUpdate: onUpdate)
    }

    func runDetailed(cancellation: CLIRunCancellation, binary: URL, cwd: URL, prompt: String,
                     access: ExecutionAccess, options: CLIRunOptions,
                     timeoutSeconds: TimeInterval = CodexAppServerRunner.idleTimeout, delivered: @escaping @Sendable () -> Void,
                     onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let value = try self.runBlocking(cancellation: cancellation, binary: binary, cwd: cwd, prompt: prompt,
                                                         access: access, options: options, timeoutSeconds: timeoutSeconds,
                                                         delivered: delivered, onUpdate: onUpdate)
                        try cancellation.check()
                        continuation.resume(returning: value)
                    } catch {
                        continuation.resume(throwing: cancellation.isCancelled ? NativeCLIError.cancelled : error)
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func runBlocking(cancellation: CLIRunCancellation, binary: URL, cwd: URL, prompt: String,
                             access: ExecutionAccess, options: CLIRunOptions, timeoutSeconds: TimeInterval,
                             delivered: () -> Void, onUpdate: (String) -> Void) throws -> CLIRunResult {
        try cancellation.check()
        return try turnBuilder.withInput(
            prompt: prompt, attachments: options.attachments, check: cancellation.check
        ) { turnInput in
            try runServer(cancellation: cancellation, binary: binary, cwd: cwd, turnInput: turnInput,
                          access: access, options: options, timeoutSeconds: timeoutSeconds,
                          delivered: delivered, onUpdate: onUpdate)
        }
    }

    private func runServer(cancellation: CLIRunCancellation, binary: URL, cwd: URL, turnInput: [[String: String]],
                           access: ExecutionAccess, options: CLIRunOptions, timeoutSeconds: TimeInterval,
                           delivered: () -> Void, onUpdate: (String) -> Void) throws -> CLIRunResult {
        try cancellation.check()
        #if os(Windows)
        let scratch = access.editsInPlace ? nil : CLICopy(temporary: scratchRoot ?? FileManager.default.temporaryDirectory)
        defer { scratch?.remove() }
        let actualCWD = try scratch?.prepare(source: cwd, cancellation: cancellation) ?? cwd
        try cancellation.check()
        try WindowsCopyBudget.check(directory: actualCWD)
        #else
        var actualCWD = cwd
        var scratch: URL?
        if !access.editsInPlace {
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("airoom-server-readonly-\(UUID().uuidString)", isDirectory: true)
            let copy = try WorkspaceStaging(storage: temp)
            scratch = temp
            do { actualCWD = try copy.prepare(id: UUID(), source: cwd, checkCancellation: cancellation.check) }
            catch { try? FileManager.default.removeItem(at: temp); throw error }
        }
        defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
        #endif

        let process = ChildProcess(executable: binary, arguments: ["app-server", "--listen", "stdio://"], directory: actualCWD,
                                   environment: PrivacyGuard.cliEnvironment(from: CLIHost.environment, executable: binary))
        let input = process.input(), output = process.output(), errors = process.errors()
        try cancellation.launch(process)
        defer {
            defer { cancellation.detach() }
            process.stopAndWait()
            for handle in [input, output, errors] { try? handle.close() }
        }
        var stream = ProcessOutput(stdout: output, stderr: errors)
        var stderrData = Data()

        var wire = CodexServerWire(access: access)
        try input.write(contentsOf: CodexServerWire.request(
            id: 1, method: "initialize", params: [
                "clientInfo": ["name": "airoom_native", "title": "AI Room Native", "version": "0.2.0"]
            ]))
        var buffer = Data()
        var sentThread = false, sentTurn = false
        // `timeoutSeconds` is how long the server may stay silent, not how long a turn may
        // take: a member reviewing a project with tools works well past five minutes, and
        // the server reports every step (and command output) as it goes. A hard cap still
        // ends a turn that keeps talking forever.
        let started = ProcessInfo.processInfo.systemUptime
        var lastHeard = started
        while true {
            try cancellation.check()
            let now = ProcessInfo.processInfo.systemUptime
            if let reason = Self.timeout(now: now, started: started, lastHeard: lastHeard, idle: timeoutSeconds) {
                throw NativeCLIError.processFailed(reason)
            }
            let event: ProcessOutput.Event
            do {
                guard let next = try stream.next(milliseconds: 250) else { continue }
                event = next
            } catch ProcessOutput.Failure.pollFailed {
                throw NativeCLIError.processFailed(RuntimeNote.codexPollingFailed.text())
            } catch ProcessOutput.Failure.readFailed {
                throw NativeCLIError.processFailed(RuntimeNote.codexReadFailed.text())
            }
            lastHeard = ProcessInfo.processInfo.systemUptime
            stderrData.append(event.errors.prefix(32_768 - stderrData.count))
            guard let chunk = event.output else { continue }
            if chunk.isEmpty { break }
            buffer.append(chunk)
            // An image item carries the picture inline (base64), so allow for a 20 MB image.
            if buffer.count > (options.imageGeneration ? 32 * 1_048_576 : 4_194_304) {
                throw NativeCLIError.processFailed(RuntimeNote.codexEventTooLarge.text(options.imageGeneration ? "32" : "4"))
            }
            while let boundary = buffer.firstIndex(of: 0x0a) {
                let line = String(decoding: buffer[..<boundary], as: UTF8.self)
                buffer.removeSubrange(...boundary)
                guard let data = line.data(using: .utf8),
                      let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let method = frame["method"] as? String, frame["id"] != nil {
                    // Never auto-approve a side effect or spend tokens on elicitation.
                    if let requestID = frame["id"] {
                        try input.write(contentsOf: CodexServerWire.rejectServerRequest(id: requestID, method: method))
                    }
                    _ = method
                    continue
                }
                if let text = wire.receive(line) { onUpdate(PrivacyGuard.redact(text)) }
                if let failure = wire.failure {
                    #if os(Windows)
                    // A delayed response to thread/resume can arrive after turn/start.
                    // Never send that turn again, or retry a temporary service failure.
                    if !sentTurn, wire.stage == .startThread, wire.resumeRefused, wire.reply.isEmpty, wire.images.isEmpty,
                       let id = options.session?.resumeID,
                       let error = frame["error"] as? [String: Any], let reason = error["message"] as? String,
                       reason == "not found" || reason == "no rollout found for thread id \(id)" {
                        throw SessionUnavailable()
                    }
                    #else
                    if wire.resumeRefused && options.session?.resumeID != nil { throw SessionUnavailable() }
                    #endif
                    throw NativeCLIError.processFailed(PrivacyGuard.redact(failure))
                }
                if wire.completed {
                    if options.imageGeneration {
                        guard !wire.images.isEmpty else { throw ImageGenerationError.empty }
                    } else if wire.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw NativeCLIError.noResponse("Codex App Server")
                    }
                    // thread/start reports the thread's default; a model passed to turn/start replaces it
                    // and Codex sends no notice of that, so the requested model is the one that ran.
                    return CLIRunResult(text: PrivacyGuard.redact(wire.reply), model: options.model.isEmpty ? wire.model : options.model,
                                        sessionID: wire.threadID, images: wire.images)
                }
                if wire.stage == .startThread && !sentThread {
                    sentThread = true
                    try input.write(contentsOf: CodexServerWire.notification(method: "initialized"))
                    var thread: [String: Any] = [
                        "cwd": actualCWD.path,
                        "approvalPolicy": "never",
                        "sandbox": access.writes ? "workspace-write" : "read-only"
                    ]
                    // A session plan keeps the thread so the next run can continue it.
                    if let resume = options.session?.resumeID { thread["threadId"] = resume }
                    else { thread["ephemeral"] = options.session == nil }
                    // An image request turns on only the hosted image tool; commands and web stay off.
                    if options.imageGeneration {
                        thread["config"] = ["features.image_generation": true, "features.shell_tool": false,
                                            "features.unified_exec": false, "features.multi_agent": false,
                                            "features.apps": false, "features.browser_use": false,
                                            "features.in_app_browser": false, "web_search": "disabled"] as [String: Any]
                    } else if access == .inPlace, let tools = options.worker?.tools {
                        // A command room worker's lock and commit tools.
                        thread["config"] = CommandWorkerRun.codexThreadConfig(tools)
                    }
                    try input.write(contentsOf: CodexServerWire.request(
                        id: 2, method: options.session?.resumeID != nil ? "thread/resume" : "thread/start", params: thread))
                }
                if wire.stage == .startTurn && !sentTurn, let threadID = wire.threadID {
                    try cancellation.check()
                    sentTurn = true
                    var params: [String: Any] = [
                        "threadId": threadID,
                        "input": turnInput
                    ]
                    if !options.model.isEmpty { params["model"] = options.model }
                    if !options.effort.isEmpty { params["effort"] = options.effort }
                    try input.write(contentsOf: CodexServerWire.request(
                        id: 3, method: "turn/start", params: params))
                    delivered()
                }
            }
        }
        let stderr = PrivacyGuard.redact(String(decoding: stderrData, as: UTF8.self))
        throw NativeCLIError.processFailed(RuntimeNote.codexUnconfirmed.text(String(stderr.prefix(900))))
    }

    /// Reads the official model catalog (`model/list`) for the topic picker.
    public func listModels(binary: URL, timeoutSeconds: TimeInterval = 15) async throws -> [ModelChoice] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do { continuation.resume(returning: try self.listModelsBlocking(binary: binary, timeout: timeoutSeconds)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func listModelsBlocking(binary: URL, timeout: TimeInterval) throws -> [ModelChoice] {
        let process = ChildProcess(executable: binary, arguments: ["app-server", "--listen", "stdio://"],
                                   directory: FileManager.default.temporaryDirectory,
                                   environment: PrivacyGuard.cliEnvironment(from: CLIHost.environment, executable: binary))
        let input = process.input(), output = process.output()
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            try? input.close()
        }
        let lines = LineCollector()
        output.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            lines.append(chunk)
        }
        defer { output.readabilityHandler = nil }
        try input.write(contentsOf: CodexServerWire.request(id: 1, method: "initialize", params: [
            "clientInfo": ["name": "airoom_native", "title": "AI Room Native", "version": "0.2.0"]]))
        _ = try lines.waitForResponse(id: 1, timeout: timeout)
        try input.write(contentsOf: CodexServerWire.notification(method: "initialized"))
        try input.write(contentsOf: CodexServerWire.request(id: 2, method: "model/list", params: [:]))
        let result = try lines.waitForResponse(id: 2, timeout: timeout)
        return (result["data"] as? [[String: Any]] ?? []).compactMap { item in
            guard item["hidden"] as? Bool != true,
                  let id = (item["model"] as? String) ?? (item["id"] as? String), !id.isEmpty else { return nil }
            let efforts = (item["supportedReasoningEfforts"] as? [[String: Any]] ?? [])
                .compactMap { $0["reasoningEffort"] as? String }
            return ModelChoice(id: id, title: item["displayName"] as? String ?? id, efforts: efforts,
                               isDefault: item["isDefault"] as? Bool == true)
        }
    }

    @discardableResult public func cancel(id: UUID) -> Bool { runs.cancel(id) }
}


/// Collects JSONL frames from a background reader and waits for one response.
final class LineCollector: @unchecked Sendable {
    private let condition = NSCondition()
    private var buffer = Data()
    private var frames: [[String: Any]] = []
    private var closed = false

    func append(_ chunk: Data) {
        condition.lock()
        if chunk.isEmpty { closed = true }
        buffer.append(chunk)
        while let boundary = buffer.firstIndex(of: 0x0a) {
            let line = buffer[..<boundary]
            buffer.removeSubrange(...boundary)
            if let frame = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { frames.append(frame) }
        }
        if buffer.count > 4_194_304 { buffer.removeAll(); closed = true }
        condition.broadcast()
        condition.unlock()
    }

    func waitForResponse(id: Int, timeout: TimeInterval) throws -> [String: Any] {
        let frame = try waitFor(timeout: timeout) { $0["id"] as? Int == id }
        if let error = frame["error"] as? [String: Any] {
            throw NativeCLIError.processFailed(RuntimeNote.codexServerError.text(error["message"] as? String ?? "error"))
        }
        return frame["result"] as? [String: Any] ?? [:]
    }

    func waitFor(timeout: TimeInterval, _ matches: ([String: Any]) -> Bool) throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let index = frames.firstIndex(where: matches) { return frames.remove(at: index) }
            if closed { throw NativeCLIError.processFailed(RuntimeNote.programExited.text()) }
            guard condition.wait(until: deadline) else { throw NativeCLIError.processFailed(RuntimeNote.programTimedOut.text()) }
        }
    }
}
