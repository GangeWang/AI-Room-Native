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

    var busyAgents: Set<MemberID> { state.busyAgents }
    var roomRunning: Bool { state.roomRunning }
    var roundtableRunning: Bool { state.roundtableRunning }
    var projectBusy: Bool { state.projectBusy }
    var flowRunning: Bool { state.flowRunning }
    var liveActive: Bool { state.liveActive }
    var commandRoomRunning: Bool { state.commandRoomRunning }

    var anythingRunning: Bool { state.anythingRunning }

    func isDeskIdle(_ agent: MemberID) -> Bool { state.isDeskIdle(agent) }
}
