import Foundation

/// Where the app keeps its saved state while it runs, as the workflow engines use it.
/// The app's archive store is the real one; tests keep the state in memory.
@MainActor
public protocol SavedStateHolding: AnyObject {
    var archive: SavedState { get set }
    /// False until the saved state has loaded (or when it cannot be saved).
    var storageAvailable: Bool { get }
    /// Whether the archive may be changed, even when nothing can be written.
    var canEdit: Bool { get }
    /// The sealed store attachments live in, when there is one.
    var persistence: LocalStateStore? { get }
    /// Saves `archive` now, reporting a failure to the owner.
    func persist()
}

extension SavedStateHolding {
    public var canEdit: Bool { storageAvailable }
}

/// A core type that reads and saves the app's state through `state`. The helpers below are
/// the ones every engine needs, kept here once instead of copied into each type.
@MainActor
protocol SavedStateBacked: AnyObject {
    var state: any SavedStateHolding { get }
}

extension SavedStateBacked {
    var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }
    func t(_ key: String) -> String { LocalizedUI.text(key, language: archive.settings.language) }
    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }
    func executor(of agent: MemberID) -> Executor { archive.executor(of: agent) }
    func persist() { state.persist() }
}
