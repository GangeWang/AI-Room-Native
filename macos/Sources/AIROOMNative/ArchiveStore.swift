import Combine
import Foundation
import AIROOMCore

@MainActor
final class ArchiveStore: ObservableObject {
    /// The saved state and its file; this store adds the composers' drafts.
    let state: ArchiveState
    @Published var chatDrafts: [MemberID: String] = [:]
    @Published var chatAttachments: [MemberID: [ChatAttachment]] = [:]

    private var draftSaveWork: DispatchWorkItem?
    private var dirtyDrafts: Set<MemberID> = []
    private var draftsBeforeSuspension: BackupDrafts?

    init(persistence: LocalStateStore?, runner: any CLIRunning, status: WorkbenchStatus) {
        state = ArchiveState(persistence: persistence, runner: runner, report: { status.message = $0 })
        state.onWillChange = { [weak self] in self?.objectWillChange.send() }
        // Chosen colors and names reach every view.
        state.onMembersChange = { saved in
            MemberDirectory.cards = Dictionary(saved.members.map { ($0.agent, $0) }, uniquingKeysWith: { first, _ in first })
            MemberDirectory.formerNames = saved.formerMembers
        }
    }

    var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }
    var storageAvailable: Bool {
        get { state.storageAvailable }
        set { state.storageAvailable = newValue }
    }
    var storage: StorageStatus { state.storage }
    var canEdit: Bool { state.canEdit }
    var persistence: LocalStateStore? { state.persistence }

    func loadInBackground(_ didLoad: @escaping @MainActor @Sendable (Result<SavedState, Error>) -> Void) {
        state.loadInBackground(didLoad)
    }

    func acceptLoadedState(_ loaded: SavedState) { state.acceptLoadedState(loaded) }
    func persist() { state.persist() }
    func saveArchive(_ saved: SavedState? = nil) throws { try state.saveArchive(saved) }

    func card(_ agent: MemberID) -> MemberCard? { state.card(agent) }
    var enabledMemberIDs: [MemberID] { state.enabledMemberIDs }
    func executor(of agent: MemberID) -> Executor { state.executor(of: agent) }
    func openTopicIndex(for agent: MemberID) -> Int? { state.openTopicIndex(for: agent) }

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
        // A retry can follow cancellations or a failed import. A nil snapshot also
        // matters: nothing typed while saving was suspended belongs in a backup.
        guard storageAvailable else { return draftsBeforeSuspension }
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

    func suspendSavingForRestore(preserving drafts: BackupDrafts?) {
        if storageAvailable { draftsBeforeSuspension = drafts }
        cancelDraftSave()
        storageAvailable = false
        state.memoryOnly = false
    }

    /// A failed launch skipped workspace setup. Read-only memory proposals still need a
    /// working directory, but this must not resume saving or change the damaged archive.
    func enableMemoryOnlyEditing() {
        persistence?.prepareWorkspace()
        state.memoryOnly = true
    }

    private func cancelDraftSave() {
        draftSaveWork?.cancel()
        draftSaveWork = nil
    }

    func discardPendingDrafts() {
        cancelDraftSave()
        dirtyDrafts.removeAll()
        draftsBeforeSuspension = nil
    }

    func updateRoomReply(roomID: UUID, entryID: UUID, text: String) {
        archive.updateRoomReply(roomID: roomID, entryID: entryID, text: text)
    }

    func finishRoomReply(roomID: UUID, entryID: UUID, text: String, delivery: RoomDelivery) {
        archive.finishRoomReply(roomID: roomID, entryID: entryID, text: text, delivery: delivery)
    }
}

extension ArchiveStore: SavedStateHolding {}
