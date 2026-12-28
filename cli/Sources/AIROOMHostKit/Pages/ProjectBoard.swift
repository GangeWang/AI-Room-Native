import AIROOMCore
import AIROOMIdentity
import Foundation

/// The tasks of a project for the board and the members' reports: one short card each. A report
/// or a review can be pages long and there can be sixty tasks, so the full text of one is sent
/// only when the owner opens it.
@MainActor
struct ProjectBoard {
    let door: ProjectDoor
    private var host: WorkstationHost { door.host }

    struct Card: Encodable, Equatable, Identifiable {
        let id: UUID, title: String, member: MemberID
        /// 0 to do, 1 in progress, 2 done.
        let column: Int
        let status: String, label: String
        let reviewer: String?, returns: Int, changes: Int, waivers: Int
        /// The lead decides on the author's disputes right now.
        let isLeadRuling: Bool
        /// The first line of why it failed; the rest is asked for.
        let failure: String?, hasReview: Bool
        let files: [String], findings: String, hasReport: Bool
    }
    private struct Which: Decodable { let project: UUID, task: UUID }

    func cards(_ flow: ProjectFlow) -> [Card] {
        let words = door.words, rulings = host.projectFlow.leadRulings
        return (flow.plan?.tasks ?? []).map { task in
            Card(id: task.id, title: words.projectNames.task(task.title), member: task.member, column: task.status.column,
                 status: task.status.rawValue, label: words.projectLabels.status(task.status),
                 reviewer: task.reviewer.map(host.archive.memberName), returns: task.returns, changes: task.changes.count, waivers: task.waivers,
                 isLeadRuling: rulings[task.id] != nil,
                 failure: task.status == .failed ? words.projects.taskFailureSummary(task) : nil,
                 hasReview: task.status == .failed && words.projectReview(task) != nil,
                 // As much as a card has room for.
                 files: Array(task.files.prefix(8)), findings: String(task.findings.prefix(300)), hasReport: !task.summary.isEmpty)
        }
    }

    func add(to commands: HostCommands) {
        commands.onAsk("projects.report") { [self] (with: Which) in
            try door.task(with.task, of: door.flow(with.project)).summary
        }
        // What the reviewer wrote when it could not be read as a review.
        commands.onAsk("projects.review") { [self] (with: Which) in
            door.words.projectReview(try door.task(with.task, of: door.flow(with.project))) ?? ""
        }
    }
}
