import AIROOMCore
import AIROOMIdentity
import Foundation

/// Each production CLIProcessRunner is built with a PDF renderer. A different
/// runner must opt in before the desk will submit a PDF to Codex.
protocol CodexPDFSupport {
    var rendersCodexPDF: Bool { get }
}
extension CLIProcessRunner: CodexPDFSupport {
    var rendersCodexPDF: Bool { true }
}

/// The files that go with the next message. The client sends paths; the core reads, checks and seals them.
@MainActor
struct DeskAttachments {
    let door: DeskDoor

    // Older clients sent only the member. A selection from a newer desk belongs to its original topic.
    private struct Files: Decodable { let agent: MemberID, files: [String], topic: UUID? }
    private struct One: Decodable { let agent: MemberID, attachment: UUID }
    private struct Added: Encodable { let added: Int, problem: String? }

    /// Codex gets page images. ZCode still needs its own file inspector.
    func problem(_ files: [ChatAttachment], for agent: MemberID) -> String? {
        switch door.host.executor(of: agent) {
        case .codex where files.contains { $0.kind == .pdf } && (door.host.state.runner as? CodexPDFSupport)?.rendersCodexPDF != true:
            door.words.deskPDFNotYet(for: .codex)
        case .zcode where files.contains { $0.kind != .text }: door.words.deskPDFNotYet(for: .zcode)
        default: nil
        }
    }

    func add(to commands: HostCommands) {
        commands.onAsk("desk.attach") { (with: Files) in
            try door.idleMember(with.agent)
            try door.canSave()
            if let topic = with.topic, door.host.activeTopic(for: with.agent)?.id != topic {
                throw HostError("topicChanged", door.words.pick(
                    "話題已切換，請在要傳送的話題重新選取附件。",
                    "The topic changed. Select the attachments again in the intended topic."))
            }
            let before = Set(door.host.attachments(for: with.agent).map(\.id))
            let problems = door.said { door.host.addAttachments(with.files.map { URL(fileURLWithPath: $0) }, to: with.agent) }.map(\.text)
            let added = door.host.attachments(for: with.agent).filter { !before.contains($0.id) }.count
            guard added > 0 || problems.isEmpty else { throw HostError("failed", problems.joined(separator: "\n")) }
            return Added(added: added, problem: problems.isEmpty ? nil : problems.joined(separator: "\n"))
        }
        commands.on("desk.detach") { (with: One) in
            try door.member(with.agent)
            try door.canSave()
            guard door.host.attachments(for: with.agent).contains(where: { $0.id == with.attachment }) else { throw door.refusal(.noSuchAttachment) }
            door.host.removeAttachment(with.attachment, from: with.agent)
        }
    }
}
