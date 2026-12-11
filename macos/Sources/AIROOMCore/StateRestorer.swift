import Foundation

/// Replaces the current data with a backup or an import. The current data is backed up
/// first; if that copy cannot be read back, nothing changes until the owner confirms.
/// Schedules and member chat in the restored data are paused before it is first written.
@MainActor
public final class StateRestorer {
    public enum Source {
        case backup(URL)
        case portable(PortableExport)
    }

    public enum Outcome {
        /// Written; the caller adopts it. `paused` when schedules or chat were switched off.
        case restored(SavedState, paused: Bool, message: String)
        /// The safety copy of the current data could not be verified: saving must stop
        /// until the owner confirms (`takePendingConfirmation`) or cancels. Saving stays off
        /// after a cancel; edits stay in memory and the unverified copy is kept.
        case needsConfirmation(message: String)
        case failed(message: String)
    }

    private let language: @MainActor () -> InterfaceLanguage
    private let fileAccess: any ScopedFileAccess
    private var pending: Source?

    /// Called before `unverifiedCopy` changes.
    public var onChange: (() -> Void)?
    /// The unverified safety copy the owner is asked about.
    public private(set) var unverifiedCopy: URL? { willSet { onChange?() } }

    /// `fileAccess` defaults to the platform's own way of reading a picked file.
    public init(language: @escaping @MainActor () -> InterfaceLanguage, fileAccess: (any ScopedFileAccess)? = nil) {
        self.language = language
        self.fileAccess = fileAccess ?? PlatformDefaults.fileAccess
    }

    private func tr(_ zh: String, _ en: String) -> String { language() == .english ? en : zh }

    public func replace(from source: Source, in persistence: LocalStateStore, drafts: BackupDrafts?,
                        confirmedUnverifiedCopy: URL? = nil) -> Outcome {
        do {
            var paused = false
            let prepare: (inout SavedState) -> Void = { paused = StateRecovery.prepareRestored(&$0) }
            let restored: SavedState
            let done: String
            switch source {
            case .backup(let file):
                restored = try fileAccess.withAccess(to: file) {
                    try persistence.restore(from: file, confirmedUnverifiedCopy: confirmedUnverifiedCopy,
                                            drafts: drafts, prepare: prepare)
                }
                done = tr("恢復完成，請重新核對各 CLI 登入狀態。", "Restore complete. Check the CLI sign-ins on this Mac.")
            case .portable(let export):
                restored = try persistence.importPortable(export, confirmedUnverifiedCopy: confirmedUnverifiedCopy,
                                                          drafts: drafts, prepare: prepare)
                done = LocalizedUI.text("匯入完成，原本的資料已先備份。請在這台 Mac 重新登入各 CLI。", language: language())
            }
            let result = confirmedUnverifiedCopy == nil ? done :
                tr("資料替換完成，原始副本仍保存在備份清單。", "Data replaced. The raw copy is still in the backup list.")
            return .restored(restored, paused: paused, message: result)
        } catch LocalBackupError.unverifiedSafetyBackup(let file) {
            pending = source
            unverifiedCopy = file
            return .needsConfirmation(message: LocalBackupError.unverifiedSafetyBackup(file).localizedDescription)
        } catch {
            return .failed(message: tr("無法替換目前資料", "Could not replace current data") + " · " + error.localizedDescription)
        }
    }

    /// The request the owner just confirmed, with the copy they accepted; clears the question.
    public func takePendingConfirmation() -> (source: Source, copy: URL)? {
        guard let source = pending, let copy = unverifiedCopy else { return nil }
        cancelPendingConfirmation()
        return (source, copy)
    }

    /// Clears the question and returns the copy it was about, or nil when nothing was waiting.
    @discardableResult
    public func cancelPendingConfirmation() -> URL? {
        guard pending != nil, let copy = unverifiedCopy else { return nil }
        pending = nil
        unverifiedCopy = nil
        return copy
    }
}
