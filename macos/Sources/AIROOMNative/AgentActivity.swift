import Combine
import Foundation
import AIROOMCore

@MainActor
final class AgentActivity: ObservableObject {
    @Published var busyAgents: Set<MemberID> = []
    @Published var roomRunning = false
    @Published var roundtableRunning = false
    @Published var projectBusy = false
    @Published var flowRunning = false
    // A broadcast starts only after an explicit action and never resumes at launch.
    @Published var liveActive = false
    /// A command room's commander or one of its tasks is running.
    @Published var commandRoomRunning = false

    var anythingRunning: Bool {
        !busyAgents.isEmpty || roomRunning || roundtableRunning || projectBusy || flowRunning || liveActive || commandRoomRunning
    }

    /// This is the per-member desk check. Other workflows retain their own gates.
    func isDeskIdle(_ agent: MemberID) -> Bool {
        !busyAgents.contains(agent)
    }
}
