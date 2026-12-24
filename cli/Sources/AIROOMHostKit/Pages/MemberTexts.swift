import AIROOMCore
import AIROOMIdentity
import Foundation

/// A text that is saved while it is typed, and which of the client's own edits it holds.
/// The client can so tell its echo from a change made here.
struct TypedText: Encodable, Equatable { let text: String, edit: Int }

/// The texts on a member's card. The core cuts and cleans them.
@MainActor
final class MemberTexts {
    enum Field: Hashable {
        case name, userTitle, motto, persona, routine(RoutinePeriod), relation(MemberID)

        init?(_ name: String, of: String?) {
            switch name {
            case "name": self = .name
            case "userTitle": self = .userTitle
            case "motto": self = .motto
            case "persona": self = .persona
            case "routine":
                guard let period = RoutinePeriod(rawValue: of ?? "") else { return nil }
                self = .routine(period)
            case "relation":
                guard let of else { return nil }
                self = .relation(MemberID(rawValue: of))
            default: return nil
            }
        }
    }
    private struct Key: Hashable { let agent: MemberID, field: Field }
    /// `of`: which part of the day, or which other member.
    private struct Edit: Decodable { let agent: MemberID, field: String, of: String?, text: String, edit: Int }

    private let host: WorkstationHost
    private var edits: [Key: Int] = [:]

    init(host: WorkstationHost) { self.host = host }

    func typed(_ field: Field, of agent: MemberID, _ text: String) -> TypedText {
        TypedText(text: text, edit: edits[Key(agent: agent, field: field)] ?? 0)
    }

    func add(to commands: HostCommands) {
        commands.on("members.text") { [self] (with: Edit) in
            guard let field = Field(with.field, of: with.of) else { throw HostError.badCall }
            let gate = MemberGate(host: host)
            try gate.card(with.agent)
            if case .relation(let other) = field, other == with.agent || host.member(other) == nil { throw HostError("noSuchMember", other.rawValue) }
            let key = Key(agent: with.agent, field: field), before = edits[key]
            // Before the change: the view is read right after it.
            edits[key] = with.edit
            do { try save(with.text, in: field, of: with.agent, gate) } catch { edits[key] = before; throw error }
        }
    }

    private func save(_ text: String, in field: Field, of agent: MemberID, _ gate: MemberGate) throws {
        switch field {
        case .name: try gate.update(agent) { $0.name = text }
        case .userTitle: try gate.update(agent) { $0.userTitle = text }
        case .motto: try gate.update(agent) { $0.motto = text }
        case .persona: try gate.update(agent) { $0.persona = text }
        case .routine(let period): host.memberLife.updateLife(agent) { $0.routine[period.rawValue] = text }
        case .relation(let other):
            host.memberLife.updateLife(agent) { card in
                card.relations.removeAll { $0.agent == other }
                card.relations.append(MemberRelation(agent: other, text: text))
            }
        }
    }
}
