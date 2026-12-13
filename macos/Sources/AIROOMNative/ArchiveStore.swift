import Combine
import Foundation
import AIROOMCore

@MainActor
final class ArchiveStore: ObservableObject {
    /// The saved state and its file; this store adds the composers' drafts.
    let state: ArchiveState
    @Published var chatDrafts: [MemberID: String] = [:]
    @Published var chatAttachments: [MemberID: [ChatAttachment]] = [:]

    private(set) lazy var drafts = ChatDraftBook(state: state) { [weak self] member in
        (self?.chatDrafts[member] ?? "", self?.chatAttachments[member] ?? [])
    }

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

    func draftChanged(_ agent: MemberID) { drafts.changed(agent) }
    func flushDraft(_ agent: MemberID) { drafts.flush(agent) }
    func pendingBackupDrafts() -> BackupDrafts? { drafts.pendingBackupDrafts() }

    func loadDraft(_ agent: MemberID) {
        let draft = drafts.load(agent)
        chatDrafts[agent] = draft.text
        chatAttachments[agent] = draft.attachments
    }

    func suspendSavingForRestore(preserving pending: BackupDrafts?) {
        drafts.suspend(preserving: pending)
        storageAvailable = false
        state.memoryOnly = false
    }

    /// A failed launch skipped workspace setup. Read-only memory proposals still need a
    /// working directory, but this must not resume saving or change the damaged archive.
    func enableMemoryOnlyEditing() {
        persistence?.prepareWorkspace()
        state.memoryOnly = true
    }

    func discardPendingDrafts() { drafts.discard() }

    func updateRoomReply(roomID: UUID, entryID: UUID, text: String) {
        archive.updateRoomReply(roomID: roomID, entryID: entryID, text: text)
    }

    func finishRoomReply(roomID: UUID, entryID: UUID, text: String, delivery: RoomDelivery) {
        archive.finishRoomReply(roomID: roomID, entryID: entryID, text: text, delivery: delivery)
    }
}

extension ArchiveStore: SavedStateHolding {}
