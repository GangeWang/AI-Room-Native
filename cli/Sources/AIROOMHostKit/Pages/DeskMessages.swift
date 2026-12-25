import AIROOMCore
import AIROOMWording
import Foundation

/// The messages of a topic as the client draws them.
@MainActor
struct DeskMessages {
    let host: WorkstationHost

    struct Row: Encodable, Equatable, Identifiable {
        let id: UUID
        let isOwn: Bool, body: String, createdAt: Date
        let attachments: [ChatAttachment], modelUsed: String?
        /// replying, interrupted, failed, or nil for a message with nothing left open.
        let state: String?
    }

    func rows(of topic: Conversation?, isBusy: Bool) -> [Row] {
        guard let topic else { return [] }
        let words = HostWords(host), last = topic.messages.last?.id
        return topic.messages.map { message in
            // The archive keeps a reply as running when the app ended before it did.
            let state: String? = switch message.delivery {
            case .inProgress: isBusy && message.id == last ? "replying" : "interrupted"
            case .interrupted: "interrupted"
            case .failed: "failed"
            case .completed, nil: nil
            }
            return Row(id: message.id, isOwn: message.role == .user, body: message.displayedBody(language: words.language), createdAt: message.createdAt,
                       attachments: message.attachments, modelUsed: message.modelUsed, state: state)
        }
    }
}
