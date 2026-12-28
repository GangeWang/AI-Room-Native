#if os(Windows)
import AIROOMCore
import AIROOMWording
import Foundation

/// One open question per page. An answer can only consume that question
/// once. The Core compares the actual edit set again before writing.
@MainActor
final class ProtectedDeletions {
    private struct Held: Encodable { let path: String, reason: String }
    private struct Question: Encodable {
        let number: UUID, kept: [Held], remaining: [FileChange]
    }
    private struct Answer: Encodable { let applied: Bool, notice: String?, question: Question? }
    private var pending: (number: UUID, request: DeletionReview.Request)?

    func run(_ confirmation: UUID?, words: HostWords, perform: (DeletionReview) throws -> String?) throws -> any Encodable {
        let previous = pending
        pending = nil
        if let confirmation, previous?.number != confirmation {
            throw HostError("filesChanged", words.error(WorkspaceError.invalidPhase))
        }
        let review = DeletionReview(confirming: confirmation == nil ? nil : previous?.request)
        let notice = try perform(review)
        guard review.checked else { throw HostError("failed", words.error(WorkspaceError.invalidPhase)) }
        guard let question = review.request else {
            // Project acceptance normally has no notice. An all-kept
            // confirmation needs the same explicit result as the desk.
            if notice == nil, confirmation != nil, let request = previous?.request, request.remaining.isEmpty {
                let words = DeskPresentation(language: words.language)
                return Answer(applied: true, notice: words.text(.keptOriginals(count: request.protected.count)), question: nil)
            }
            return Answer(applied: true, notice: notice, question: nil)
        }

        let id = UUID()
        pending = (id, question)
        let text = ErrorPresentation(language: words.language)
        let kept = question.protected.map { Held(path: $0.path, reason: text.deletionReason($0)) }
        return Answer(applied: false, notice: nil, question: Question(number: id, kept: kept, remaining: question.remaining))
    }
}
#endif
