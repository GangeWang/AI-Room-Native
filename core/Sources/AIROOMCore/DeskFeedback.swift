import Foundation

/// Keep the outcome separate from the snapshot list. Recovery reports the outcome
/// first, followed by the same outcome with cleanup details when there are any.
public struct DeskRecoveryResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case recovered
        case cleanupIncomplete
        case unlocked
        case anotherRecordPending
    }
    public let outcome: Outcome
    public let language: InterfaceLanguage
}

/// Reports never form part of the saved conversation or the next prompt.
public enum DeskReport: Sendable {
    case inputTooLong(limit: Int)
    case textOnly(Executor)
    case unreadableText(name: String)
    case omittedText(names: [String])
    case attachmentFailed(any Error)
    case failure(any Error)
    case workspaceFailed(any Error)
    case stopRequested(member: String)
    case stopNotAccepted
    case recovery(DeskRecoveryResult)
    case snapshots(after: DeskRecoveryResult?, result: DeskWorkspace.DiscardResult)
    /// A task copy that could not be compared, saved whole because its topic was to change folders.
    /// With a failure the snapshots were not cleared and the topic keeps its folder.
    case copyMovedToTrash(URL, snapshots: DeskWorkspace.DiscardResult, failure: (any Error)?)
    case unappliedChanges
    case applied(count: Int)
    case keptOriginals(count: Int)
    case applyFailed(any Error)
    case revertedSelection(count: Int)
    case revertedRound
    case revertedWithSnapshot(selectionCount: Int?, remaining: URL)
    case undoFailed(any Error)
}

public enum DeskNotice: Equatable, Sendable {
    case reply(member: String, text: String)
    case unfinished(member: String)
}
