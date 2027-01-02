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
    /// What a call ends with. Whoever takes the call off `waiting` is the only one to end it.
    private enum End { case reply(CommandLinkMessage), closed, overdue }
    struct Overdue: Error {}
    struct Unfinished: Error, CustomStringConvertible {
        let description: String
    }

    private let send: @Sendable (Data) -> Void
    private let hangUp: @Sendable () -> Void
    private let now: @Sendable () -> ContinuousClock.Instant
    /// A send blocks while the other side does not read. Here it holds up only the sends behind it.
    private let outbox = DispatchQueue(label: "tool client")
    private let lock = NSLock()
    private var waiting: [String: (wait: CheckedContinuation<End, Never>, deadline: ContinuousClock.Instant?)] = [:]
    private var closed = false

    convenience init(path: String, secret: String, server: CommandTools.Server) throws {
        let socket = try XCTUnwrap(LineSocket.connect(to: path))
        socket.send(CommandLinkMessage(kind: .hello, secret: secret, server: server.rawValue).encoded())
        self.init(send: { socket.send($0) }, hangUp: { socket.close() })
        let thread = Thread { [weak self] in
            socket.readLines { self?.receive($0) }
            self?.closeAll()
        }
        thread.start()
    }

    /// Without a socket: the other side calls `receive`.
    init(send: @escaping @Sendable (Data) -> Void, hangUp: @escaping @Sendable () -> Void = {},
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.send = send
        self.now = now
        self.hangUp = hangUp
    }

    deinit { hangUp() }

    var openCalls: Int { lock.withLock { waiting.count } }

    func receive(_ line: Data) {
        guard let message = CommandLinkMessage.parse(line), let id = message.id else { return }
        end(id, with: .reply(message))
    }

    /// A call that is over its limit has no other end, also when its timer comes late.
    private func end(_ id: String, with end: End) {
        guard let call = lock.withLock({ waiting.removeValue(forKey: id) }) else { return }
        call.wait.resume(returning: isOver(call.deadline) ? .overdue : end)
    }

    private func isOver(_ deadline: ContinuousClock.Instant?) -> Bool { deadline.map { now() >= $0 } ?? false }

    private func closeAll() {
        let all = lock.withLock { () -> [CheckedContinuation<End, Never>] in
            closed = true
            defer { waiting = [:] }
            return waiting.values.map(\.wait)
        }
        all.forEach { $0.resume(returning: .closed) }
    }

    /// The reply's text, prefixed with "ERROR: " for an error; nil if the link closed.
    func call(_ tool: String, _ arguments: [String: Any] = [:]) async -> String? {
        guard case .reply(let reply) = await end(of: tool, arguments, by: nil) else { return nil }
        return Self.text(reply)
    }

    /// The same for a caller with a time limit: a reply that comes later does not count, and is not waited for.
    func call(_ tool: String, _ arguments: [String: Any], by deadline: ContinuousClock.Instant) async throws -> String? {
        switch await end(of: tool, arguments, by: deadline) {
        case .reply(let reply): return Self.text(reply)
        case .closed: return nil
        case .overdue: throw Overdue()
        }
    }

    private static func text(_ reply: CommandLinkMessage) -> String {
        (reply.isError == true ? "ERROR: " : "") + (reply.text ?? "")
    }

    private func end(of tool: String, _ arguments: [String: Any], by deadline: ContinuousClock.Instant?) async -> End {
        let id = UUID().uuidString
        let json = String(data: try! JSONSerialization.data(withJSONObject: arguments), encoding: .utf8)!
        var timer: Task<Void, any Error>?
        defer { timer?.cancel() }
        return await withCheckedContinuation { continuation in
            let isClosed = lock.withLock { () -> Bool in
                if closed { return true }
                waiting[id] = (continuation, deadline)
                return false
            }
            if isClosed { continuation.resume(returning: .closed); return }
            if let deadline {
                timer = Task { [weak self] in
                    try await Task.sleep(until: deadline, clock: .continuous)
                    self?.end(id, with: .overdue)
                }
            }
            let line = CommandLinkMessage(kind: .call, id: id, tool: tool, arguments: json).encoded()
            outbox.async { [weak self, send] in
                // Nobody waits for it any more when it had to queue for too long.
                guard self?.isWanted(id) == true else { return }
                send(line)
            }
        }
    }

    private func isWanted(_ id: String) -> Bool {
        lock.withLock { waiting[id] }.map { !isOver($0.deadline) } ?? false
    }

    /// Waits as commanders are told to: `wait` may answer that a task is still going, and is then asked again.
    /// `limit` covers all of it, the last reply too. It is only for a task that never ends: how long real git
    /// takes in one is not what the tests are about. The last reply says where the task is, so nothing more is asked.
    func finish(_ id: String, asking seconds: Int = 10, within limit: Duration = .seconds(60)) async throws -> String {
        let deadline = ContinuousClock.now + limit
        var last = "none"
        while true {
            let left = max(1, Int(ContinuousClock.now.duration(to: deadline).components.seconds))
            let reply: String?
            do {
                reply = try await call("wait", ["task_ids": [id], "timeout_seconds": min(seconds, left)], by: deadline)
            } catch {
                throw Unfinished(description: "The task did not end within \(limit). Last reply to wait: \(last)")
            }
            guard let reply else { throw Unfinished(description: "The link is closed. Last reply to wait: \(last)") }
            if reply.hasPrefix(id) { return reply }
            guard reply.hasPrefix("還沒結束") else { throw Unfinished(description: "Not a reply to wait for: \(reply)") }
            last = reply
        }
    }

    func close() { hangUp() }
}

extension CLIRunOptions {
    /// The worker's socket and secret, from its tool server's launch.
    var workerLink: (path: String, secret: String)? {
        guard let tools = worker?.tools, let index = tools.arguments.firstIndex(of: "--socket"), index + 1 < tools.arguments.count,
              let secret = tools.environment[CommandHub.secretVariable] else { return nil }
        return (tools.arguments[index + 1], secret)
    }
}
