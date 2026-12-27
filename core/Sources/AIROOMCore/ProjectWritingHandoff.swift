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
        let accounts = Set(flow.quotaWaits.filter { !$0.ready }.map { archive.executor(of: $0.agent) })
        candidates = flow.members.filter { other in
            guard agent != other, let card = archive.members.first(where: { $0.agent == other }) else { return false }
            return card.enabled && card.executor != .unavailable && !accounts.contains(card.executor) && !blocked(other)
        }
    }
}
