import Combine
import Foundation
import AIROOMCore

@MainActor
final class ArchiveStore: ObservableObject {
    @Published var archive = SavedState() {
        didSet {
            if archive.members != oldValue.members { MemberSettings.apply(archive, to: runner) }
            if archive.settings.releasedFiles != oldValue.settings.releasedFiles {
                ReleasedFiles.shared.replace(with: Set(archive.settings.releasedFiles.map(\.digest)))
            }
        }
    }
    @Published var storageAvailable = false
    @Published var chatDrafts: [MemberID: String] = [:]
    @Published var chatAttachments: [MemberID: [ChatAttachment]] = [:]

    let persistence: LocalStateStore?
    private let runner: any CLIRunning
    private let status: WorkbenchStatus
    private var draftSaveWork: DispatchWorkItem?
    private var dirtyDrafts: Set<MemberID> = []

    init(persistence: LocalStateStore?, runner: any CLIRunning, status: WorkbenchStatus) {
        self.persistence = persistence
        self.runner = runner
        self.status = status
    }

    func loadInBackground(_ didLoad: @escaping @MainActor @Sendable (Result<SavedState, Error>) -> Void) {
        // Decrypting can block on a Keychain prompt; keep the window responsive.
        let persistence = persistence
        Task.detached(priority: .userInitiated) {
            let result: Result<SavedState, Error> = persistence.map { store in Result { try store.load() } }
                ?? .failure(WorkspaceError.missing("Application Support/AIROOMNative"))
            await didLoad(result)
        }
    }

    func acceptLoadedState(_ loaded: SavedState) {
        archive = loaded
        MemberSettings.apply(archive, to: runner)
        storageAvailable = true
    }

    func persist() {
        guard storageAvailable, let persistence else { return }
        do { try persistence.save(archive) }
        catch { status.message = "\(status.text("無法儲存本機對話紀錄", language: archive.settings.language)): \(error.localizedDescription)" }
    }

    func card(_ agent: MemberID) -> MemberCard? { archive.members.first { $0.agent == agent } }

    var memberNames: [MemberID: String] {
        Dictionary(archive.members.map { ($0.agent, archive.memberName($0.agent)) }, uniquingKeysWith: { first, _ in first })
    }

    var enabledMemberIDs: [MemberID] { archive.members.filter(\.enabled).map(\.agent) }

    func executor(of agent: MemberID) -> Executor { card(agent)?.executor ?? agent.builtInExecutor ?? .claude }

    /// The member's memory and life settings, as sent with their persona.
    func memberProfile(_ agent: MemberID) -> String {
        guard let card = archive.members.first(where: { $0.agent == agent }) else { return "" }
        // Several members can run on one program: each must know which one they are.
        let identity = "【名字】你在 AIROOM 裡的名字是「\(card.name)」，由 \(card.executor.rawValue) 執行；自我介紹時用這個名字。"
        let profile = card.profile(team: archive.members, ownerName: archive.settings.ownerName)
        return profile.isEmpty ? identity : identity + "\n" + profile
    }

    /// Persona plus profile for work steps (reviews, plans, reports).
    func workPersona(_ agent: MemberID) -> String {
        guard let card = card(agent) else { return "" }
        return MemberLife.workPersona(card, profile: memberProfile(agent))
    }

    func openTopicIndex(for agent: MemberID) -> Int? {
        archive.conversations.lastIndex(where: { $0.agent == agent && !$0.archived })
    }

    /// Drafts are saved shortly after typing stops (each save re-encrypts the state).
    func draftChanged(_ agent: MemberID) {
        dirtyDrafts.insert(agent)
        draftSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for member in self.dirtyDrafts { self.flushDraft(member) }
            self.dirtyDrafts.removeAll()
            self.draftSaveWork = nil
            self.persist()
        }
        draftSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(800), execute: work)
    }

    func flushDraft(_ agent: MemberID) {
        guard let index = openTopicIndex(for: agent) else { return }
        archive.conversations[index].draft = String((chatDrafts[agent] ?? "").prefix(30_000))
        archive.conversations[index].draftAttachments = chatAttachments[agent] ?? []
    }

    func pendingBackupDrafts() -> BackupDrafts? {
        guard !dirtyDrafts.isEmpty else { return nil }
        var current = archive
        var topics: Set<UUID> = []
        for agent in dirtyDrafts {
            guard let index = openTopicIndex(for: agent) else { continue }
            current.conversations[index].draft = String((chatDrafts[agent] ?? "").prefix(30_000))
            current.conversations[index].draftAttachments = chatAttachments[agent] ?? []
            topics.insert(current.conversations[index].id)
        }
        return BackupDrafts(state: current, topics: topics)
    }

    func loadDraft(_ agent: MemberID) {
        let open = openTopicIndex(for: agent).map { archive.conversations[$0] }
        chatDrafts[agent] = open?.draft ?? ""
        chatAttachments[agent] = open?.draftAttachments ?? []
    }

    func cancelDraftSave() {
        draftSaveWork?.cancel()
        draftSaveWork = nil
    }

    func discardPendingDrafts() {
        cancelDraftSave()
        dirtyDrafts.removeAll()
    }

    func updateRoomReply(roomID: UUID, entryID: UUID, text: String) {
        guard let room = archive.rooms.firstIndex(where: { $0.id == roomID }),
              let idx = archive.rooms[room].entries.firstIndex(where: { $0.id == entryID }),
              archive.rooms[room].entries[idx].delivery == .inProgress else { return }
        let old = archive.rooms[room].entries[idx].body
        if old == status.text("執行中……", language: archive.settings.language) || text.count >= old.count {
            archive.rooms[room].entries[idx].body = text
            archive.rooms[room].updatedAt = .now
        }
    }

    func finishRoomReply(roomID: UUID, entryID: UUID, text: String, delivery: RoomDelivery) {
        guard let room = archive.rooms.firstIndex(where: { $0.id == roomID }),
              let idx = archive.rooms[room].entries.firstIndex(where: { $0.id == entryID }) else { return }
        archive.rooms[room].entries[idx].body = text
        archive.rooms[room].entries[idx].delivery = delivery
        archive.rooms[room].updatedAt = .now
    }

    /// Decrypts image/PDF attachments to a private temp folder; text files are inlined.
    func prepareAttachments(_ items: [ChatAttachment]) throws -> (files: [PreparedAttachment], inline: String, scratch: URL?) {
        guard let persistence, !items.isEmpty else { return ([], "", nil) }
        let texts = items.filter { $0.kind == .text }.compactMap { item in
            (try? persistence.loadAttachment(id: item.id)).map { (item, $0) }
        }
        let binaries = items.filter { $0.kind != .text }
        guard !binaries.isEmpty else { return ([], AttachmentPolicy.inline(texts), nil) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-attachments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = try binaries.map { item -> PreparedAttachment in
            let ext = item.kind == .pdf ? "pdf" : (item.fileName as NSString).pathExtension.lowercased()
            let file = scratch.appendingPathComponent("\(item.id.uuidString).\(ext)")
            try persistence.loadAttachment(id: item.id).write(to: file, options: .atomic)
            return PreparedAttachment(attachment: item, file: file)
        }
        return (files, AttachmentPolicy.inline(texts), scratch)
    }

    func finishRoundtableMinutes(_ id: UUID, text: String) {
        guard let topic = archive.roundtableTopics.firstIndex(where: { $0.id == id }) else { return }
        archive.roundtableTopics[topic].conclusion = text
        archive.roundtableTopics[topic].status = .conclusion
        archive.roundtableTopics[topic].calls += 1
    }
}
