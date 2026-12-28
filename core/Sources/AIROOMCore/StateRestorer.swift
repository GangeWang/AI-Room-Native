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

    public enum Completion: Equatable, Sendable {
        case backup
        case portable
        case confirmed
    }

    public enum Outcome {
        /// Written; the caller adopts it. `paused` when schedules or chat were switched off.
        case restored(SavedState, paused: Bool, completion: Completion)
        /// The safety copy of the current data could not be verified: saving must stop
        /// until the owner confirms (`takePendingConfirmation`) or cancels. Saving stays off
        /// after a cancel; edits stay in memory and the unverified copy is kept.
        case needsConfirmation(copy: URL)
        case failed(any Error)
    }

    private let fileAccess: any ScopedFileAccess
    private var pending: Source?

    /// Called before `unverifiedCopy` changes.
    public var onChange: (() -> Void)?
    /// The unverified safety copy the owner is asked about.
    public private(set) var unverifiedCopy: URL? {
        willSet { onChange?() }
        didSet {
            #if os(Windows)
            // A second request can have the same path. Only its lifetime matters.
            questionID = unverifiedCopy.map { _ in UUID() }
            #endif
        }
    }
    #if os(Windows)
    private(set) var questionID: UUID?
    #endif

    /// `fileAccess` defaults to the platform's own way of reading a picked file.
    public init(fileAccess: (any ScopedFileAccess)? = nil) {
        self.fileAccess = fileAccess ?? PlatformDefaults.fileAccess
    }

    public func replace(from source: Source, in persistence: LocalStateStore, drafts: BackupDrafts?,
                        confirmedUnverifiedCopy: URL? = nil) -> Outcome {
        do {
            var paused = false
            let prepare: (inout SavedState) -> Void = { paused = StateRecovery.prepareRestored(&$0) }
            let restored: SavedState
            let completion: Completion
            switch source {
            case .backup(let file):
                restored = try fileAccess.withAccess(to: file) {
                    try persistence.restore(from: file, confirmedUnverifiedCopy: confirmedUnverifiedCopy,
                                            drafts: drafts, prepare: prepare)
                }
                completion = .backup
            case .portable(let export):
                restored = try persistence.importPortable(export, confirmedUnverifiedCopy: confirmedUnverifiedCopy,
                                                          drafts: drafts, prepare: prepare)
                completion = .portable
            }
            return .restored(restored, paused: paused, completion: confirmedUnverifiedCopy == nil ? completion : .confirmed)
        } catch LocalBackupError.unverifiedSafetyBackup(let file) {
            pending = source
            unverifiedCopy = file
            return .needsConfirmation(copy: file)
        } catch {
            return .failed(error)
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
