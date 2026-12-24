import AIROOMCore
import AIROOMIdentity
import Foundation

/// The files that go with the next message. The client sends paths; the core reads, checks and seals them.
@MainActor
struct DeskAttachments {
    let door: DeskDoor

    private struct Files: Decodable { let agent: MemberID, files: [String] }
    private struct One: Decodable { let agent: MemberID, attachment: UUID }
    private struct Added: Encodable { let added: Int, problem: String? }

    /// Codex gets a PDF as pictures of its pages, and ZCode's files are looked at first. Both need a
    /// PDF and image reader, and the one airoom-host passes (WindowsWorkstation.swift) refuses.
    /// Say so before the message is sent; once there is a reader, remove this.
    func problem(_ files: [ChatAttachment], for agent: MemberID) -> String? {
        switch door.host.executor(of: agent) {
        case .codex where files.contains { $0.kind == .pdf }: door.words.deskPDFNotYet(for: .codex)
        case .zcode where files.contains { $0.kind != .text }: door.words.deskPDFNotYet(for: .zcode)
        default: nil
        }
    }

    func add(to commands: HostCommands) {
        commands.onAsk("desk.attach") { (with: Files) in
            try door.idleMember(with.agent)
            try door.canSave()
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
