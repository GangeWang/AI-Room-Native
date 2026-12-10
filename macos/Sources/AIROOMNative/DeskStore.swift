import AppKit
import Combine
import Foundation
import AIROOMCore

@MainActor
final class DeskStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    let engine: DeskEngine
    private var sharedChanges: AnyCancellable?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, deskWorkspace: DeskWorkspace? = nil,
         notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        engine = DeskEngine(state: archiveStore, services: DeskServices(
            runner: runner, workspace: workspace,
            isBusy: { [unowned activity] in !activity.isDeskIdle($0) },
            setBusy: { [unowned activity] agent, busy in
                if busy { activity.busyAgents.insert(agent) } else { activity.busyAgents.remove(agent) }
            },
            report: { [unowned status] in status.message = $0 },
            notify: notify), deskWorkspace: deskWorkspace)
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        engine.onDeskWillChange = { [weak self] in self?.objectWillChange.send() }
    }

    /// Pending task-copy changes and undo availability, per topic.
    var deskChanges: [UUID: [FileChange]] { engine.changes }
    var deskUndoable: Set<UUID> { engine.undoable }
    var deskRecoveryNotices: [UUID: DeskWorkspace.RecoveryNotice] { engine.recoveryNotices }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }

    private var persistence: LocalStateStore? { archiveStore.persistence }
    private var storageAvailable: Bool { archiveStore.storageAvailable }
    private var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    var language: InterfaceLanguage { archive.settings.language }

    func card(_ agent: MemberID) -> MemberCard? { archiveStore.card(agent) }
    func isBusy(_ agent: MemberID) -> Bool { !activity.isDeskIdle(agent) }

    private func executor(of agent: MemberID) -> Executor { archiveStore.executor(of: agent) }
    private func persist() { archiveStore.persist() }

    func loadAfterLaunch() {
        reloadDeskDrafts()
        engine.recoverInterruptedRounds()
    }

    func reloadAfterRestore() {
        reloadDeskDrafts()
        for agent in archive.members.map(\.agent) {
            if let topic = activeTopic(for: agent) { refreshDesk(topic.id) }
        }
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
        index(of: agent).map { archive.conversations[$0].messages } ?? []
    }

    // MARK: Member desk topics
    func activeTopic(for agent: MemberID) -> Conversation? {
        index(of: agent).map { archive.conversations[$0] }
    }

    /// Archived and open topics, newest first.
    func topics(for agent: MemberID) -> [Conversation] {
        archive.conversations.filter { $0.agent == agent }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func newTopic(for agent: MemberID) {
        guard activity.isDeskIdle(agent) else { return }
        archiveStore.flushDraft(agent)
        if engine.newTopic(for: agent) { archiveStore.loadDraft(agent) }
    }

    func openTopic(_ id: UUID) {
        guard let topic = archive.conversations.first(where: { $0.id == id }),
              activity.isDeskIdle(topic.agent), topic.archived else { return }
        let agent = topic.agent
        archiveStore.flushDraft(agent)
        if engine.openTopic(id) != nil { archiveStore.loadDraft(agent) }
    }

    func renameTopic(_ id: UUID, title: String) { engine.renameTopic(id, title: title) }

    func setTopicModel(_ agent: MemberID, model: String, choices: [ModelChoice]) {
        engine.setTopicModel(agent, model: model, choices: choices)
    }

    func setTopicEffort(_ agent: MemberID, effort: String) { engine.setTopicEffort(agent, effort: effort) }

    func draftChanged(_ agent: MemberID) { archiveStore.draftChanged(agent) }

    private func reloadDeskDrafts() {
        chatDrafts.removeAll()
        chatAttachments.removeAll()
        engine.resetForReload()
        for agent in archive.members.map(\.agent) { archiveStore.loadDraft(agent) }
    }

    // MARK: Attachments
    func addAttachments(_ urls: [URL], to agent: MemberID) {
        guard storageAvailable, let persistence else { return }
        var list = chatAttachments[agent] ?? []
        for url in urls {
            guard list.count < AttachmentPolicy.maxPerMessage else {
                statusMessage = AttachmentError.tooMany.localizedDescription; break
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true, (values.fileSize ?? 0) <= AttachmentPolicy.maxPDFBytes else {
                    throw AttachmentError.tooLarge(url.lastPathComponent)
                }
                let data = try Data(contentsOf: url)
                let attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data)
                if attachment.kind == .pdf && executor(of: agent) == .codex { throw AttachmentError.pdfNotSupported(attachment.fileName) }
                if attachment.kind != .text && !executor(of: agent).acceptsFiles { throw AttachmentError.filesNotSupported(attachment.fileName) }
                try persistence.storeAttachment(data, id: attachment.id)
                list.append(attachment)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
        chatAttachments[agent] = list
        archiveStore.flushDraft(agent)
        persist()
    }

    func removeDraftAttachment(_ id: UUID, from agent: MemberID) {
        chatAttachments[agent]?.removeAll { $0.id == id }
        archiveStore.flushDraft(agent)
        persist()
    }

    func attachmentData(_ id: UUID) -> Data? { try? persistence?.loadAttachment(id: id) }

    func submit(to agent: MemberID) {
        guard engine.submit(chatDrafts[agent] ?? "", attachments: chatAttachments[agent] ?? [], to: agent) else { return }
        chatDrafts[agent] = ""
        chatAttachments[agent] = []
    }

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

    private func index(of agent: MemberID) -> Int? { archiveStore.openTopicIndex(for: agent) }
}
