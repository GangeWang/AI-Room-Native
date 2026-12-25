import AIROOMCore
import AIROOMWording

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
        return ProjectLabels(language: language).step(flow.step)
    }
}
