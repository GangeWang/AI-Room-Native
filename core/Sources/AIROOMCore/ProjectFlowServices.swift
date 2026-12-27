import AIROOMFiles
import Foundation

/// Members out of quota in a project, and the waits recorded for them.
/// The app's quota waits are the real one; tests use a stand-in.
@MainActor
public protocol FlowQuotaWaiting: AnyObject {
    func clear(_ id: UUID, refreshingAccounts: Bool)
    /// Members who get no new task now.
    func unavailableMembers(_ id: UUID) -> Set<MemberID>
    func recordWait(_ id: UUID, agent: MemberID, stage: String, message: String)
}

/// Everything a project flow uses from outside itself, passed in so tests can use stand-ins.
public struct ProjectFlowServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    public var quotaWaits: any FlowQuotaWaiting
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// When supplied, a decision must be durable before the first call is scheduled.
    var saveOwnerDecision: (@MainActor () -> Bool)?
    /// Posts the owner's message to the project's meeting room and lets the members answer.
    public var post: @MainActor (_ roomID: UUID, _ text: String, _ displayName: String) -> Bool
    /// An action outcome. Nil clears the status on cancellation.
    public var report: @MainActor (ProjectReport?) -> Void
    /// What the project room is doing right now; nil when it is idle.
    public var progress: @MainActor (ProjectProgress?) -> Void
    /// Structured notice for the host to present.
    public var notify: @MainActor (ProjectNotice) -> Void
    /// Moves a deleted project's copies out of the way; the Trash unless a test puts them elsewhere.
    public var moveToTrash: (URL) throws -> Void

    public init(runner: any CLITaskRunning, workspace: URL, quotaWaits: any FlowQuotaWaiting,
                activity: ActivityState,
                post: @escaping @MainActor (UUID, String, String) -> Bool = { _, _, _ in false },
                report: @escaping @MainActor (ProjectReport?) -> Void = { _ in },
                progress: @escaping @MainActor (ProjectProgress?) -> Void = { _ in },
                notify: @escaping @MainActor (ProjectNotice) -> Void = { _ in },
                moveToTrash: @escaping (URL) throws -> Void = { _ = try SystemTrash().move($0) }) {
        self.runner = runner
        self.workspace = workspace
        self.quotaWaits = quotaWaits
        self.activity = activity
        self.post = post
        self.report = report
        self.progress = progress
        self.notify = notify
        self.moveToTrash = moveToTrash
    }
}
