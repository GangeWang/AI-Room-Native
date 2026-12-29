import Foundation
#if os(Windows)
import AIROOMFiles

package typealias RecycleFailure = AIROOMFiles.WindowsRecycleFailure

struct PartialRetirement: Error {
    let work: String
    let refusal: RecycleFailure
}

extension CommandDeliveryOutcome {
    /// Preserve any unrelated delivery problems and replace only the last
    /// cleanup instructions. A partial move must survive a restart.
    mutating func recordRefusal(_ error: any Error, workspace: RoomWorkspace, english: Bool) -> [String]? {
        guard var notes = retirementNotices(error, english: english) else { return nil }
        if let refusal = error as? RecycleFailure,
           refusal.path.utf16.elementsEqual(PathRules.windows.native(workspace.work.path).utf16) {
            // A later refusal can mean that the shell attempted a move and
            // could no longer verify the original. Do not reuse an old receipt.
            worktreeMove = refusal.reason == .pathTooLong ? WorktreeMoveReceipt(workspace) : nil
            if worktreeMove != nil {
                notes = [CommandLogText.moveWorktree.text(refusal.path, english: english)]
            }
        } else if error is PartialRetirement {
            worktreeMove = nil
        }
        while let last = problems.last, CommandLogText.isRecycleNotice(last) { problems.removeLast() }
        problems.append(contentsOf: notes)
        // A requested push must have succeeded. A deliberately local delivery
        // is also complete, even if only its Git directory refused recycling.
        if pushed || pushRequested == false { recyclePending = true }
        return notes
    }
}

func retirementNotices(_ error: any Error, english: Bool) -> [String]? {
    if let partial = error as? PartialRetirement {
        return [partial.refusal.message(english: english), CommandLogText.restoreWorktree.text(partial.work, english: english)]
    }
    if let refusal = error as? RecycleFailure { return [refusal.message(english: english)] }
    return nil
}

extension RecycleFailure {
    /// Only a snapshot of a copy that has already gone may be retired in
    /// place. A busy or unverified item must not be assumed safe to mark.
    func canRetainSnapshot(at round: URL) -> Bool {
        guard path.utf16.elementsEqual(PathRules.windows.native(round.path).utf16) else { return false }
        switch reason {
        case .pathTooLong, .unsafeName, .unavailable, .accessDenied: return true
        case .inUse, .unconfirmed: return false
        }
    }

    /// Command rooms save this line. The desk and projects use the same wording
    /// for immediate feedback, preserving the path as a single verbatim field.
    package func message(english: Bool) -> String {
        let line: CommandLogText = switch reason {
        case .pathTooLong: .recycleLongPath
        case .inUse: .recycleBusy
        case .accessDenied: .recycleDenied
        case .unsafeName: .recycleName
        case .unavailable: .recycleUnavailable
        case .unconfirmed: .recycleUnconfirmed
        }
        return line.text(path, english: english)
    }
}
#endif

/// Only issued for a delivered, clean worktree refused for its length. The
/// directory IDs bind a later, separately approved Git-only review to this room.
struct WorktreeMoveReceipt: Codable, Equatable, Sendable {
    private struct Directory: Codable, Equatable, Sendable {
        let volume, low, high: UInt64
        #if os(Windows)
        init?(_ url: URL) {
            guard let entry = try? TransactionFiles().entry(at: url), entry.kind == .directory else { return nil }
            volume = entry.volume
            low = entry.number
            high = entry.upperNumber
        }
        #endif
    }

    private let parent, metadata, work: Directory
    private let originalPath: String

    #if os(Windows)
    init?(_ workspace: RoomWorkspace) {
        guard let parent = Directory(workspace.work.deletingLastPathComponent()),
              let metadata = Directory(workspace.gitDirectory),
              let work = Directory(workspace.work) else { return nil }
        self.parent = parent
        self.metadata = metadata
        self.work = work
        originalPath = workspace.work.path
    }

    func isAbsent(_ workspace: RoomWorkspace) throws -> Bool {
        guard workspace.work.path.utf16.elementsEqual(originalPath.utf16),
              Directory(workspace.work.deletingLastPathComponent()) == parent,
              Directory(workspace.gitDirectory) == metadata else { throw CommandDeliveryError.planChanged }
        if try TransactionFiles().entry(at: workspace.work) == nil { return true }
        guard Directory(workspace.work) == work else { throw CommandDeliveryError.planChanged }
        return false
    }
    #endif
}

extension CommandRoom {
    package var isRetryingRecycle: Bool {
        #if os(Windows)
        guard let delivery, delivery.recyclePending == true, !delivery.retired,
              delivery.pushed || delivery.pushRequested == false,
              status == .finished, project == nil, delivery.head == head, delivery.branch == branch else { return false }
        return true
        #else
        return false
        #endif
    }
}
