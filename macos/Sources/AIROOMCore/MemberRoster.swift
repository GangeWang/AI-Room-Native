import Foundation

/// Who is on the team: adding, editing, resetting and removing members and choosing the
/// program each one runs on. A member who is working is not removed or switched.
@MainActor
public final class MemberRoster: SavedStateBacked {
    let state: any SavedStateHolding
    private let activity: ActivityState
    /// A line for the status bar.
    private let report: @MainActor (String) -> Void

    public init(state: any SavedStateHolding, activity: ActivityState, report: @escaping @MainActor (String) -> Void) {
        self.state = state
        self.activity = activity
        self.report = report
    }

    public func updateMember(_ member: MemberCard) {
        guard state.storageAvailable, let idx = archive.members.firstIndex(where: { $0.id == member.id }) else { return }
        archive.members[idx] = member.normalized()
        persist()
    }

    /// Back to the card's starting point: persona, memories, life, pictures and defaults are
    /// cleared; an added member gets its template's name, intro and color again. The program stays.
    public func resetMember(_ agent: MemberID) {
        guard state.storageAvailable, let index = archive.members.firstIndex(where: { $0.agent == agent }) else { return }
        let old = archive.members[index]
        var fresh = agent.isBuiltIn ? MemberCard(id: old.id, agent: agent, executor: old.executor, enabled: old.enabled)
            : MemberCard.added(from: old.look, executor: old.executor)
        fresh.id = old.id; fresh.agent = agent; fresh.enabled = old.enabled
        archive.members[index] = fresh
        persist()
    }

    /// Adds a member from a template (or blank) and returns their id.
    @discardableResult
    public func addMember(template: MemberTemplate?, executor: Executor, name: String) -> MemberID? {
        guard state.storageAvailable else { return nil }
        var card = MemberCard.added(from: template, executor: executor)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { card.name = trimmed }
        archive.addMember(card)
        persist()
        return card.agent
    }

    /// Removes a member and saves; false (with a reason on the status bar) when they are
    /// working or cannot be removed. The caller drops anything it keeps for them.
    @discardableResult
    public func removeMember(_ agent: MemberID) -> Bool {
        guard state.storageAvailable else { return false }
        guard activity.isDeskIdle(agent) else { report(t("這位成員正在工作，請先停止。")); return false }
        do {
            try archive.removeMember(agent)
            persist()
            return true
        } catch {
            report(error.localizedDescription)
            return false
        }
    }

    /// Switches the program a member runs on; their CLI conversations start afresh.
    public func setExecutor(_ executor: Executor, for agent: MemberID) {
        guard state.storageAvailable else { return }
        guard activity.isDeskIdle(agent) else { report(t("這位成員正在工作，請先停止。")); return }
        archive.setExecutor(executor, for: agent)
        persist()
    }
}
