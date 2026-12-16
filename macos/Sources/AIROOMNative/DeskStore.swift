import AppKit
import Combine
import Foundation
import AIROOMCore

@MainActor
final class DeskStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let engine: DeskEngine
    var work: any StoppableWork { engine }
    private let editing: DeskDraftCoordinator
    private var sharedChanges: AnyCancellable?

    /// Bind the engine to the same archive and activity that publish changes to these views.
    static func make(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
                     runner: any CLIRunning, workspace: URL, deskWorkspace: DeskWorkspace? = nil,
                     draftScheduler: (any DraftSaveScheduling)? = nil,
                     notify: @escaping @MainActor (String, String) -> Void = { _, _ in })
        -> (desk: DeskStore, backups: BackupCenter) {
        let state = archiveStore.state
        let services = DeskServices(
            runner: runner, workspace: workspace, activity: activity.state,
            report: { status.message = DeskPresentation(language: state.archive.settings.language).text($0) },
            notify: { notice in
                let message = DeskPresentation.notification(notice)
                notify(message.title, message.body)
            })
        let session = DeskSession(state: state, composer: archiveStore, services: services,
                                  deskWorkspace: deskWorkspace, scheduler: draftScheduler,
                                  reportBackup: { report in
                                      status.message = BackupPresentation(language: state.archive.settings.language).text(report)
                                  })
        return (DeskStore(archiveStore: archiveStore, activity: activity, session: session), session.backups)
    }

    private init(archiveStore: ArchiveStore, activity: AgentActivity, session: DeskSession) {
        self.archiveStore = archiveStore
        self.activity = activity
        engine = session.engine
        editing = session.editing
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        engine.onDeskWillChange = { [weak self] in self?.objectWillChange.send() }
    }

    /// Pending task-copy changes and undo availability, per topic.
    var deskChanges: [UUID: [FileChange]] { engine.changes }
    var deskUndoable: Set<UUID> { engine.undoable }
    var deskRecoveryNotices: [UUID: DeskWorkspace.RecoveryNotice] { engine.recoveryNotices }

    private var archive: SavedState { archiveStore.archive }
    var language: InterfaceLanguage { archive.settings.language }

    func card(_ agent: MemberID) -> MemberCard? { archiveStore.card(agent) }
    func isBusy(_ agent: MemberID) -> Bool { !activity.isDeskIdle(agent) }

    func loadAfterLaunch() { editing.loadAfterLaunch() }

    // A backup can replace a draft while keeping the same conversation ID.
    struct InputTarget: Hashable {
        let member: MemberID
        let topic: UUID?
        let lastSubmission: UUID?
        let generation: Int
    }

    private var inputGeneration = 0

    func inputTarget(for agent: MemberID) -> InputTarget {
        let topic = activeTopic(for: agent)
        // A successful attachment-only send also ends the draft, even when its text stays empty.
        let lastSubmission = topic?.messages.last { $0.role == .user }?.id
        return InputTarget(member: agent, topic: topic?.id, lastSubmission: lastSubmission,
                           generation: inputGeneration)
    }

    func reloadAfterRestore() {
        inputGeneration += 1
        editing.reloadAfterRestore()
    }

    var chatDrafts: [MemberID: String] {
        get { archiveStore.chatDrafts }
        set { archiveStore.chatDrafts = newValue }
    }
    var chatAttachments: [MemberID: [ChatAttachment]] {
        get { archiveStore.chatAttachments }
        set { archiveStore.chatAttachments = newValue }
    }

    func messages(for agent: MemberID) -> [ChatMessage] {
        activeTopic(for: agent)?.messages ?? []
    }

    // MARK: Member desk topics
    func activeTopic(for agent: MemberID) -> Conversation? {
        engine.activeTopic(for: agent)
    }

    /// Archived and open topics, newest first.
    func topics(for agent: MemberID) -> [Conversation] {
        archive.conversations.filter { $0.agent == agent }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func newTopic(for agent: MemberID) { editing.newTopic(for: agent) }
    func openTopic(_ id: UUID) { editing.openTopic(id) }

    func renameTopic(_ id: UUID, title: String) { engine.renameTopic(id, title: title) }

    func setTopicModel(_ agent: MemberID, model: String, choices: [ModelChoice]) {
        engine.setTopicModel(agent, model: model, choices: choices)
    }

    func setTopicEffort(_ agent: MemberID, effort: String) { engine.setTopicEffort(agent, effort: effort) }

    func draftChanged(_ agent: MemberID) { editing.drafts.changed(agent) }
    func forgetRemovedMember(_ agent: MemberID) { editing.forgetRemovedMember(agent) }

    // MARK: Attachments
    func addAttachments(_ urls: [URL], to agent: MemberID) { editing.addAttachments(urls, to: agent) }
    func removeDraftAttachment(_ id: UUID, from agent: MemberID) { editing.removeDraftAttachment(id, from: agent) }
    func attachmentData(_ id: UUID) -> Data? { try? archiveStore.persistence?.loadAttachment(id: id) }
    func submit(to agent: MemberID) { editing.submit(to: agent) }

    // MARK: Member desk folders
    func deskFolderURL(for agent: MemberID) -> URL? { engine.folderURL(for: agent) }
    func refreshDesk(_ topicID: UUID) { engine.refresh(topicID) }
    func recoverDesk(_ agent: MemberID) { engine.recover(agent) }

    func revealDeskRecovery(_ journal: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([journal])
    }

    func finishManualDeskRecovery(_ agent: MemberID, topicID: UUID, notice: DeskWorkspace.RecoveryNotice) {
        engine.finishManualRecovery(agent, topicID: topicID, notice: notice)
    }

    /// nil = personal folder. A topic with unapplied copy changes must apply or discard first.
    func setTopicFolder(_ agent: MemberID, to url: URL?) { engine.setTopicFolder(agent, to: url) }
    func applyDeskChanges(_ agent: MemberID) { engine.applyChanges(agent) }

    struct InterruptedUndoReview: Identifiable {
        let id: UUID
        let changes: [FileChange]
    }

    func requestDeskUndo(_ agent: MemberID) -> InterruptedUndoReview? {
        engine.requestUndo(agent).map { InterruptedUndoReview(id: $0.topic, changes: $0.changes) }
    }

    func undoDeskRound(_ agent: MemberID, topicID: UUID, reviewedPaths: Set<String>? = nil) {
        engine.undoRound(agent, topicID: topicID, reviewedPaths: reviewedPaths)
    }

    func discardDeskCopy(_ agent: MemberID) { engine.discardCopy(agent) }
    func stop(agent: MemberID) { engine.stop(agent: agent) }
}
