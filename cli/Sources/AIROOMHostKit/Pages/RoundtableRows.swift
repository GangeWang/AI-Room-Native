import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// What the roundtable shows, as values. Which buttons exist and which are live follows the
/// Mac view; the words for what the core reports come from the shared wording.
@MainActor
struct RoundtableRows {
    let host: WorkstationHost

    struct Row: Encodable, Equatable, Identifiable {
        let id: UUID, title: String, kind: String, status: String
    }
    struct OldTopic: Encodable, Equatable, Identifiable {
        struct Result: Encodable, Equatable { let name: String, text: String }
        let id: UUID, question: String, results: [Result]
    }
    struct Progress: Encodable, Equatable {
        let look: MemberLook?, name: String
        /// Nil while nothing has been handed in.
        let succeeded: Bool?
        let isLead: Bool
    }
    struct Hand: Encodable, Equatable { let agent: MemberID, name: String }
    struct Detail: Encodable, Equatable {
        let id: UUID, title: String, kind: String, status: String
        let material: String, attachments: [String], folder: String
        let hasCandidates: Bool, peerReview: Bool
        let members: [Progress]
        let completed: Int, total: Int, findingCount: Int, calls: Int
        let isMissingSome: Bool
        /// Nil when the button is not shown at all; false when it is shown but not live.
        let canContinuePreparing: Bool?, canReveal: Bool?, canContinueReview: Bool?, canSkipReviews: Bool?
        let findings: String, findingsError: String?, canRecompile: Bool
        let hasRoom: Bool, canWriteMinutes: Bool?, lead: MemberID, minutesBy: [Hand]
        let pausedReason: String?, canResume: Bool
        /// Nil unless the room waits for the owner to choose who adds something.
        let hands: [Hand]?, canPickHand: Bool
        let canSpeak: Bool, isTalking: Bool
        let adopted: String?, conclusion: String, canConfirm: Bool?
        let handedTo: String?, canHandOff: Bool
    }
    struct Text: Encodable, Equatable {
        let agent: MemberID, look: MemberLook?, name: String
        let succeeded: Bool
        /// The member's words, or why there are none.
        let text: String
        let isAdopted: Bool
    }
    struct Entry: Encodable, Equatable, Identifiable {
        let id: UUID, look: MemberLook?, speaker: String, body: String
        let isOwn: Bool, isReaction: Bool, isMinutes: Bool, isWorking: Bool
    }
    struct Form: Encodable, Equatable {
        struct Kind: Encodable, Equatable { let id: String, title: String, detail: String }
        let canOpen: Bool, maxFiles: Int
        let kinds: [Kind]
    }
    struct Project: Encodable, Equatable, Identifiable { let id: UUID, title: String }

    private var archive: SavedState { host.archive }
    private var language: InterfaceLanguage { archive.settings.language }
    private var words: RoomPresentation { RoomPresentation(language: language) }

    private func look(_ agent: MemberID) -> MemberLook? { archive.members.first { $0.agent == agent }.map(MemberLook.init) }
    private func name(_ agent: MemberID) -> String { archive.memberName(agent) }

    func row(_ topic: RoundtableTopic) -> Row {
        Row(id: topic.id, title: topic.title, kind: words.roundtable(topic.kind).title, status: topic.status.rawValue)
    }

    func old(_ topic: StoredRoundtable) -> OldTopic {
        OldTopic(id: topic.id, question: topic.question,
                 results: topic.results.map { .init(name: name($0.agent), text: $0.text) })
    }

    func form() -> Form {
        Form(canOpen: host.roundtable.canOpenStoredTopic, maxFiles: AttachmentPolicy.maxPerMessage,
             kinds: RoundtableKind.allCases.map {
                 let kind = words.roundtable($0)
                 return .init(id: $0.rawValue, title: kind.title, detail: kind.detail)
             })
    }

    func candidates() -> [MemberLook] { archive.members.filter(\.enabled).map(MemberLook.init) }

    func handoffProjects() -> [Project] {
        archive.projectFlows.filter { $0.step != .completed }.map { Project(id: $0.id, title: $0.title) }
    }

    func detail(_ topic: RoundtableTopic) -> Detail {
        let running = host.roundtable.isRunning, talking = host.roomRunning, available = host.state.storageAvailable
        let room = topic.roomID.flatMap { id in archive.rooms.first { $0.id == id } }
        let status = topic.status, pending = topic.pendingPreparations
        let idle = available && !running

        let continuePreparing: Bool? = switch status {
        case .preparing: running ? nil : available
        case .prepared: pending.isEmpty ? nil : idle
        default: nil
        }
        let reviewing = status == .reviewing && !running
        let waiting = room?.lounge.phase == .awaitingHost
        let paused = room?.lounge.phase == .paused && !talking
        let hands = waiting ? topic.members.filter {
            (room?.lounge.hands[$0.rawValue]?.want ?? 0) > 0 && !(room?.lounge.supplemented.contains($0) ?? false)
        }.map { Hand(agent: $0, name: name($0)) } : nil
        return Detail(
            id: topic.id, title: topic.title, kind: words.roundtable(topic.kind).title, status: status.rawValue,
            material: topic.material, attachments: topic.attachments.map(\.fileName), folder: topic.folder,
            hasCandidates: topic.kind.hasCandidates, peerReview: topic.peerReview,
            members: topic.members.map { agent in
                Progress(look: look(agent), name: name(agent), succeeded: topic.submission(agent)?.succeeded, isLead: agent == topic.lead)
            },
            completed: topic.completed, total: topic.members.count, findingCount: topic.findingCount, calls: topic.calls,
            isMissingSome: !pending.isEmpty,
            canContinuePreparing: continuePreparing,
            canReveal: status == .prepared ? idle && topic.completed > 0 : nil,
            canContinueReview: reviewing ? available : nil,
            canSkipReviews: reviewing && !topic.pendingPeerReviews.isEmpty ? available : nil,
            findings: topic.findings,
            findingsError: topic.findingsError.map { words.failure($0) },
            canRecompile: idle && status != .reviewing && !talking,
            hasRoom: room != nil,
            canWriteMinutes: room != nil && status == .discussing && !talking ? available : nil,
            lead: topic.lead, minutesBy: topic.members.map { Hand(agent: $0, name: name($0)) },
            pausedReason: paused ? room?.lounge.reason.map { SystemNotePresentation(language: language).waitingReason($0) } ?? "" : nil,
            canResume: paused && available,
            hands: hands, canPickHand: waiting && available && !talking,
            canSpeak: status == .discussing && available && !talking,
            isTalking: talking,
            adopted: topic.adopted.map(name), conclusion: topic.conclusion,
            canConfirm: status == .conclusion ? host.storage.canEdit && !topic.conclusion.isEmpty : nil,
            handedTo: topic.handoffProjectID.map { id in
                archive.projectFlows.first { $0.id == id }?.title ?? archive.projects.first { $0.id == id }?.title ?? ""
            },
            canHandOff: status == .confirmed && host.storage.canEdit)
    }

    func versions(_ topic: RoundtableTopic) -> [Text] {
        // Sealed until everyone has handed in and the owner reveals.
        guard ![.preparing, .prepared].contains(topic.status) else { return [] }
        return topic.submissions.map { text($0, adopted: topic.adopted == $0.agent) }
    }

    func reviews(_ topic: RoundtableTopic) -> [Text] {
        guard ![.preparing, .prepared].contains(topic.status) else { return [] }
        return topic.peerReviews.map { text($0, adopted: false) }
    }

    private func text(_ submission: RoundtableSubmission, adopted: Bool) -> Text {
        Text(agent: submission.agent, look: look(submission.agent), name: name(submission.agent), succeeded: submission.succeeded,
             text: submission.succeeded ? submission.text : words.failure(submission.error ?? ""), isAdopted: adopted)
    }

    func entries(_ topic: RoundtableTopic) -> [Entry] {
        guard let id = topic.roomID, let room = archive.rooms.first(where: { $0.id == id }) else { return [] }
        return room.entries.filter { $0.speaker != .system }.map { entry in
            Entry(id: entry.id, look: entry.agent.flatMap(look), speaker: entry.displayedSpeaker(language: language),
                  body: entry.isReaction ? entry.body : entry.displayedBody(language: language),
                  isOwn: entry.agent == nil, isReaction: entry.isReaction, isMinutes: entry.isMinutes,
                  isWorking: entry.delivery == .inProgress)
        }
    }
}
