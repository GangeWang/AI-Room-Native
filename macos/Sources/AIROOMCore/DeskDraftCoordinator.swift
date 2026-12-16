import Foundation

/// The live input fields belong to the host. Both the desk and backups read
/// them through the same draft book, even while a delayed save is pending.
@MainActor
package protocol DeskComposer: AnyObject {
    var chatDrafts: [MemberID: String] { get set }
    var chatAttachments: [MemberID: [ChatAttachment]] { get set }
}

@MainActor
package struct DeskDraftCoordinator {
    private let engine: DeskEngine
    private let composer: any DeskComposer
    private let fileAccess: any ScopedFileAccess
    private let report: @MainActor (DeskReport) -> Void
    package let drafts: ChatDraftBook

    package init(engine: DeskEngine, composer: any DeskComposer,
                 scheduler: (any DraftSaveScheduling)? = nil, fileAccess: (any ScopedFileAccess)? = nil,
                 report: @escaping @MainActor (DeskReport) -> Void) {
        self.engine = engine
        self.composer = composer
        self.fileAccess = fileAccess ?? PlatformDefaults.fileAccess
        self.report = report
        drafts = ChatDraftBook(state: engine.state, scheduler: scheduler) { [weak composer] member in
            (composer?.chatDrafts[member] ?? "", composer?.chatAttachments[member] ?? [])
        }
    }

    package func loadAfterLaunch() {
        reload()
        engine.recoverInterruptedRounds()
    }

    package func reloadAfterRestore() {
        reload()
        for member in engine.archive.members {
            if let topic = engine.activeTopic(for: member.agent) { engine.refresh(topic.id) }
        }
    }

    private func reload() {
        composer.chatDrafts.removeAll()
        composer.chatAttachments.removeAll()
        engine.resetForReload()
        for member in engine.archive.members { load(member.agent) }
    }

    private func load(_ agent: MemberID) {
        let draft = drafts.load(agent)
        composer.chatDrafts[agent] = draft.text
        composer.chatAttachments[agent] = draft.attachments
    }

    package func forgetRemovedMember(_ agent: MemberID) {
        composer.chatDrafts[agent] = nil
        composer.chatAttachments[agent] = nil
    }

    // Check before flushing so a blocked action leaves the archive alone.
    // The engine rechecks before switching, after any synchronous change notifications.
    package func newTopic(for agent: MemberID) {
        guard engine.state.canEdit, engine.idle(agent) else { return }
        drafts.flush(agent)
        if engine.newTopic(for: agent) { load(agent) }
    }

    package func openTopic(_ id: UUID) {
        guard let agent = engine.reopenableMember(for: id) else { return }
        drafts.flush(agent)
        if engine.openTopic(id) != nil { load(agent) }
    }

    package func addAttachments(_ urls: [URL], to agent: MemberID) {
        guard engine.state.storageAvailable, let persistence = engine.state.persistence else { return }
        let added = AttachmentImporter(persistence: persistence, fileAccess: fileAccess)
            .addToMessage(urls, existing: composer.chatAttachments[agent] ?? [], executor: engine.executor(of: agent))
        for problem in added.problems { report(.attachmentFailed(problem)) }
        composer.chatAttachments[agent] = added.attachments
        saveAttachments(for: agent)
    }

    package func removeDraftAttachment(_ id: UUID, from agent: MemberID) {
        guard engine.state.storageAvailable else { return }
        composer.chatAttachments[agent]?.removeAll { $0.id == id }
        saveAttachments(for: agent)
    }

    private func saveAttachments(for agent: MemberID) {
        drafts.flush(agent)
        engine.persist()
    }

    package func submit(to agent: MemberID) {
        // Submit the full input so the engine can reject an overlong message.
        guard engine.submit(composer.chatDrafts[agent] ?? "",
                            attachments: composer.chatAttachments[agent] ?? [], to: agent) else { return }
        composer.chatDrafts[agent] = ""
        composer.chatAttachments[agent] = []
    }
}
