import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// The files a member's program keeps for itself. They are read only when the owner asks to import from them.
struct MemberFiles {
    /// Nil: the owner's own folder.
    let home: URL?

    func personaName(_ executor: Executor) -> String { personaPlace(executor).lastPathComponent }
    func personaPlace(_ executor: Executor) -> URL {
        if let home { PersonaFile.location(for: executor, home: home) } else { PersonaFile.location(for: executor) }
    }
    func persona(_ executor: Executor) -> PersonaFile? {
        if let home { PersonaFile.read(for: executor, home: home) } else { PersonaFile.read(for: executor) }
    }
    func memorySources(_ executor: Executor) -> [MemoryImportSource] {
        if let home { MemoryImport.sources(for: executor, home: home) } else { MemoryImport.sources(for: executor) }
    }
    func memories(_ executor: Executor, in source: String) throws -> [MemoryCandidate] {
        if let home { try MemoryImport.candidates(for: executor, source: source, home: home) }
        else { try MemoryImport.candidates(for: executor, source: source) }
    }
}

/// Who is on the team, and everything on a card that is chosen instead of typed.
@MainActor
struct MemberCardCommands {
    let host: WorkstationHost
    let gate: MemberGate
    let home: URL?

    private struct Agent: Decodable { let agent: MemberID }
    private struct Switch: Decodable { let agent: MemberID, on: Bool }
    private struct Pick: Decodable { let agent: MemberID, value: String }
    private struct New: Decodable { let template: String?, program: String, name: String }
    private struct Picture: Decodable { let agent: MemberID, isAvatar: Bool, path: String }
    private struct Which: Decodable { let agent: MemberID, isAvatar: Bool }
    private struct Frame: Decodable { let agent: MemberID, scale: Double, x: Double, y: Double }
    private struct Crop: Decodable { let agent: MemberID, isAvatar: Bool, face: PortraitFaceAnchor? }
    struct FoundPersona: Encodable, Equatable { let path: String, text: String, truncated: Bool }

    private var words: HostWords { HostWords(host) }

    func add(to commands: HostCommands) {
        addTeam(to: commands)
        addChoices(to: commands)
        addPersona(to: commands)
        addPictures(to: commands)
    }

    private func addTeam(to commands: HostCommands) {
        commands.onAsk("members.add") { (with: New) in
            guard gate.isOpen else { throw HostError("cannotEdit", words.notEditable()) }
            let template = MemberTemplate.named(with.template)
            guard let program = Executor(rawValue: with.program), program != .unavailable, with.template == nil || template != nil else { throw HostError.badCall }
            guard let agent = host.addMember(template: template, executor: program, name: with.name) else { throw HostError("notChanged") }
            return agent.rawValue
        }
        commands.on("members.reset") { (with: Agent) in
            try gate.card(with.agent)
            host.members.resetMember(with.agent)
        }
        commands.on("members.remove") { (with: Agent) in
            _ = try gate.idleCard(with.agent)
            // Tried on a copy first: the core only reports why it cannot, and nobody reads that here.
            var trial = host.archive
            do { try trial.removeMember(with.agent) } catch { throw HostError("cannotRemove", words.error(error)) }
            host.removeMember(with.agent)
            guard host.member(with.agent) == nil else { throw HostError("notChanged") }
        }
        commands.on("members.program") { (with: Pick) in
            guard let program = Executor(rawValue: with.value), program != .unavailable else { throw HostError.badCall }
            _ = try gate.idleCard(with.agent)
            host.setExecutor(program, for: with.agent)
            guard host.member(with.agent)?.executor == program else { throw HostError("notChanged") }
        }
    }

    private func addChoices(to commands: HostCommands) {
        commands.on("members.enable") { (with: Switch) in
            let card = try gate.card(with.agent)
            if with.on, card.executor == .unavailable { throw HostError("cannotRun", card.unavailableNotice(in: words.language)) }
            try gate.update(with.agent) { $0.enabled = with.on }
        }
        commands.on("members.hide") { (with: Switch) in try gate.update(with.agent) { $0.cardHidden = with.on } }
        commands.on("members.color") { (with: Pick) in
            try gate.update(with.agent) { card in
                card.color = with.value
                // The core turns a color it cannot read into the built-in one.
                guard card.normalized().color == with.value else { throw HostError.badCall }
            }
        }
        commands.on("members.talkativeness") { (with: Pick) in
            guard let value = Talkativeness(rawValue: with.value) else { throw HostError.badCall }
            try gate.card(with.agent)
            host.memberLife.updateLife(with.agent) { $0.talkativeness = value }
        }
    }

    private func addPersona(to commands: HostCommands) {
        commands.on("members.templatePersona") { (with: Agent) in
            try gate.update(with.agent) { card in
                guard card.persona.isEmpty, let persona = card.look?.suggestedPersona(in: words.language) else { throw HostError("notChanged") }
                card.persona = persona
            }
        }
        commands.onAsk("members.findPersona") { (with: Agent) in
            let card = try gate.card(with.agent), files = MemberFiles(home: home)
            guard card.executor != .unavailable else { throw HostError("cannotRun", card.unavailableNotice(in: words.language)) }
            guard let file = files.persona(card.executor) else {
                throw HostError("noPersonaFile", words.noPersonaFile(at: files.personaPlace(card.executor).path))
            }
            return FoundPersona(path: file.path, text: file.text, truncated: file.truncated)
        }
        // The text comes back from the client: what the owner read is what is saved.
        commands.on("members.importPersona") { (with: Pick) in try gate.update(with.agent) { $0.persona = with.value } }
    }

    private func addPictures(to commands: HostCommands) {
        // The client has decoded the picture before it asks: this program has no decoder.
        commands.on("members.picture") { (with: Picture) in
            try gate.card(with.agent)
            guard host.storage.canPersist, let store = host.state.persistence else { throw HostError("cannotStore", words.memberPicturesNeedStorage()) }
            switch AttachmentImporter(persistence: store).importMemberImage(URL(fileURLWithPath: with.path), decodes: { _ in true }) {
            case .failure(let problem): throw HostError("badPicture", MemberPresentation(language: words.language).imageFailure(problem))
            case .success(let picture): try gate.update(with.agent) { $0.show(picture, asAvatar: with.isAvatar) }
            }
        }
        commands.on("members.removePicture") { (with: Which) in
            try gate.update(with.agent) { card in
                guard (with.isAvatar ? card.avatar : card.portrait) != nil else { throw HostError("noSuchPicture") }
                card.show(nil, asAvatar: with.isAvatar)
            }
        }
        commands.on("members.frame") { (with: Frame) in
            try gate.update(with.agent) { card in
                guard [with.scale, with.x, with.y].allSatisfy(\.isFinite) else { throw HostError.badCall }
                // So close to the default that the owner meant the default.
                card.portraitScale = abs(with.scale - 1) < 0.005 ? nil : with.scale
                card.portraitOffset = abs(with.x) < 0.002 && abs(with.y) < 0.002 ? nil : PortraitOffset(x: with.x, y: with.y)
            }
        }
        commands.on("members.crop") { (with: Crop) in
            try gate.update(with.agent) { card in
                guard with.isAvatar ? card.avatar != nil : card.portrait != nil || card.look?.art != nil else { throw HostError("noSuchPicture") }
                if let face = with.face, PortraitCropLayout.make(diameter: 1, sourceWidth: 1, sourceHeight: 1, anchor: face) == nil { throw HostError.badCall }
                if with.isAvatar { card.avatarImageCrop = with.face } else { card.avatarCrop = with.face }
            }
        }
    }
}

private extension MemberCard {
    /// The framing and the crop belonged to the picture before.
    mutating func show(_ picture: ChatAttachment?, asAvatar: Bool) {
        if asAvatar { (avatar, avatarImageCrop) = (picture, nil); return }
        (portrait, portraitScale, portraitOffset, avatarCrop) = (picture, nil, nil, nil)
    }
}

extension HostWords {
    func noPersonaFile(at path: String) -> String {
        language == .english ? "\(path) was not found or is empty." : "沒有找到 \(path)，或檔案是空的。"
    }
    func memberPicturesNeedStorage() -> String {
        language == .english ? "Pictures can only be added while your data is being saved." : "資料能存檔時才能上傳圖片。"
    }
}
