import Foundation
import XCTest
@testable import AIROOMCore

/// A CLI runner whose runs are scripted by the test. A script can edit the
/// worktree and call the worker's tools through the real socket.
final class ScriptedRunner: CLITaskRunning, @unchecked Sendable {
    struct Request {
        let id: UUID
        let agent: MemberID
        let prompt: String
        let settings: NativeSettings
        let access: ExecutionAccess
        let options: CLIRunOptions
    }

    var script: (Request) async throws -> String = { _ in "done" }
    var images: [GeneratedImagePayload] = []
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var cancelled: Set<UUID> = []
    private var cancelWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    var requests: [Request] { lock.withLock { recorded } }
    var cancellations: Set<UUID> { lock.withLock { cancelled } }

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
        return CLIRunResult(text: try await script(request), images: images)
    }
}

/// A commander with immediate or manually released turns.
final class StandInCommander: CommanderSession, @unchecked Sendable {
    var onNote: (@Sendable (String) -> Void)?
    var onReply: (@Sendable (String) -> Void)?
    var onExit: (@Sendable (String) -> Void)?
    let secret: String

    private let lock = NSLock()
    private var messages: [String] = []
    private var didStart = false
    private var didStop = false
    private var holding = false
    private var waiting: [UUID: CheckedContinuation<AgentTurnOutcome, Never>] = [:]

    init(secret: String) { self.secret = secret }

    var sent: [String] { lock.withLock { messages } }
    var started: Bool { lock.withLock { didStart } }
    var stopped: Bool { lock.withLock { didStop } }

    func start() async throws { lock.withLock { didStart = true } }
    func holdTurns() { lock.withLock { holding = true } }

    func releaseTurns(with outcome: AgentTurnOutcome = .completed) {
        let all = lock.withLock {
            holding = false
            return takeWaiters()
        }
        for waiter in all { waiter.resume(returning: outcome) }
    }

    func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediate = lock.withLock { () -> AgentTurnOutcome? in
                    guard !didStop, !Task.isCancelled else { return .notSent }
                    messages.append(text)
                    guard holding else { return .completed }
                    waiting[id] = continuation
                    return nil
                }
                if let immediate { continuation.resume(returning: immediate) }
            }
        } onCancel: {
            let waiter = self.lock.withLock { self.waiting.removeValue(forKey: id) }
            waiter?.resume(returning: .completionUnconfirmed)
        }
    }

    func stop() {
        let all = lock.withLock {
            didStop = true
            return takeWaiters()
        }
        for waiter in all { waiter.resume(returning: .completionUnconfirmed) }
    }

    /// Called with the lock held.
    private func takeWaiters() -> [CheckedContinuation<AgentTurnOutcome, Never>] {
        let all = Array(waiting.values)
        waiting.removeAll()
        return all
    }
}

final class StandInToolLink: CommandRoomToolLink {
    let path = "/fixture/command-room.sock"
    private(set) var registered: [CommandCaller] = []
    private(set) var stopped = false

    func register(_ caller: CommandCaller, english: Bool) -> String {
        registered.append(caller)
        return "fixture-secret"
    }

    func revoke(_ caller: CommandCaller) { registered.removeAll { $0 == caller } }
    func stop() { stopped = true; registered.removeAll() }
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
