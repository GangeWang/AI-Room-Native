import AIROOMCore
import AIROOMWording
import Foundation

@MainActor
final class ProjectLimitPrompt {
    private struct Prompt: Encodable {
        let ready: Bool
        let number: UUID?
        let panel: RoundLimitPresentation.Panel?
    }
    private struct Answer: Decodable {
        let project: UUID, number: UUID
        let action: RoundLimitReview.Action
        let indices: [Int]
    }
    private struct Cancel: Decodable { let number: UUID }
    private var pending: (number: UUID, review: RoundLimitReview)?

    func close() { pending = nil }

    func add(to commands: HostCommands, door: ProjectDoor, changed: @escaping () -> Void) {
        let engine = door.host.projectFlow
        commands.onAsk("projects.reviewLimit") { [self] (input: ProjectDoor.Which) in
            close()
            let flow = try door.quiet(input.project)
            guard flow.canContinue else { throw door.refusal(.otherStep) }
            do {
                guard let review = try engine.reviewRoundLimit(flow.id) else {
                    return Prompt(ready: true, number: nil, panel: nil)
                }
                let number = UUID()
                pending = (number, review)
                let panel = RoundLimitPresentation(language: door.words.language).panel(review)
                return Prompt(ready: false, number: number, panel: panel)
            } catch { throw HostError("failed", door.words.project(.applyFailed(error))) }
        }
        commands.on("projects.cancelLimit") { [self] (input: Cancel) in
            if pending?.number == input.number { close() }
        }
        commands.on("projects.resolveLimit") { [self] (input: Answer) in
            let previous = pending
            close()
            guard let previous, previous.number == input.number, previous.review.project == input.project
            else { throw HostError.badCall }
            _ = try door.quiet(input.project)
            defer { changed() }
            do { try engine.resolveRoundLimit(previous.review, action: input.action, indices: input.indices) }
            catch { throw HostError("failed", door.words.project(.applyFailed(error))) }
        }
    }
}
