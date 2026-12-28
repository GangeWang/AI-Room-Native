import AIROOMCore
import AIROOMIdentity
import Foundation

/// What every desk call checks first. The core ignores a call that does not fit the moment;
/// the client would take that for success, so here it is refused with a reason.
@MainActor
struct DeskDoor {
    struct Agent: Decodable { let agent: MemberID }
    /// What the core had to say about something that worked.
    struct Answer: Encodable, Equatable { let notice: String? }

    enum Refusal: String {
        case closed, busy, notSaved, notWorking, notHere, stillEmpty, alreadyOpen, nothingToRemember, nothingToSend, needsRecovery, notSent
        case comparisonChanged, noSuchAttachment, noSuchFolder, sameFolder, noFolder, noSuchModel, noSuchEffort, fixedModels
        case nothingChanged, nothingToUndo, nothingToRecover, recoveryChanged, noSuchFile
    }

    let host: WorkstationHost
    let reports: HostReports
    var words: HostWords { HostWords(host) }

    func refusal(_ why: Refusal) -> HostError { HostError(why.rawValue, words.deskRefusal(why)) }

    @discardableResult
    func member(_ agent: MemberID) throws -> MemberCard {
        guard let card = host.member(agent) else { throw HostError("noSuchMember", agent.rawValue) }
        guard host.isLoaded, host.unverifiedCopy == nil else { throw refusal(.closed) }
        return card
    }

    @discardableResult
    func idleMember(_ agent: MemberID) throws -> MemberCard {
        let card = try member(agent)
        guard !host.isBusy(agent) else { throw refusal(.busy) }
        return card
    }

    func topic(_ id: UUID) throws -> Conversation {
        guard let topic = host.archive.conversations.first(where: { $0.id == id }) else { throw HostError("noSuchTopic") }
        try member(topic.agent)
        return topic
    }

    func openTopic(of agent: MemberID) throws -> Conversation {
        try idleMember(agent)
        guard let topic = host.activeTopic(for: agent) else { throw HostError("noSuchTopic") }
        return topic
    }

    func canEdit() throws { if host.storage == .unavailable { throw refusal(.closed) } }
    /// Files and messages need the encrypted store.
    func canSave() throws { if host.storage != .saved { throw refusal(.notSaved) } }

    /// Runs one of the core's desk actions. What it reports as a problem is thrown.
    @discardableResult
    func carryOut(_ body: () -> Void) throws -> Answer {
        let said = self.said(body)
        let problems = said.filter(\.isProblem).map(\.text)
        guard problems.isEmpty else { throw HostError("failed", problems.joined(separator: "\n")) }
        // A later report repeats the earlier one and adds to it.
        return Answer(notice: said.last?.text)
    }

    func said(_ body: () -> Void) -> [HostNotice] {
        let words = words
        return reports.during(body) { if case .desk(let report) = $0 { words.desk(report) } else { nil } }
    }
}
