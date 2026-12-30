import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// The end of a round: what it changed, and the owner's decision. Accepting writes these files into
/// the project folder, so the owner agrees to a list, and nothing is written when the list is another by then.
@MainActor
final class ProjectAcceptance {
    private let door: ProjectDoor
    private var host: WorkstationHost { door.host }
    /// Comparing two folders takes a while and the view is worked out many times a second.
    private var seen: (project: UUID, round: FlowRound, storage: StorageStatus,
                       language: InterfaceLanguage, changes: ProjectRoundFiles)?

    init(door: ProjectDoor) { self.door = door }

    struct Content: Encodable, Equatable {
        let number: Int, report: String
        /// The first hundred, as many as the page lists.
        let files: [FileChange], count: Int?, readError: String?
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

    func close() { seen = nil }

    func content(_ flow: ProjectFlow, blocked: Bool) -> Content? {
        guard !blocked, flow.step == .acceptance, let round = flow.activeRound else {
            seen = nil
            return nil
        }
        // A revision can keep the round ID and finish between two renders.
        // Only reuse a listing for this project and the same saved report.
        let changes: ProjectRoundFiles
        if let seen, seen.project == flow.id, seen.round == round, seen.storage == host.storage,
           seen.language == host.archive.settings.language {
            changes = seen.changes
        } else {
            changes = refresh(flow)
        }
        return Content(number: flow.currentRound + 1, report: round.acceptanceReport,
                       files: Array(changes.files.prefix(100)), count: changes.count, readError: changes.readError,
                       isOpen: round.status == .awaitingAcceptance,
                       remainingTasks: flow.plan?.tasks(in: round).filter { $0.status != .done }.count ?? 0)
    }

    /// A failed scan costs as much as a successful one. Keep either result
    /// for rendering only. Retry and approval always read from disk.
    private func refresh(_ flow: ProjectFlow) -> ProjectRoundFiles {
        let result = ProjectRoundFiles(words: door.words.projects) { try host.projectFlow.roundChanges(flow.id) }
        seen = flow.activeRound.map { (flow.id, $0, host.storage, host.archive.settings.language, result) }
        return result
    }

    private func requiredChanges(_ flow: ProjectFlow) throws -> [FileChange] {
        let result = refresh(flow)
        if let error = result.readError { throw HostError("failed", error) }
        return result.files
    }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        let engine = host.projectFlow
        // All of them, read again: this is the list the owner agrees to.
        commands.onAsk("projects.changes") { [self] (with: ProjectDoor.Which) in
            defer { changed() }
            return try requiredChanges(waiting(with.project))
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
        guard try requiredChanges(flow) == request.files else { throw door.refusal(.filesChanged) }
        return flow
    }

    private func waiting(_ id: UUID) throws -> ProjectFlow {
        let flow = try door.quiet(id)
        guard flow.step == .acceptance, flow.activeRound?.status == .awaitingAcceptance else { throw door.refusal(.otherStep) }
        return flow
    }
}
