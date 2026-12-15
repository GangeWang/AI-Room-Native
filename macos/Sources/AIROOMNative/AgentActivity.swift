import Combine
import Foundation
import AIROOMCore

/// Publishes `ActivityState` to the views; the flags and their rules live in the core.
@MainActor
final class AgentActivity: ObservableObject {
    let state: ActivityState

    private var stateSubscription: WillChangeSubscription?

    init(state: ActivityState? = nil) {
        let state = state ?? ActivityState()
        self.state = state
        stateSubscription = state.observeWillChange { [weak self] in self?.objectWillChange.send() }
    }

    var busyAgents: Set<MemberID> {
        get { state.busyAgents }
        set { state.busyAgents = newValue }
    }
    var roomRunning: Bool {
        get { state.roomRunning }
        set { state.roomRunning = newValue }
    }
    var roundtableRunning: Bool {
        get { state.roundtableRunning }
        set { state.roundtableRunning = newValue }
    }
    var projectBusy: Bool {
        get { state.projectBusy }
        set { state.projectBusy = newValue }
    }
    var flowRunning: Bool {
        get { state.flowRunning }
        set { state.flowRunning = newValue }
    }
    var liveActive: Bool {
        get { state.liveActive }
        set { state.liveActive = newValue }
    }
    var commandRoomRunning: Bool {
        get { state.commandRoomRunning }
        set { state.commandRoomRunning = newValue }
    }

    var anythingRunning: Bool { state.anythingRunning }

    func isDeskIdle(_ agent: MemberID) -> Bool { state.isDeskIdle(agent) }
}
