import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// One member's desk, by member id: the open topic, what is being typed and the topics
/// before it. Files, attachments and models have their own types beside this one.
@MainActor
final class DeskPage: HostPage {
    private let host: WorkstationHost
    private let door: DeskDoor
    private let messages: DeskMessages
    private let attachments: DeskAttachments
    private let models: DeskModels
    private let changes: DeskChanges
    private let folders: DeskFolders
    /// The client's count of its own edits, so it can tell its echo from a change made here.
    private var draftEdits: [MemberID: Int] = [:]

    init(host: WorkstationHost, reports: HostReports) {
        self.host = host
        door = DeskDoor(host: host, reports: reports)
        messages = DeskMessages(host: host)
        attachments = DeskAttachments(door: door)
        models = DeskModels(door: door)
        changes = DeskChanges(door: door)
        folders = DeskFolders(door: door)
    }

    struct Member: Encodable, Equatable {
        let look: MemberLook, executor: String
        /// The program can be started at all; if not, `notice` says why.
        let isAvailable: Bool, notice: String?
        /// Pictures and PDFs. Every member takes text files.
        let acceptsFiles: Bool
    }
    struct Topic: Encodable, Equatable {
        let id: UUID, title: String, model: String, effort: String, workFolder: String
        /// The next message goes on with the program's own conversation.
        let continues: Bool
        let canProposeMemories: Bool, isProposingMemories: Bool
    }
    struct TopicRow: Encodable, Equatable, Identifiable {
        let id: UUID, title: String, updatedAt: Date, isArchived: Bool, messages: Int
    }
    /// `after` is the last message sent: a draft typed before it is not the draft that follows it.
    struct Draft: Encodable, Equatable { let text: String, edit: Int, after: UUID? }

    private struct Edit: Decodable { let agent: MemberID, text: String, edit: Int }
    private struct TopicID: Decodable { let topic: UUID }
    private struct Title: Decodable { let topic: UUID, title: String }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("desk") { [self] key in content(MemberID(rawValue: key)) }
        commands.on("desk.draft") { [self] (with: Edit) in
            try door.member(with.agent)
            // Do not acknowledge an edit whose suffix the draft book cannot save.
            guard with.text.count <= CLIRunOptions.promptLimit else {
                throw HostError("draftTooLong", door.words.pick(
                    "草稿超過 \(CLIRunOptions.promptLimit) 字。請分段輸入，原草稿仍保留。",
                    "Drafts hold up to \(CLIRunOptions.promptLimit) characters. Split this text into parts. Your previous draft is unchanged."))
            }
            draftEdits[with.agent] = with.edit
            host.setDraft(with.text, for: with.agent)
            guard host.draft(for: with.agent) == with.text else { throw door.refusal(.closed) }
            host.draftChanged(with.agent)
        }
        commands.on("desk.submit") { [self] (with: DeskDoor.Agent) in try submit(with.agent) }
        commands.onAsk("desk.stop") { [self] (with: DeskDoor.Agent) in
            try door.member(with.agent)
            guard host.isBusy(with.agent) else { throw door.refusal(.notWorking) }
            let answer = try door.carryOut { host.stopDesk(with.agent) }
            // Nothing said: the member works in another room, or was told to stop already.
            guard answer.notice != nil else { throw door.refusal(.notHere) }
            return answer
        }
        commands.on("desk.newTopic") { [self] (with: DeskDoor.Agent) in
            try door.idleMember(with.agent)
            try door.canEdit()
            let old = host.activeTopic(for: with.agent)?.id
            host.newTopic(for: with.agent)
            guard host.activeTopic(for: with.agent)?.id != old else { throw door.refusal(.stillEmpty) }
        }
        commands.on("desk.openTopic") { [self] (with: TopicID) in
            let topic = try door.topic(with.topic)
            try door.idleMember(topic.agent)
            try door.canEdit()
            guard topic.archived else { throw door.refusal(.alreadyOpen) }
            host.openTopic(topic.id)
            guard host.activeTopic(for: topic.agent)?.id == topic.id else { throw door.refusal(.closed) }
        }
        commands.on("desk.renameTopic") { [self] (with: Title) in
            _ = try door.topic(with.topic)
            try door.canEdit()
            host.desk.engine.renameTopic(with.topic, title: NamePresentation(language: door.words.language).savedTopic(with.title))
        }
        commands.on("desk.proposeMemories") { [self] (with: TopicID) in
            let topic = try door.topic(with.topic)
            try door.idleMember(topic.agent)
            try door.canEdit()
            guard Self.canPropose(topic, host) else { throw door.refusal(.nothingToRemember) }
            host.memberLife.proposeMemories(topicID: topic.id)
            guard host.memberLife.proposingMemory.contains(topic.id) else { throw door.refusal(.closed) }
        }
        attachments.add(to: commands)
        models.add(to: commands)
        changes.add(to: commands)
        folders.add(to: commands) { views.changed() }
    }

    private func submit(_ agent: MemberID) throws {
        try door.idleMember(agent)
        try door.canSave()
        guard host.executor(of: agent) != .unavailable else {
            throw HostError("unavailable", host.member(agent).map { $0.unavailableNotice(in: door.words.language) } ?? "")
        }
        let files = host.attachments(for: agent)
        guard !files.isEmpty || !host.draft(for: agent).allSatisfy(\.isWhitespace) else { throw door.refusal(.nothingToSend) }
        if let problem = attachments.problem(files, for: agent) { throw HostError("attachments", problem) }
        if let topic = host.activeTopic(for: agent), host.desk.engine.recoveryNotices[topic.id] != nil { throw door.refusal(.needsRecovery) }
        let before = host.activeTopic(for: agent)?.messages.count
        try door.carryOut { host.submit(to: agent) }
        guard host.activeTopic(for: agent)?.messages.count != before else { throw door.refusal(.notSent) }
    }

    private static func canPropose(_ topic: Conversation, _ host: WorkstationHost) -> Bool {
        host.executor(of: topic.agent) != .unavailable && !host.memberLife.proposingMemory.contains(topic.id)
            && topic.hasReplyForMemories
    }

    private static func continues(_ topic: Conversation) -> Bool {
        #if os(Windows)
        return topic.canContinueSession
        #else
        return topic.sessionID != nil
        #endif
    }

    private func content(_ agent: MemberID) -> ViewContent? {
        guard let card = host.member(agent) else { return nil }
        let words = door.words, topic = host.activeTopic(for: agent), executor = host.executor(of: agent)
        let names = NamePresentation(language: words.language)
        let isBusy = host.isBusy(agent), files = host.attachments(for: agent)
        let topics = host.archive.conversations.filter { $0.agent == agent }.sorted { $0.updatedAt > $1.updatedAt }.map {
            TopicRow(id: $0.id, title: names.topic($0.title), updatedAt: $0.updatedAt, isArchived: $0.archived, messages: $0.messages.count)
        }
        return ViewContent(values: [
            "member": Member(look: MemberLook(card), executor: executor.rawValue, isAvailable: executor != .unavailable,
                             notice: executor == .unavailable ? card.unavailableNotice(in: words.language) : nil, acceptsFiles: executor.acceptsFiles),
            "canEdit": host.storage != .unavailable, "canSave": host.storage == .saved,
            "topic": topic.map {
                Topic(id: $0.id, title: names.topic($0.title), model: $0.model, effort: $0.effort, workFolder: $0.workFolder,
                      continues: Self.continues($0), canProposeMemories: Self.canPropose($0, host),
                      isProposingMemories: host.memberLife.proposingMemory.contains($0.id))
            },
            "draftLimit": CLIRunOptions.promptLimit,
            "draft": Draft(text: host.draft(for: agent), edit: draftEdits[agent] ?? 0, after: topic?.messages.last { $0.role == .user }?.id),
            "attachments": files, "attachmentProblem": attachments.problem(files, for: agent),
            "isBusy": isBusy,
            "models": models.content(card, topic: topic),
            "changes": topic.flatMap(changes.content), "recovery": topic.flatMap(changes.recovery),
            "comparisonProblem": topic.flatMap(changes.comparisonProblem),
            "comparisonActions": topic.flatMap(changes.comparisonActions),
            "withheld": topic.flatMap { folders.withheld(in: $0.workFolder) }
        ], lists: ["topics": ViewContent.list(topics), "messages": ViewContent.list(messages.rows(of: topic, isBusy: isBusy))])
    }
}
