import Foundation

/// A one-off writing assignment. The lead remains responsible for the plan and
/// dispute rulings. A task author may describe the finished work.
package struct ProjectWritingHandoff {
    package enum Kind { case round, summary }
    package let kind: Kind
    package let candidates: [MemberID]

    /// Read-only: asking for the buttons must never add a wait or refresh an
    /// account. The coordinator checks the live quota again on submission.
    package init?(flow: ProjectFlow, from agent: MemberID, archive: SavedState,
                  blocked: (MemberID) -> Bool = { _ in false }) {
        // A process exit can leave a resumable job without an explicit pause.
        guard flow.canContinue, flow.lead == agent, flow.quotaWaits.contains(where: { $0.agent == agent }),
              let plan = flow.plan, let round = flow.activeRound else { return nil }
        if flow.lacksSummary {
            kind = .summary
        } else {
            guard flow.step == .executing, round.status == .checking, plan.isFinished(round) else { return nil }
            kind = .round
        }
        candidates = flow.handoffCandidates(from: agent, archive: archive, blocked: blocked)
    }
}

extension ProjectFlow {
    /// Both a task replacement and a one-off writer need an available, independent account.
    fileprivate func handoffCandidates(from agent: MemberID, archive: SavedState,
                                       blocked: (MemberID) -> Bool) -> [MemberID] {
        let accounts = Set(quotaWaits.filter { !$0.ready }.map { archive.executor(of: $0.agent) })
        return members.filter { other in
            guard agent != other, let card = archive.members.first(where: { $0.agent == other }) else { return false }
            return card.enabled && card.executor != .unavailable && !accounts.contains(card.executor) && !blocked(other)
        }
    }
}

/// The exact tasks offered to a replacement. An old button must not delegate a
/// report instead, or transfer work added after the owner saw the button.
package struct ProjectTaskHandoff: Equatable {
    private let roundID: UUID
    private let taskIDs: [UUID]
    let indices: [Int]
    package let candidates: [MemberID]

    package init?(flow: ProjectFlow, from agent: MemberID, archive: SavedState,
                  blocked: (MemberID) -> Bool = { _ in false }) {
        guard flow.step == .executing, let round = flow.activeRound, let plan = flow.plan else { return nil }
        let waiting = flow.quotaWaits.contains { $0.agent == agent }
        // An ordinary failed task can be reassigned without a quota wait. Reopening
        // a stopped report, however, requires an actual wait for the task owner.
        guard round.status == .executing || (round.status == .checking && waiting) else { return nil }
        let positions = plan.tasks.indices.filter { i in
            let task = plan.tasks[i]
            return task.roundKey == round.key && task.member == agent && [.pending, .failed, .fixing].contains(task.status)
        }
        guard !positions.isEmpty else { return nil }
        roundID = round.id
        taskIDs = positions.map { plan.tasks[$0].id }
        indices = positions
        candidates = waiting ? flow.handoffCandidates(from: agent, archive: archive, blocked: blocked)
                             : flow.members.filter { $0 != agent }
    }
}
