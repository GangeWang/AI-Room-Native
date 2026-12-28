import AIROOMCore
import AIROOMIdentity
import Foundation

/// The host remembers the tasks behind each open page's quota buttons. Only
/// the ticket and the eligible replacements travel to the client.
@MainActor
final class ProjectTaskOffers {
    struct Offer: Encodable, Equatable {
        let ticket: UUID, candidates: [MemberID]
    }

    private struct Request: Decodable {
        let project: UUID, from: MemberID, to: MemberID
        let ticket: UUID?
    }

    private struct Selection: Equatable {
        let project: UUID, wait: UUID?
        let status: FlowRoundStatus, paused: Bool
        // Includes the round, exact tasks and candidates.
        let tasks: ProjectTaskHandoff
    }

    private struct Card {
        let ticket = UUID()
        let shown: Selection
        var flow: ProjectFlow
        let acceptsUnticketed: Bool
    }

    private let door: ProjectDoor
    private var host: WorkstationHost { door.host }
    private var pages: [String: [MemberID: Card]] = [:]

    init(door: ProjectDoor) { self.door = door }

    func close(_ key: String) { pages[key] = nil }

    private func selection(_ flow: ProjectFlow, from agent: MemberID, at now: Date) -> Selection? {
        guard let round = flow.activeRound,
              let tasks = host.projectFlow.taskHandoff(for: flow, from: agent, blocked: {
                  QuotaSignal.blocks(host.quotas.quota(of: $0), now: now)
              }) else { return nil }
        return Selection(project: flow.id, wait: flow.quotaWaits.first { $0.agent == agent }?.id,
                         status: round.status, paused: flow.paused, tasks: tasks)
    }

    func offers(_ flow: ProjectFlow?, key: String, at now: Date = .now) -> [MemberID: Offer] {
        guard let flow, !flow.quotaWaits.isEmpty else { close(key); return [:] }
        var current: [MemberID: Card] = [:]
        for wait in flow.quotaWaits {
            guard let live = selection(flow, from: wait.agent, at: now) else { continue }
            let old = pages[key]?[wait.agent]
            if var old, old.shown == live {
                // Another wait can disappear while its member is still blocked.
                // Keep the button's ticket, but compare against the latest redraw.
                old.flow = flow
                current[wait.agent] = old
            } else {
                current[wait.agent] = Card(shown: live, flow: flow, acceptsUnticketed: old == nil)
            }
        }
        pages[key] = current
        return current.mapValues { Offer(ticket: $0.ticket, candidates: $0.shown.tasks.candidates) }
    }

    func add(to commands: HostCommands) {
        commands.on("projects.handOver") { [self] (with: Request) in
            let flow = try door.flow(with.project)
            if with.ticket == nil, flow.step != .executing { throw door.refusal(.otherStep) }
            try host.mustBePersistent()
            try door.requireClearWrite(flow.id)
            try door.member(with.from, of: flow)
            try door.member(with.to, of: flow)
            try validate(with, in: flow)

            try door.carryOut { host.projectFlow.handOverQuotaWork(flow.id, from: with.from, to: with.to) }
            // A transfer may queue behind a different project, so verify ownership directly.
            guard Self.transferred(flow, from: with.from, to: with.to, in: host.archive) else { throw door.refusal(.notCarriedOut) }
        }
    }

    /// Subtract only tasks the named member actually received. Applying the
    /// core's rule to the original round keeps even a partial transfer visible.
    static func transferred(_ flow: ProjectFlow, from: MemberID, to: MemberID, in archive: SavedState) -> Bool {
        guard let round = flow.activeRound, let after = archive.projectFlows.first(where: { $0.id == flow.id })?.plan else { return false }
        let received = Set(after.tasks(in: round).filter { $0.member == to }.map(\.id))
        var remaining = flow
        remaining.plan?.tasks.removeAll { received.contains($0.id) }
        return ProjectTaskHandoff(flow: remaining, from: from, archive: archive) == nil
    }

    private func validate(_ request: Request, in flow: ProjectFlow) throws {
        let now = Date.now
        guard let live = selection(flow, from: request.from, at: now) else {
            throw door.refusal(request.ticket == nil ? .nothingToHandOver : .handoffChanged)
        }
        if request.ticket == nil, live.wait == nil {
            // An ordinary failed task can be reassigned without a quota card.
            guard let round = flow.activeRound,
                  flow.plan?.tasks(in: round).contains(where: { $0.member == request.from && $0.status == .failed }) == true
            else { throw door.refusal(.handoffChanged) }
        } else {
            let cards = pages.values.compactMap { $0[request.from] }.filter {
                $0.shown.project == flow.id && (request.ticket == nil || $0.ticket == request.ticket)
            }
            // A third member's quota can reset without a redraw. Compare both
            // project snapshots at the same instant, using the same live quotas.
            guard !cards.isEmpty, cards.allSatisfy({
                (request.ticket != nil || $0.acceptsUnticketed) &&
                    selection($0.flow, from: request.from, at: now) == live
            }) else { throw door.refusal(.handoffChanged) }
            // A newly eligible member still needs a button that offered them.
            guard cards.allSatisfy({ $0.shown.tasks.candidates.contains(request.to) }) else {
                throw door.refusal(.handoffUnavailable)
            }
        }
        guard live.tasks.candidates.contains(request.to) else { throw door.refusal(.handoffUnavailable) }
    }
}
