import AIROOMCore
import AIROOMIdentity
import Foundation

/// One member's desk, by member id.
@MainActor
final class DeskPage: HostPage {
    private let host: WorkstationHost
    /// The client's count of its own edits, so it can tell its echo from a change made here.
    private var draftEdits: [MemberID: Int] = [:]

    init(host: WorkstationHost) { self.host = host }

    struct Topic: Encodable, Equatable {
        let id: UUID, title: String, model: String, effort: String, workFolder: String
    }
    struct TopicRow: Encodable, Equatable, Identifiable {
        let id: UUID, title: String, updatedAt: Date, isArchived: Bool, messages: Int
    }
    struct Draft: Encodable, Equatable { let text: String, edit: Int }

    private struct Agent: Decodable { let agent: MemberID }
    private struct Edit: Decodable { let agent: MemberID, text: String, edit: Int }
    private struct TopicID: Decodable { let topic: UUID }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("desk") { [self] key in content(MemberID(rawValue: key)) }
        commands.on("desk.draft") { [self] (with: Edit) in
            try check(with.agent)
            draftEdits[with.agent] = with.edit
            host.setDraft(with.text, for: with.agent)
            host.draftChanged(with.agent)
        }
        commands.on("desk.submit") { [self] (with: Agent) in try check(with.agent); host.submit(to: with.agent) }
        commands.on("desk.stop") { [self] (with: Agent) in try check(with.agent); host.stopDesk(with.agent) }
        commands.on("desk.newTopic") { [self] (with: Agent) in try check(with.agent); host.newTopic(for: with.agent) }
        commands.on("desk.openTopic") { [host] (with: TopicID) in host.openTopic(with.topic) }
    }

    /// The core ignores a member it does not know. The client would take that for success.
    private func check(_ agent: MemberID) throws {
        guard host.member(agent) != nil else { throw HostError("noSuchMember", agent.rawValue) }
    }

    private func content(_ agent: MemberID) -> ViewContent? {
        guard host.member(agent) != nil else { return nil }
        let topic = host.activeTopic(for: agent)
        let rows = host.archive.conversations.filter { $0.agent == agent }.map {
            TopicRow(id: $0.id, title: $0.title, updatedAt: $0.updatedAt, isArchived: $0.archived, messages: $0.messages.count)
        }
        return ViewContent(values: [
            "topic": topic.map { Topic(id: $0.id, title: $0.title, model: $0.model, effort: $0.effort, workFolder: $0.workFolder) },
            "draft": Draft(text: host.draft(for: agent), edit: draftEdits[agent] ?? 0),
            "attachments": host.attachments(for: agent),
            "isBusy": host.isBusy(agent)
        ], lists: ["topics": ViewContent.list(rows), "messages": ViewContent.list(topic?.messages ?? [])])
    }
}
