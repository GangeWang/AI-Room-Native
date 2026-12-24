import Foundation

/// A restored archive can have a different interface language. Keep the preference
/// from before adoption so the host can present the original completion separately.
public enum BackupReport: Sendable {
    case cancelled(copy: URL)
    case restored(StateRestorer.Completion, previousLanguage: InterfaceLanguage, paused: Bool)
    case needsConfirmation(copy: URL)
    case restoreFailed(any Error, previousLanguage: InterfaceLanguage)
    case backedUp(URL)
    case backupFailed(any Error)
    case deleted
    case deleteFailed(any Error)
    case exportUnavailable
    case exported(URL)
    case exportFailed(any Error)
}
