import Foundation

/// A single desk workspace for clients without a window. Loading starts once, off the main
/// actor. Wait for isLoaded and inspect storage before sending work. A failed load still
/// leaves a usable restore entry point. No account discovery or automation runs on launch.
@MainActor
public final class HeadlessDeskHost {
    /// The host receives outcomes, without depending on the Mac presentation layer.
    public enum Report: Sendable {
        case loadFailed(any Error)
        case saveFailed(any Error)
        case desk(DeskReport)
        case backup(BackupReport)
        case member(MemberReport)
    }

    private final class Input: DeskComposer {
        private let changes: WillChangeObservers
        init(changes: WillChangeObservers) { self.changes = changes }
        var chatDrafts: [MemberID: String] = [:] { willSet { changes.send() } }
        var chatAttachments: [MemberID: [ChatAttachment]] = [:] { willSet { changes.send() } }
    }

    private let state: ArchiveState
    private let activity: ActivityState
    private let changes = WillChangeObservers()
    private let input: Input
    private let session: DeskSession
    private let roster: MemberRoster
    private let obsShowInProgress: @MainActor () -> Bool
    private let proposingMemory: @MainActor () -> Bool

    /// True when recovery finishes, including a failed read. Only .saved allows disk writes.
    public private(set) var isLoaded = false
    public private(set) var initialLoadError: Error?
    public var storage: StorageStatus { state.storage }
    public var unverifiedCopy: URL? { session.backups.unverifiedCopy }
    package var preferences: WorkstationSettings { WorkstationSettings(state: state) }
    package var quitReason: QuitConfirmation.Reason? {
        state.quitReason(restoreQuestionPending: unverifiedCopy != nil)
    }

    public func prepareToQuit() -> QuitConfirmation.Reason? {
        if ready { state.saveBeforeQuit(session.editing.drafts) }
        return quitReason
    }

    public func prepareToQuitAfterSaving() async -> QuitConfirmation.Reason? {
        _ = prepareToQuit()
        while state.writesPending {
            await state.persistence?.writes.waitUntilIdle()
            if ready { state.saveBeforeQuit(session.editing.drafts, retryFailure: false) }
        }
        return quitReason
    }

    public init(store: LocalStateStore?, runner: any CLIRunning, activity: ActivityState? = nil,
                scheduler: (any DraftSaveScheduling)? = nil, fileAccess: (any ScopedFileAccess)? = nil,
                obsShowInProgress: @escaping @MainActor () -> Bool = { false },
                proposingMemory: @escaping @MainActor () -> Bool = { false },
                report: @escaping @MainActor (Report) -> Void = { _ in },
                notify: @escaping @MainActor (DeskNotice) -> Void = { _ in }) {
        let state = ArchiveState(persistence: store, runner: runner, report: { error, _ in report(.saveFailed(error)) })
        let activity = activity ?? ActivityState()
        self.state = state
        self.activity = activity
        self.obsShowInProgress = obsShowInProgress
        self.proposingMemory = proposingMemory
        input = Input(changes: changes)
        let services = DeskServices(runner: runner, workspace: store?.workspace ?? FileManager.default.temporaryDirectory,
                                    activity: activity, report: { report(.desk($0)) }, notify: notify)
        session = DeskSession(state: state, composer: input, services: services,
                              scheduler: scheduler, fileAccess: fileAccess, reportBackup: { report(.backup($0)) })
        roster = MemberRoster(state: state, activity: activity, report: { report(.member($0)) })
        session.backups.onChange = { [weak self] in self?.changes.send() }
        state.loadInBackground { [weak self] result in
            guard let self else { return }
            LaunchSequence.prepare(result, state: state, reportLoadFailure: { error in
                self.initialLoadError = error
                report(.loadFailed(error))
            }, recoverCommands: { StateRecovery.recoverCommands(in: state) },
               loadDesk: self.session.editing.loadAfterLaunch)
            self.changes.send()
            self.isLoaded = true
        }
    }

    /// Retain the cancellation closure for as long as the client needs pre-change notifications.
    public func observeWillChange(_ body: @escaping () -> Void) -> @MainActor () -> Void {
        let archive = state.observeWillChange(body)
        let work = activity.observeWillChange(body)
        let fields = changes.observe(body)
        return {
            archive.cancel()
            work.cancel()
            fields.cancel()
        }
    }

    public func member(_ agent: MemberID) -> MemberCard? { state.card(agent) }
    public func updateMember(_ card: MemberCard) {
        guard ready else { return }
        roster.updateMember(card)
    }
    public func isBusy(_ agent: MemberID) -> Bool { !activity.isDeskIdle(agent) }
    public func activeTopic(for agent: MemberID) -> Conversation? { session.engine.activeTopic(for: agent) }
    public func draft(for agent: MemberID) -> String { input.chatDrafts[agent] ?? "" }
    public func attachments(for agent: MemberID) -> [ChatAttachment] { input.chatAttachments[agent] ?? [] }

    private var ready: Bool { isLoaded && !session.backups.isRestoring && unverifiedCopy == nil }

    /// Keep the complete input for validation. Call draftChanged to schedule persistence.
    /// Unreadable archives still accept transient text, just like the Mac input field.
    public func setDraft(_ text: String, for agent: MemberID) {
        guard ready, member(agent) != nil else { return }
        input.chatDrafts[agent] = text
    }

    public func draftChanged(_ agent: MemberID) {
        guard ready, state.storageAvailable, member(agent) != nil else { return }
        session.editing.drafts.changed(agent)
    }

    public func addAttachments(_ files: [URL], to agent: MemberID) {
        guard ready, member(agent) != nil else { return }
        session.editing.addAttachments(files, to: agent)
    }

    public func removeAttachment(_ id: UUID, from agent: MemberID) {
        guard ready, state.storageAvailable, member(agent) != nil else { return }
        session.editing.removeDraftAttachment(id, from: agent)
    }

    public func newTopic(for agent: MemberID) {
        guard ready, state.canEdit, member(agent) != nil else { return }
        session.editing.newTopic(for: agent)
    }

    public func openTopic(_ id: UUID) {
        guard ready, state.canEdit else { return }
        session.editing.openTopic(id)
    }

    public func submit(to agent: MemberID) {
        guard ready, member(agent) != nil else { return }
        session.editing.submit(to: agent)
    }

    public func stop(agent: MemberID) { session.engine.stop(agent: agent) }

    public var canRestore: Bool {
        Workstation.canRestore(loaded: isLoaded, hasStore: state.persistence != nil,
                               running: activity.anythingRunning, obsShowInProgress: obsShowInProgress(),
                               proposingMemory: proposingMemory())
    }

    public func restore(from source: StateRestorer.Source) {
        session.backups.replace(from: source, using: Recovery(host: self))
    }

    public func confirmRestore() {
        session.backups.confirm(using: Recovery(host: self))
    }

    public func cancelRestore() {
        session.backups.cancel()
    }

    private struct Recovery: RestoreHost {
        let host: HeadlessDeskHost
        var canRestore: Bool { host.canRestore }
        func reloadCommands() { StateRecovery.recoverCommands(in: host.state) }
        func reloadAfterRestore() { host.session.editing.reloadAfterRestore() }
        // This host has no window, command engines or background schedules to restart.
        func startBackgroundWorkIfAllowed() {}
    }
}
