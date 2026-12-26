import Foundation

/// What is known of the recording and the stream this show asked OBS for. Only bookkeeping:
/// OBS's ordered events and replies go in, and it never starts, stops or reports anything.
struct OBSOutputLedger {
    typealias Output = OBSOutputEvent.Output

    private enum Phase {
        case requested, starting, awaitingStartReply, active, stopRequested, stopping, retryable, needsConfirmation
    }

    private struct StartAttempt {
        let id = UUID()
        var accepted = false
    }

    enum Effect {
        case ignored, changed
        /// The output is running and OBS accepted our Start: from now on a stop may be sent.
        case running
    }

    private var phases: [Output: Phase] = [:]
    private var lifecycles: [Output: UUID] = [:]
    private var attempts: [Output: StartAttempt] = [:]
    /// Outputs OBS reported stopped after the show asked for it.
    private(set) var confirmedStops: Set<Output> = []

    var isEmpty: Bool { phases.isEmpty }
    /// Every output not known to have stopped.
    var open: Set<Output> { Set(phases.keys) }
    var active: Set<Output> { Set(phases.filter { $0.value == .active }.keys) }
    var hasRetryable: Bool { phases.values.contains(.retryable) }
    /// OBS is stopping everything this show asked for and only STOPPED is missing.
    var onlyAwaitsStopped: Bool { !phases.isEmpty && phases.values.allSatisfy { $0 == .stopping } }

    #if os(Windows)
    /// A late event or reply on this connection could still authorize a matching Stop.
    var hasPendingStart: Bool {
        phases.values.contains { $0 == .requested || $0 == .starting || $0 == .awaitingStartReply }
    }
    #endif

    /// The public OBS API cannot identify an output acquired across a broken connection.
    mutating func loseConnection() {
        for output in phases.keys { phases[output] = .needsConfirmation }
        lifecycles.removeAll()
        attempts.removeAll()
    }

    // MARK: Starting

    mutating func request(_ output: Output) -> UUID {
        let attempt = StartAttempt()
        attempts[output] = attempt
        phases[output] = .requested
        return attempt.id
    }

    /// Start was never sent, so nothing needs a matching Stop.
    mutating func withdraw(_ output: Output) {
        attempts.removeValue(forKey: output)
        phases.removeValue(forKey: output)
    }

    func isCurrent(_ attempt: UUID, for output: Output) -> Bool { attempts[output]?.id == attempt }
    func awaitsReply(_ output: Output) -> Bool { attempts[output]?.accepted == false }

    mutating func accept(_ output: Output) { attempts[output]?.accepted = true }

    /// STARTED arrived before the reply did; true when that made the output active.
    mutating func activateAfterReply(_ output: Output) -> Bool {
        guard phases[output] == .awaitingStartReply else { return false }
        phases[output] = .active
        return true
    }

    mutating func forget(_ output: Output) {
        phases.removeValue(forKey: output)
        lifecycles.removeValue(forKey: output)
        attempts.removeValue(forKey: output)
    }

    // MARK: Events

    mutating func record(_ event: OBSOutputEvent, stopRequested: Bool) -> Effect {
        let output = event.output
        guard let phase = phases[output], phase != .needsConfirmation else { return .ignored }
        if phase != .requested, lifecycles[output] != event.lifecycle {
            phases[output] = .needsConfirmation
            lifecycles.removeValue(forKey: output)
            return .changed
        }
        let accepted = attempts[output]?.accepted == true
        switch (phase, event.state) {
        case (.requested, .starting):
            guard let lifecycle = event.lifecycle else { return .ignored }
            lifecycles[output] = lifecycle
            phases[output] = .starting
        case (.starting, .started):
            phases[output] = accepted ? .active : .awaitingStartReply
            if accepted { return .running }
        case (.requested, .started):
            // With no STARTING event, this might be a manual output that appeared after our request.
            phases[output] = .needsConfirmation
        case (.awaitingStartReply, .stopping), (.awaitingStartReply, .stopped):
            phases[output] = .needsConfirmation
        case (.starting, .stopping) where !accepted, (.starting, .stopped) where !accepted:
            phases[output] = .needsConfirmation
        case (.starting, .stopping), (.active, .stopping), (.retryable, .stopping), (.stopRequested, .stopping):
            phases[output] = .stopping
        case (.starting, .stopped), (.active, .stopped), (.retryable, .stopped),
             (.stopRequested, .stopped), (.stopping, .stopped):
            forget(output)
            if stopRequested { confirmedStops.insert(output) }
        default:
            return .ignored
        }
        return .changed
    }

    // MARK: Stopping

    /// Only an output this show started, on this connection, may be stopped.
    func canStop(_ output: Output, retrying: Bool) -> Bool {
        phases[output] == .active || (retrying && phases[output] == .retryable)
    }

    func lifecycle(of output: Output) -> UUID? { lifecycles[output] }

    mutating func requestStop(_ output: Output) { phases[output] = .stopRequested }

    /// OBS said the output is not active. That can describe a transition: wait for the ordered STOPPED event.
    mutating func awaitStopped(_ output: Output) { phases[output] = .stopping }

    /// OBS accepted Stop; an event may already have moved the output on.
    mutating func acceptStop(_ output: Output) {
        if phases[output] == .stopRequested { phases[output] = .stopping }
    }

    mutating func failStop(_ output: Output) {
        guard let phase = phases[output], [.active, .stopRequested, .retryable].contains(phase) else { return }
        phases[output] = .retryable
    }
}
