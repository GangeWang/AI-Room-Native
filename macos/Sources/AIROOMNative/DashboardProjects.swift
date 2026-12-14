import AIROOMCore

/// The workspace lists current flows first and keeps older records in a separate sheet.
/// Keep the four-row preview independent of the total shown in the header.
struct DashboardProjects {
    let count: Int
    let flows: ArraySlice<ProjectFlow>
    let legacy: ArraySlice<ProjectRecord>

    init(_ state: SavedState) {
        let limit = 4
        count = state.projectFlows.count + state.projects.count
        flows = state.projectFlows.prefix(limit)
        legacy = state.projects.prefix(limit - flows.count)
    }

    static func status(for flow: ProjectFlow, language: InterfaceLanguage) -> String {
        if flow.step == .executing && flow.paused {
            return language == .english ? "Paused" : "已暫停"
        }
        guard language == .english else { return flow.step.title }
        switch flow.step {
        case .discussion: return "Discussion"
        case .leader: return "Choose lead"
        case .plan: return "Plan"
        case .executing: return "Running"
        case .acceptance: return "Awaiting review"
        case .completed: return "Completed"
        }
    }
}
