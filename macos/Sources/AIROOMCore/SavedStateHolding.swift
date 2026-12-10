import Foundation

/// Where the app keeps its saved state while it runs, as the workflow engines use it.
/// The app's archive store is the real one; tests keep the state in memory.
@MainActor
public protocol SavedStateHolding: AnyObject {
    var archive: SavedState { get set }
    /// False until the saved state has loaded (or when it cannot be saved).
    var storageAvailable: Bool { get }
    /// The sealed store attachments live in, when there is one.
    var persistence: LocalStateStore? { get }
    /// Saves `archive` now, reporting a failure to the owner.
    func persist()
}
