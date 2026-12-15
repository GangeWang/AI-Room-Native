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
    private let fileAccess: any ScopedFileAccess
    private let report: (String) -> Void
    /// Change observers and completion reports run synchronously on either host.
    private(set) var isRestoring = false

    public init(state: ArchiveState, drafts: ChatDraftBook, fileAccess: (any ScopedFileAccess)? = nil,
                report: @escaping (String) -> Void) {
        self.state = state
        self.drafts = drafts
        self.restorer = StateRestorer(language: { state.archive.settings.language }, fileAccess: fileAccess)
        self.fileAccess = fileAccess ?? PlatformDefaults.fileAccess
        self.report = report
    }

    public var unverifiedCopy: URL? { restorer.unverifiedCopy }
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
        report(state.archive.settings.language == .english
            ? "Cancelled. Changes from now on stay in this session and are not saved; the original data is kept in the backup \(copy.lastPathComponent)."
            : "已取消。接下來的修改只留在這次開啟的 App，不會寫入；原本的資料保留在備份 \(copy.lastPathComponent)。")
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
        let pending = drafts.pendingBackupDrafts()
        switch restorer.replace(from: source, in: store, drafts: pending, confirmedUnverifiedCopy: confirmedCopy) {
        case .restored(let restored, let paused, let message):
            drafts.discard()
            state.archive = restored
            state.storageAvailable = true
            host.reloadCommands()
            store.prepareWorkspace()
            host.reloadAfterRestore()
            state.persist()
            host.startBackgroundWorkIfAllowed()
            report(message + (paused ? t("排程與成員閒聊已暫停，需要時到「排程與直播」重新打開。") : ""))
        case .needsConfirmation(let message):
            drafts.suspend(preserving: pending)
            state.storageAvailable = false
            state.memoryOnly = false
            report(message)
        case .failed(let message):
            if confirmedCopy != nil { enableMemoryOnlyEditing() }
            report(message)
        }
    }

    private func t(_ key: String) -> String {
        LocalizedUI.text(key, language: state.archive.settings.language)
    }

    public func backup() {
        guard state.storage.canPersist, let store = state.persistence else { return }
        do { report("\(t("備份完成")): \(try store.backup().path)") }
        catch { report("\(t("備份失敗")): \(error.localizedDescription)") }
    }

    public func backupFiles() -> [BackupFile] { state.persistence?.backups() ?? [] }

    private func read<T>(_ file: URL, operation: (LocalStateStore) throws -> T) -> Result<T, Error> {
        guard let store = state.persistence else { return .failure(WorkspaceError.missing("Application Support/AIROOMNative")) }
        return Result { try fileAccess.withAccess(to: file) { try operation(store) } }
    }

    public func previewBackup(_ file: URL) -> Result<BackupSummary, Error> {
        read(file) { try $0.preview(file) }
    }

    public func deleteBackup(_ file: URL) {
        guard state.storage.canPersist, let store = state.persistence else { return }
        do { try store.deleteBackup(file); report(t("備份已刪除。")) }
        catch { report("\(t("刪除失敗")): \(error.localizedDescription)") }
    }

    public func exportPortable(to file: URL, password: String) -> Bool {
        guard state.storage.canPersist, let store = state.persistence else {
            report(state.archive.settings.language == .english
                   ? "Saving is unavailable. No file was exported." : "目前無法儲存，未匯出檔案。")
            return false
        }
        do {
            try store.exportPortable(to: file, password: password)
            report("\(t("匯出完成")): \(file.path)")
            return true
        } catch {
            report("\(t("匯出失敗")): \(error.localizedDescription)")
            return false
        }
    }

    public func openPortable(_ file: URL, password: String) -> Result<PortableExport, Error> {
        read(file) { try $0.openPortable(file, password: password) }
    }
}
