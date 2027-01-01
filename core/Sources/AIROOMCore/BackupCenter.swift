import Foundation

/// The app owns its selections, image cache and automation timers.
@MainActor public protocol RestoreHost {
    var canRestore: Bool { get }
    func reloadCommands()
    func reloadAfterRestore()
    func startBackgroundWorkIfAllowed()
}

/// Backups of the local archive and password-protected exports share storage
/// gates and scoped access, regardless of which view requested them.
@MainActor public final class BackupCenter {
    private let state: ArchiveState
    private let drafts: ChatDraftBook
    private let restorer: StateRestorer
    /// Only the workstation has a command-room log waiting for its own timer.
    var flushPendingCommands: (@MainActor () -> Void)?
    private let fileAccess: any ScopedFileAccess
    private let report: @MainActor (BackupReport) -> Void
    /// Change observers and completion reports run synchronously on either host.
    package private(set) var isRestoring = false

    public init(state: ArchiveState, drafts: ChatDraftBook, fileAccess: (any ScopedFileAccess)? = nil,
                report: @escaping @MainActor (BackupReport) -> Void) {
        self.state = state
        self.drafts = drafts
        self.restorer = StateRestorer(fileAccess: fileAccess)
        self.fileAccess = fileAccess ?? PlatformDefaults.fileAccess
        self.report = report
    }

    public var unverifiedCopy: URL? { restorer.unverifiedCopy }
    #if os(Windows)
    /// Never admit a reentrant answer from a synchronous change observer.
    package var restoreQuestionID: String? { isRestoring ? nil : restorer.questionID?.uuidString }
    #endif
    public var onChange: (() -> Void)? {
        get { restorer.onChange }
        set { restorer.onChange = newValue }
    }

    public func confirm(using host: any RestoreHost) {
        guard !isRestoring, unverifiedCopy != nil else { return }
        isRestoring = true
        defer { isRestoring = false }
        // A busy host must be able to retry the very same question after it settles.
        guard let store = state.persistence, host.canRestore,
              let (source, copy) = restorer.takePendingConfirmation() else { return }
        replace(from: source, in: store, using: host, confirmedCopy: copy)
    }

    public func cancel() {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        guard let copy = restorer.cancelPendingConfirmation() else { return }
        enableMemoryOnlyEditing()
        report(.cancelled(copy: copy))
    }

    private func enableMemoryOnlyEditing() {
        state.persistence?.prepareWorkspace()
        state.memoryOnly = true
    }

    public func replace(from source: StateRestorer.Source, using host: any RestoreHost) {
        guard !isRestoring, unverifiedCopy == nil else { return }
        isRestoring = true
        defer { isRestoring = false }
        guard let store = state.persistence, host.canRestore else { return }
        replace(from: source, in: store, using: host, confirmedCopy: nil)
    }

    private func replace(from source: StateRestorer.Source, in store: LocalStateStore,
                         using host: any RestoreHost, confirmedCopy: URL?) {
        let pending = draftsForCopy
        switch restorer.replace(from: source, in: store, drafts: pending, confirmedUnverifiedCopy: confirmedCopy) {
        case .restored(let restored, let paused, let completion):
            let previousLanguage = state.archive.settings.language
            drafts.discard()
            state.archive = restored
            state.refreshAttachmentRepair(using: store)
            state.storageAvailable = true
            host.reloadCommands()
            store.prepareWorkspace()
            host.reloadAfterRestore()
            state.persist()
            host.startBackgroundWorkIfAllowed()
            report(.restored(completion, previousLanguage: previousLanguage, paused: paused))
        case .needsConfirmation(let copy):
            drafts.suspend(preserving: pending)
            state.storageAvailable = false
            state.memoryOnly = false
            report(.needsConfirmation(copy: copy))
        case .failed(let error):
            // Enabling memory-only editing can synchronously notify observers.
            let previousLanguage = state.archive.settings.language
            state.afterMaterialTransaction(rollbackFailed: error is AttachmentRollbackError)
            if confirmedCopy != nil { enableMemoryOnlyEditing() }
            report(.restoreFailed(error, previousLanguage: previousLanguage))
        }
    }

    /// Do not flush the editor or reset its timer just to make a copy. A
    /// failed save may already have drained the timer's set of pending topics.
    private var draftsForCopy: BackupDrafts? {
        if state.storage.canPersist { flushPendingCommands?() }
        let pending = drafts.pendingBackupDrafts()
        // A pending confirmation must keep the frozen snapshot, even if saving failed before the question.
        guard state.storage.canPersist, state.lastSaveFailed else { return pending }
        return BackupDrafts(unsaved: state.archive, pending: pending)
    }

    public func backup() {
        guard state.storage.canPersist, let store = state.persistence else { return }
        // A backup of an old plaintext account performs migration first.
        do {
            let file = try store.backup(drafts: draftsForCopy)
            state.afterMaterialTransaction()
            report(.backedUp(file))
        } catch {
            state.afterMaterialTransaction(rollbackFailed: error is AttachmentRollbackError)
            report(.backupFailed(error))
        }
    }

    public func backupFiles() -> [BackupFile] { state.persistence?.backups() ?? [] }

    #if os(Windows)
    package func backupListing() throws -> BackupListing {
        try state.persistence?.backupListing() ?? BackupListing(files: [], skipped: 0)
    }
    #endif

    private func read<T>(_ file: URL, operation: (LocalStateStore) throws -> T) -> Result<T, Error> {
        guard let store = state.persistence else { return .failure(WorkspaceError.missing("Application Support/AIROOMNative")) }
        return Result { try fileAccess.withAccess(to: file) { try operation(store) } }
    }

    public func previewBackup(_ file: URL) -> Result<BackupSummary, Error> {
        read(file) { try $0.preview(file) }
    }

    public func deleteBackup(_ file: URL) {
        guard state.storage.canPersist, let store = state.persistence else { return }
        do { try store.deleteBackup(file); report(.deleted) }
        catch { report(.deleteFailed(error)) }
    }

    public func exportPortable(to file: URL, password: String) -> Bool {
        guard state.storage.canPersist, let store = state.persistence else {
            report(.exportUnavailable)
            return false
        }
        do {
            try store.exportPortable(to: file, password: password, drafts: draftsForCopy)
            state.afterMaterialTransaction()
            report(.exported(file))
            return true
        } catch {
            state.afterMaterialTransaction(rollbackFailed: error is AttachmentRollbackError)
            report(.exportFailed(error))
            return false
        }
    }

    public func openPortable(_ file: URL, password: String) -> Result<PortableExport, Error> {
        read(file) { try $0.openPortable(file, password: password) }
    }
}
