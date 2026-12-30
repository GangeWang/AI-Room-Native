import AIROOMCore
import AIROOMIdentity
import Foundation

/// The meeting room of a project: what was said, and the owner's next message. While work goes on
/// a message that names a member can also be a new task, or an addition to the one they are on.
@MainActor
final class ProjectTalk {
    private let door: ProjectDoor
    private var host: WorkstationHost { door.host }
    /// The last answer of each member about their work, for as long as the app is open.
    private var answers: [UUID: [MemberID: String]] = [:]

    init(door: ProjectDoor) { self.door = door }

    struct Message: Encodable, Equatable, Identifiable {
        let id: UUID
        /// Nil for the owner.
        let member: MemberID?
        let name: String, body: String, createdAt: Date
        /// replying, interrupted, failed, or nil for a message with nothing left open.
        let state: String?
    }
    struct Answer: Encodable, Equatable { let text: String }
    private enum Purpose: String, Decodable { case ask, task, supplement }
    private struct Draft: Decodable { let project: UUID, text: String }
    private struct Send: Decodable { let project: UUID, text: String, purpose: Purpose, reopening: ProjectReopeningPrompt.Answer? }
    private struct Question: Decodable { let project: UUID, member: MemberID, text: String }
    private struct Named: Encodable { let member: MemberID? }

    private func room(_ flow: ProjectFlow) -> TeamRoom? {
        flow.roomID.flatMap { id in host.archive.rooms.first { $0.id == id } }
    }

    func messages(_ flow: ProjectFlow) -> [Message] {
        let words = door.words
        return (room(flow)?.entries ?? []).filter { $0.speaker != .system }.map { entry in
            // The archive keeps a reply as running when the app ended before it did.
            let state: String? = switch entry.delivery {
            case .inProgress: host.roomRunning ? "replying" : "interrupted"
            case .interrupted: "interrupted"
            case .failed: "failed"
            case .completed: nil
            }
            return Message(id: entry.id, member: entry.agent, name: words.projectSpeaker(entry), body: words.projectMessage(entry),
                           createdAt: entry.createdAt, state: state)
        }
    }

    func answers(_ flow: ProjectFlow) -> [ViewContent.Entry] {
        flow.members.compactMap { member in answers[flow.id]?[member].map { ViewContent.Entry(member.rawValue, Answer(text: $0)) } }
    }

    /// Members can be given work only while there is a round.
    private static func isWorking(_ flow: ProjectFlow) -> Bool { flow.step == .executing || flow.step == .acceptance && !flow.lacksSummary }

    private func named(in text: String, of flow: ProjectFlow) -> MemberID? {
        guard Self.isWorking(flow) else { return nil }
        return LoungeEngine.mentions(in: text, members: host.archive.members.filter { flow.members.contains($0.agent) }).first
    }

    func add(to commands: HostCommands) {
        // Asked for while the owner types, so that the page can offer what the message is for.
        commands.onAsk("projects.named") { [self] (with: Draft) in
            Named(member: named(in: with.text, of: try door.flow(with.project)))
        }
        commands.on("projects.send") { [self] (with: Send) in try send(with) }
        commands.on("projects.stopTalking") { [self] (_: Nothing) in
            guard host.roomRunning else { throw door.refusal(.notTalking) }
            host.loungeSession.stop()
        }
        // The answer comes later, as a part of the view. The question changes nothing in the project.
        commands.on("projects.ask") { [self] (with: Question) in
            let flow = try door.idle(with.project)
            try door.member(with.member, of: flow)
            let question = try door.written(with.text)
            try door.carryOut {
                host.projectFlow.ask(flow.id, member: with.member, question: question) { [weak self] answer in
                    self?.answers[flow.id, default: [:]][with.member] = answer
                }
            }
            guard host.activity.flowRunning else { throw door.refusal(.notCarriedOut) }
        }
    }

    private func send(_ message: Send) throws {
        let decision = try door.reopening.take(message.reopening, project: message.project, action: .addTask, text: message.text)
        guard decision == nil || message.purpose == .task else { throw HostError.badCall }
        let flow = try door.flow(message.project)
        try host.mustBePersistent()
        let text = try door.written(message.text)
        guard !host.roomRunning else { throw door.refusal(.talking) }
        var isDone = false
        switch message.purpose {
        case .ask:
            guard !host.activity.flowRunning else { throw door.refusal(.running) }
            guard !host.activity.liveActive else { throw door.refusal(.onAir) }
            try door.carryOut { isDone = host.projectFlow.say(flow.id, text: text) }
        case .task, .supplement:
            try door.requireClearWrite(flow.id)
            guard let member = named(in: text, of: flow) else { throw door.refusal(.noOneNamed) }
            let body = text.replacingOccurrences(of: "@\(host.archive.memberName(member))", with: "").trimmingCharacters(in: .whitespaces)
            try door.carryOut {
                isDone = message.purpose == .task
                    ? host.projectFlow.addTask(flow.id, member: member, goal: body, decision: decision)
                    : host.projectFlow.supplementTask(flow.id, member: member, text: body)
            }
        }
        guard isDone else { throw door.refusal(.notCarriedOut) }
    }
}
