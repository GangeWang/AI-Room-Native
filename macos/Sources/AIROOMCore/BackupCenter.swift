import Foundation

/// Backups of the local archive and password-protected exports share storage
/// gates and scoped access, regardless of which view requested them.
@MainActor public final class BackupCenter {
    private let state: ArchiveState
    private let fileAccess: any ScopedFileAccess
    private let report: (String) -> Void

    public init(state: ArchiveState, fileAccess: (any ScopedFileAccess)? = nil,
                report: @escaping (String) -> Void) {
        self.state = state
        self.fileAccess = fileAccess ?? PlatformDefaults.fileAccess
        self.report = report
    }

    private func t(_ key: String) -> String {
        LocalizedUI.text(key, language: state.archive.settings.language)
    }

    public func backup() {
        guard state.storage == .saved, let store = state.persistence else { return }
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
        guard state.storage == .saved, let store = state.persistence else { return }
        do { try store.deleteBackup(file); report(t("備份已刪除。")) }
        catch { report("\(t("刪除失敗")): \(error.localizedDescription)") }
    }

    public func exportPortable(to file: URL, password: String) -> Bool {
        guard state.storage == .saved, let store = state.persistence else {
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
