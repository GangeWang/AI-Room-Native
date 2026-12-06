import Foundation

/// Optional, cancellable discovery needed before starting a CLI.
final class AgentSessionPreflight: Sendable {
    let read: @Sendable () async throws -> [String]
    let cancel: @Sendable () -> Void

    init(read: @escaping @Sendable () async throws -> [String], cancel: @escaping @Sendable () -> Void) {
        self.read = read
        self.cancel = cancel
    }
}

struct AgentSessionProcessOptions {
    let arguments: [String]
    var environment: [String: String] = [:]
    var bindState: () -> Void = {}
}

/// A CLI's messages and handshake. The session owns the process, delivery and state lock.
protocol AgentSessionWire: Sendable {
    func preflight(binary: URL) -> AgentSessionPreflight?
    func processOptions(discovered: [String]) throws -> AgentSessionProcessOptions
    func didLaunch(on session: AgentSession)
    func send(_ text: String, turn: [UUID], on session: AgentSession)
    func receive(_ frame: [String: Any], on session: AgentSession)

    // Invoked with the session state lock held.
    func clearTurn()
    func didStop()
}

extension AgentSessionWire {
    func preflight(binary: URL) -> AgentSessionPreflight? { nil }
    func clearTurn() {}
    func didStop() {}
}
