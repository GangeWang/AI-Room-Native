import AIROOMCore
import Foundation

/// The end of a round: what it changed, and the owner's decision. Accepting writes these files into
/// the project folder, so the owner agrees to a list, and nothing is written when the list is another by then.
@MainActor
final class ProjectAcceptance {
    private let door: ProjectDoor
    private var host: WorkstationHost { door.host }
    /// Comparing two folders takes a while and the view is worked out many times a second.
    private var seen: (round: UUID, status: FlowRoundStatus, storage: StorageStatus, changes: [FileChange])?

    init(door: ProjectDoor) { self.door = door }

    struct Content: Encodable, Equatable {
        let number: Int, report: String
        /// The first hundred, as many as the page lists.
        let files: [FileChange], count: Int
        /// False once the round was accepted and only the summary is missing.
        let isOpen: Bool, remainingTasks: Int
    }
    private struct Accept: Decodable { let project: UUID, files: [FileChange], confirmation: UUID? }
    #if os(Windows)
    private let deletions = ProtectedDeletions()
    #endif
    private struct Return: Decodable { let project: UUID, note: String, reopening: ProjectReopeningPrompt.Answer? }
    private struct File: Decodable { let project: UUID, path: String }
    struct Sides: Encodable { let before: String, after: String }

    func content(_ flow: ProjectFlow, blocked: Bool) -> Content? {
        if blocked { seen = nil; return nil }
        guard flow.step == .acceptance, let round = flow.activeRound else { return nil }
        if seen?.round != round.id || seen?.status != round.status || seen?.storage != host.storage {
            seen = (round.id, round.status, host.storage, host.projectFlow.roundChanges(flow.id))
        }
        // The copy is gone after the files were written; the record of what they were stays.
        let changes = round.status == .accepted ? round.changes : seen?.changes ?? []
        return Content(number: flow.currentRound + 1, report: round.acceptanceReport, files: Array(changes.prefix(100)), count: changes.count,
                       isOpen: round.status == .awaitingAcceptance,
                       remainingTasks: flow.plan?.tasks(in: round).filter { $0.status != .done }.count ?? 0)
    }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        let engine = host.projectFlow
        // All of them, read again: this is the list the owner agrees to.
        commands.onAsk("projects.changes") { [self] (with: ProjectDoor.Which) in
            defer { changed() }
            let flow = try waiting(with.project), changes = engine.roundChanges(flow.id)
            if changes != seen?.changes { seen = nil }
            return changes
        }
        commands.onAsk("projects.preview") { [self] (with: File) in
            let flow = try door.flow(with.project)
            try host.mustBePersistent()
            guard let sides = engine.preview(flow.id, path: with.path) else { throw door.refusal(.noSuchFile) }
            let words = door.words.projects
            return Sides(before: words.preview(sides.before), after: words.preview(sides.after))
        }
        commands.on("projects.accept") { [self] (with: Accept) in
            // A failed acceptance can leave a journal without changing the saved plan.
            defer { seen = nil; changed() }
            let flow = try checked(with)
            try door.carryOut { engine.acceptRound(flow.id) }
        }
        #if os(Windows)
        commands.onAsk("projects.acceptReviewed") { [self] (with: Accept) in
            defer { seen = nil; changed() }
            let flow = try checked(with)
            return try deletions.run(with.confirmation, words: door.words) { review in
                try door.carryOut { engine.acceptRound(flow.id, review: review) }
                return nil
            }
        }
        #endif
        commands.on("projects.return") { [self] (with: Return) in
            defer { changed() }
            let decision = try door.reopening.take(with.reopening, project: with.project, action: .revise, text: with.note)
            let flow = try waiting(with.project)
            var returned = false
            try door.carryOut { returned = engine.returnRound(flow.id, opinion: with.note, decision: decision) }
            guard returned else { throw door.refusal(.notCarriedOut) }
        }
    }

    private func checked(_ request: Accept) throws -> ProjectFlow {
        let flow = try waiting(request.project)
        guard !flow.canContinue else { throw door.refusal(.otherStep) }
        guard host.projectFlow.roundChanges(flow.id) == request.files else { throw door.refusal(.filesChanged) }
        return flow
    }

    private func waiting(_ id: UUID) throws -> ProjectFlow {
        let flow = try door.quiet(id)
        guard flow.step == .acceptance, flow.activeRound?.status == .awaitingAcceptance else { throw door.refusal(.otherStep) }
        return flow
    }
}
