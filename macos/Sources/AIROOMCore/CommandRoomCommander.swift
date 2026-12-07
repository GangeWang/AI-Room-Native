import Foundation

/// Holds one commander conversation and controls when queued messages can be sent.
@MainActor
final class CommandRoomCommander {
    enum Event {
        case reply(String)
        case note(String)
        case exited(String, executor: Executor)
        case messageNotSent
        case turnEnded(AgentTurnOutcome, executor: Executor)
    }

    private var connection: (id: UUID, session: any CommanderSession, executor: Executor)?
    private var outbox: [String] = []
    private var turn: Task<Void, Never>?
    private let onEvent: (Event) -> Void
    private(set) var isBusy = false

    init(onEvent: @escaping (Event) -> Void) { self.onEvent = onEvent }

    var isOpen: Bool { connection != nil }

    func start(_ session: any CommanderSession, executor: Executor, starting: () -> Void, failed: () -> Void) async throws -> Bool {
        let id = UUID()
        session.onReply = callback(for: id) { .reply($0) }
        session.onNote = callback(for: id) { .note($0) }
        session.onExit = callback(for: id) { .exited($0, executor: executor) }
        connection = (id, session, executor)
        isBusy = true
        outbox.removeAll()
        starting()
        do {
            try await session.start()
        } catch {
            if connection?.id == id {
                detach()
                failed()
            }
            throw error
        }
        guard connection?.id == id else { session.stop(); return false }
        return true
    }

    /// The opening brief goes before messages queued during startup.
    func prime(_ brief: String) {
        outbox.insert(brief, at: 0)
        isBusy = false
    }

    func enqueue(_ text: String) { outbox.append(text) }

    func sendNext(timeout: TimeInterval, authorize: () -> Bool) {
        guard let (id, session, _) = connection, !isBusy, !outbox.isEmpty, authorize() else { return }
        let text = outbox.joined(separator: "\n\n")
        outbox.removeAll()
        isBusy = true
        turn = Task { @MainActor [weak self] in
            let outcome = await session.sendAndAwaitTurn(text, timeout: timeout)
            await withCheckedContinuation { (handled: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { [weak self] in
                    self?.turnEnded(outcome, for: id)
                    handled.resume()
                }
            }
        }
    }

    func stop() {
        connection?.session.stop()
        detach()
        outbox.removeAll()
    }

    func stopUnfinishedTurn(revoke: () -> Void) {
        let session = connection?.session
        detach()
        revoke()
        session?.stop()
    }

    func drainTurn() async { await turn?.value }

    private func detach() {
        connection = nil
        isBusy = false
    }

    private func turnEnded(_ outcome: AgentTurnOutcome, for id: UUID) {
        // Refunds still apply after disconnection. Publish first, since the room
        // may stop in response to an archive update.
        if outcome == .notSent { onEvent(.messageNotSent) }
        guard let connection, connection.id == id else { return }
        turn = nil
        isBusy = false
        onEvent(.turnEnded(outcome, executor: connection.executor))
    }

    /// Enqueue replies, notes, exit and turn outcomes on the same FIFO.
    private func callback(for id: UUID, makeEvent: @escaping @Sendable (String) -> Event) -> @Sendable (String) -> Void {
        { [weak self] text in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.connection?.id == id else { return }
                let event = makeEvent(text)
                if case .exited = event { self.detach() }
                self.onEvent(event)
            }
        }
    }
}
