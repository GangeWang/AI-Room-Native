import Foundation

/// What is running right now across the app's features. Features that must not overlap
/// (a lounge reply and a live show, a member's desk and its life updates) check it here.
@MainActor
public final class ActivityState {
    /// Single callback retained for existing clients. Package observers register independently.
    public var onWillChange: (() -> Void)?

    private let changes = WillChangeObservers()

    /// Retain the returned subscription to receive changes before the flags are updated.
    package func observeWillChange(_ body: @escaping () -> Void) -> WillChangeSubscription {
        changes.observe(body)
    }

    public var busyAgents: Set<MemberID> = [] { willSet { changes.send(legacy: onWillChange) } }
    public var roomRunning = false { willSet { changes.send(legacy: onWillChange) } }
    public var roundtableRunning = false { willSet { changes.send(legacy: onWillChange) } }
    public var projectBusy = false { willSet { changes.send(legacy: onWillChange) } }
    public var flowRunning = false { willSet { changes.send(legacy: onWillChange) } }
    // A broadcast starts only after an explicit action and never resumes at launch.
    public var liveActive = false { willSet { changes.send(legacy: onWillChange) } }
    /// A command room's commander or one of its tasks is running.
    public var commandRoomRunning = false { willSet { changes.send(legacy: onWillChange) } }

    public init() {}

    public var anythingRunning: Bool {
        !busyAgents.isEmpty || roomRunning || roundtableRunning || projectBusy || flowRunning || liveActive || commandRoomRunning
    }

    /// This is the per-member desk check. Other workflows retain their own gates.
    public func isDeskIdle(_ agent: MemberID) -> Bool {
        !busyAgents.contains(agent)
    }
}
