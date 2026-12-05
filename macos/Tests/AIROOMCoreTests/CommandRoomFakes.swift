import Foundation
import XCTest
@testable import AIROOMCore

/// A CLI runner whose runs are scripted by the test. A script can edit the
/// worktree and call the worker's tools through the real socket.
final class ScriptedRunner: CLIRunning, @unchecked Sendable {
    struct Request {
        let id: UUID
        let agent: MemberID
        let prompt: String
        let settings: NativeSettings
        let access: ExecutionAccess
        let options: CLIRunOptions
    }

    var observer: (@Sendable (MemberID, CallEvent) -> Void)?
    var script: (Request) async throws -> String = { _ in "done" }
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var cancelled: Set<UUID> = []
    private var cancelWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    var requests: [Request] { lock.withLock { recorded } }
    var cancellations: Set<UUID> { lock.withLock { cancelled } }

    func setDefaults(_ agent: MemberID, executor: Executor?, model: String, effort: String) {}
    func executor(for agent: MemberID) -> Executor { .claude }
    func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
    func reserve(_ id: UUID) {}

    @discardableResult
    func cancel(id: UUID) -> Bool {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            cancelled.insert(id)
            return cancelWaiters.removeValue(forKey: id)
        }
        waiter?.resume()
        return true
    }

    /// Returns once `id` is cancelled.
    func untilCancelled(_ id: UUID) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if cancelled.contains(id) { return true }
                cancelWaiters[id] = continuation
                return false
            }
            if now { continuation.resume() }
        }
    }

    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings, fallbackWorkspace: URL,
                     access: ExecutionAccess, options: CLIRunOptions, onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        let request = Request(id: id, agent: agent, prompt: prompt, settings: settings, access: access, options: options)
        lock.withLock { recorded.append(request) }
        return CLIRunResult(text: try await script(request))
    }

    func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
    func codexModels(settings: NativeSettings) async throws -> [ModelChoice] { [] }
    func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
}

/// A commander whose turns end at once. `onSend` can call the command tools.
final class StandInCommander: CommanderSession, @unchecked Sendable {
    var onNote: (@Sendable (String) -> Void)?
    var onReply: (@Sendable (String) -> Void)?
    var onExit: (@Sendable (String) -> Void)?
    var onSend: ((String) async -> Void)?
    var turnOutcome: AgentTurnOutcome = .completed
    private let lock = NSLock()
    private var messages: [String] = []
    private(set) var started = false
    private(set) var stopped = false
    let secret: String

    init(secret: String) { self.secret = secret }

    var sent: [String] { lock.withLock { messages } }

    func start() async throws { started = true }

    func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
        lock.withLock { messages.append(text) }
        await onSend?(text)
        return turnOutcome
    }

    func stop() { stopped = true }
}

/// Speaks the tool socket the way `airoom-command` does.
final class ToolClient: @unchecked Sendable {
    private let socket: LineSocket
    private let lock = NSLock()
    private var waiting: [String: CheckedContinuation<CommandLinkMessage?, Never>] = [:]
    private var closed = false

    init(path: String, secret: String, server: CommandTools.Server) throws {
        socket = try XCTUnwrap(LineSocket.connect(to: path))
        socket.send(CommandLinkMessage(kind: .hello, secret: secret, server: server.rawValue).encoded())
        let thread = Thread { [weak self, socket] in
            socket.readLines { line in
                guard let message = CommandLinkMessage.parse(line), let id = message.id else { return }
                self?.take(id)?.resume(returning: message)
            }
            self?.closeAll()
        }
        thread.start()
    }

    deinit { socket.close() }

    private func take(_ id: String) -> CheckedContinuation<CommandLinkMessage?, Never>? {
        lock.withLock { waiting.removeValue(forKey: id) }
    }

    private func closeAll() {
        let all = lock.withLock { () -> [CheckedContinuation<CommandLinkMessage?, Never>] in
            closed = true
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        all.forEach { $0.resume(returning: nil) }
    }

    /// The reply's text, prefixed with "ERROR: " for an error; nil if the link closed.
    func call(_ tool: String, _ arguments: [String: Any] = [:]) async -> String? {
        let id = UUID().uuidString
        let json = String(data: try! JSONSerialization.data(withJSONObject: arguments), encoding: .utf8)!
        let reply = await withCheckedContinuation { (continuation: CheckedContinuation<CommandLinkMessage?, Never>) in
            let isClosed = lock.withLock { () -> Bool in
                if closed { return true }
                waiting[id] = continuation
                return false
            }
            if isClosed { continuation.resume(returning: nil); return }
            socket.send(CommandLinkMessage(kind: .call, id: id, tool: tool, arguments: json).encoded())
        }
        guard let reply else { return nil }
        return (reply.isError == true ? "ERROR: " : "") + (reply.text ?? "")
    }

    func close() { socket.close() }
}

extension CLIRunOptions {
    /// The worker's socket and secret, from its tool server's launch.
    var workerLink: (path: String, secret: String)? {
        guard let tools = worker?.tools, let index = tools.arguments.firstIndex(of: "--socket"), index + 1 < tools.arguments.count,
              let secret = tools.environment[CommandHub.secretVariable] else { return nil }
        return (tools.arguments[index + 1], secret)
    }
}
