import Foundation

/// What is running right now across the app's features. Features that must not overlap
/// (a lounge reply and a live show, a member's desk and its life updates) check it here.
@MainActor
public final class ActivityState {
    /// Called before any flag changes.
    public var onWillChange: (() -> Void)?

    public var busyAgents: Set<MemberID> = [] { willSet { onWillChange?() } }
    public var roomRunning = false { willSet { onWillChange?() } }
    public var roundtableRunning = false { willSet { onWillChange?() } }
    public var projectBusy = false { willSet { onWillChange?() } }
    public var flowRunning = false { willSet { onWillChange?() } }
    // A broadcast starts only after an explicit action and never resumes at launch.
    public var liveActive = false { willSet { onWillChange?() } }
    /// A command room's commander or one of its tasks is running.
    public var commandRoomRunning = false { willSet { onWillChange?() } }

    public init() {}

    public var anythingRunning: Bool {
        !busyAgents.isEmpty || roomRunning || roundtableRunning || projectBusy || flowRunning || liveActive || commandRoomRunning
    }

    /// This is the per-member desk check. Other workflows retain their own gates.
    public func isDeskIdle(_ agent: MemberID) -> Bool {
        !busyAgents.contains(agent)
    }
}
