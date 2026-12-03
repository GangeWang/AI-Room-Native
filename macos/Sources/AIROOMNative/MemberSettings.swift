import AIROOMCore

@MainActor
enum MemberSettings {
    /// Member defaults reach every CLI call; chosen colors reach every view.
    static func apply(_ state: SavedState, to runner: any CLIRunning) {
        for member in state.members {
            runner.setDefaults(member.agent, executor: member.executor, model: member.defaultModel, effort: member.defaultEffort)
        }
        MemberDirectory.cards = Dictionary(state.members.map { ($0.agent, $0) }, uniquingKeysWith: { first, _ in first })
        MemberDirectory.formerNames = state.formerMembers
    }
}
