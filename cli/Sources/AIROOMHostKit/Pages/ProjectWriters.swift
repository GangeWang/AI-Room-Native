import AIROOMCore
import AIROOMIdentity
import Foundation

/// A quota wait can offer a single report or summary. Keep that command
/// distinct from reassignment of tasks, and check the displayed offer again.
@MainActor
struct ProjectWriters {
    let door: ProjectDoor
    private var host: WorkstationHost { door.host }

    struct Offer: Encodable, Equatable {
        let wait: UUID, round: UUID
        let step: String, kind: String
        let candidates: [MemberID]
    }

    private struct Request: Decodable {
        let project: UUID, from: MemberID, to: MemberID
        let wait: UUID, round: UUID
        let step: String, kind: String
    }

    func offer(_ wait: FlowQuotaWait, in flow: ProjectFlow) -> Offer? {
        guard !host.activity.flowRunning, let round = flow.activeRound,
              let writing = ProjectWritingHandoff(flow: flow, from: wait.agent, archive: host.archive,
                blocked: { QuotaSignal.blocks(host.quotas.quota(of: $0)) }) else { return nil }
        let kind = switch writing.kind {
        case .round: "round"
        case .summary: "summary"
        }
        return Offer(wait: wait.id, round: round.id, step: flow.step.rawValue, kind: kind, candidates: writing.candidates)
    }

    func add(to commands: HostCommands) {
        commands.on("projects.delegateWriting") { [self] (with: Request) in
            let flow = try door.quiet(with.project)
            try door.member(with.from, of: flow)
            try door.member(with.to, of: flow)
            guard let wait = flow.quotaWaits.first(where: { $0.id == with.wait && $0.agent == with.from }),
                  let live = offer(wait, in: flow), live.round == with.round,
                  live.step == with.step, live.kind == with.kind, live.candidates.contains(with.to)
            else { throw door.refusal(.writingChanged) }
            try door.carryOut { host.projectFlow.handOverQuotaWork(flow.id, from: with.from, to: with.to) }
            guard host.projectFlow.runningProjectID == flow.id else { throw door.refusal(.notCarriedOut) }
        }
    }
}
