import Foundation

@MainActor public protocol DraftSaveScheduling: AnyObject {
    func replace(after milliseconds: Int, _ save: @escaping @MainActor () -> Void)
    func cancel()
}

@MainActor private final class MainDraftScheduler: DraftSaveScheduling {
    private var next: DispatchWorkItem?

    func replace(after milliseconds: Int, _ save: @escaping @MainActor () -> Void) {
        cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.next = nil
            save()
        }
        next = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds), execute: work)
    }

    func cancel() {
        next?.cancel()
        next = nil
    }
}

/// The composer owns the live text and attachments. Read them at flush time,
/// since a message may have been sent or the active topic changed meanwhile.
@MainActor public final class ChatDraftBook {
    public typealias Draft = (text: String, attachments: [ChatAttachment])
    private let state: any SavedStateHolding
    private let scheduler: any DraftSaveScheduling
    private let composer: (MemberID) -> Draft
    private var dirty: Set<MemberID> = []
    private var frozen: BackupDrafts?

    public init(state: any SavedStateHolding, scheduler: (any DraftSaveScheduling)? = nil,
                composer: @escaping (MemberID) -> Draft) {
        self.state = state
        self.scheduler = scheduler ?? MainDraftScheduler()
        self.composer = composer
    }

    public func changed(_ member: MemberID) {
        guard state.storageAvailable else { return }
        dirty.insert(member)
        scheduler.replace(after: 800) { [weak self] in self?.savePending() }
    }

    /// Drain the same pending edits on timer delivery or just before quitting.
    /// A suspended restore's snapshot must never be flushed into the main file.
    /// Return whether a write was attempted, even if that write failed.
    @discardableResult
    package func savePending() -> Bool {
        guard state.storageAvailable, !dirty.isEmpty else { return false }
        scheduler.cancel()
        let members = dirty
        dirty.removeAll()
        for member in members { flush(member) }
        state.persist()
        return true
    }

    private func current(_ member: MemberID) -> Draft {
        let value = composer(member)
        return (String(value.text.prefix(30_000)), value.attachments)
    }

    public func flush(_ member: MemberID) {
        guard state.canEdit, let i = state.archive.openTopicIndex(for: member) else { return }
        let draft = current(member)
        state.archive.conversations[i].draft = draft.text
        state.archive.conversations[i].draftAttachments = draft.attachments
    }

    public func load(_ member: MemberID) -> Draft {
        guard let i = state.archive.openTopicIndex(for: member) else { return ("", []) }
        let topic = state.archive.conversations[i]
        return (topic.draft, topic.draftAttachments)
    }

    public func pendingBackupDrafts() -> BackupDrafts? {
        // A nil snapshot also matters. Memory-only edits must never enter a disk backup.
        guard state.storageAvailable else { return frozen }
        guard !dirty.isEmpty else { return nil }
        var copy = state.archive
        var topics: Set<UUID> = []
        for member in dirty {
            guard let i = copy.openTopicIndex(for: member) else { continue }
            let value = current(member)
            copy.conversations[i].draft = value.text
            copy.conversations[i].draftAttachments = value.attachments
            topics.insert(copy.conversations[i].id)
        }
        return BackupDrafts(state: copy, topics: topics)
    }

    public func suspend(preserving drafts: BackupDrafts?) {
        if state.storageAvailable { frozen = drafts }
        scheduler.cancel()
    }

    public func discard() {
        scheduler.cancel()
        dirty.removeAll()
        frozen = nil
    }
}
