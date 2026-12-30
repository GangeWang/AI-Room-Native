import AIROOMCore
import AIROOMWording
import Foundation

/// Shared by the project return, task and resume commands. Only an opaque
/// one-use number leaves the host alongside the explanation.
@MainActor
final class ProjectReopeningPrompt {
    private struct Check: Decodable {
        let project: UUID
        let action: MissingRoundCopy.Action
        let text: String?
    }
    private struct Prompt: Encodable {
        let ready: Bool
        let number: UUID?
        let message: String?
    }
    private struct Cancel: Decodable { let number: UUID }
    struct Answer: Decodable { let number: UUID, choice: MissingRoundCopy.Choice }

    private var pending: (number: UUID, action: MissingRoundCopy.Action, text: Data?, question: MissingRoundCopy)?

    func add(to commands: HostCommands, door: ProjectDoor) {
        commands.onAsk("projects.checkReopening") { [self] (input: Check) in
            pending = nil
            _ = try door.flow(input.project)
            try door.host.mustBePersistent()
            try door.requireClearWrite(input.project)
            do {
                guard let question = try door.host.projectFlow.missingCopy(input.project, for: input.action) else {
                    return Prompt(ready: true, number: nil, message: nil)
                }
                let id = UUID()
                pending = (id, input.action, input.text.map { Data($0.utf8) }, question)
                let message = MissingRoundPresentation(language: door.words.language).message(question)
                return Prompt(ready: false, number: id, message: message)
            } catch { throw HostError("failed", door.words.project(.applyFailed(error))) }
        }
        commands.on("projects.cancelReopening") { [self] (input: Cancel) in
            if pending?.number == input.number { pending = nil }
        }
    }

    func close(_ key: String) {
        if key.isEmpty || key.split(separator: "/").first.flatMap({ UUID(uuidString: String($0)) }) == pending?.question.project {
            pending = nil
        }
    }

    func take(_ answer: Answer?, project: UUID, action: MissingRoundCopy.Action, text: String? = nil) throws -> MissingRoundCopy.Decision? {
        guard let answer else { return nil }
        let previous = pending
        pending = nil
        guard let previous, previous.number == answer.number, previous.action == action,
              previous.question.project == project, previous.text == text.map({ Data($0.utf8) })
        else { throw HostError.badCall }
        return previous.question.choosing(answer.choice)
    }
}
