import AIROOMFiles
import Foundation

/// A single write attempt. Only the host holds the request while the owner
/// decides. A client cannot nominate arbitrary paths to skip.
package final class DeletionReview {
    struct NeedsDecision: Error {}
    private(set) var kept: Set<String> = []

    #if os(Windows)
    package struct Request {
        package let protected: [WindowsUndoRefusal]
        package let remaining: [FileChange]
        fileprivate let scope: Scope
    }

    fileprivate struct Scope: Equatable {
        struct Version: Equatable {
            let path: Data
            let original, before, after: Data?
            let reason: WindowsUndoRefusal.Reason?
        }
        let id: UUID
        let destination: Data
        let folders: [TransactionFiles.Entry]
        let edits: [Version]
    }

    private let consent: Request?
    package private(set) var request: Request?
    package private(set) var checked = false
    package init(confirming request: Request? = nil) { consent = request }
    var confirming: Bool { consent != nil }

    fileprivate func decide(_ next: Request?, keeping paths: Set<String>) throws {
        guard !checked else { throw WorkspaceError.invalidPhase }
        checked = true
        if let consent {
            guard next?.scope == consent.scope else { throw WorkspaceError.invalidPhase }
            kept = paths
        } else if let next {
            request = next
            throw NeedsDecision()
        }
    }
    #endif
}

#if os(Windows)
/// Only forward writes into the owner's folder use this policy. Undo,
/// recovery, and merges between private copies retain their stricter rules.
struct DeletionPlan {
    typealias Edit = WorkspaceDirectory.Edit
    let writes: [Edit]
    let absent, kept: Set<String>

    init(_ edits: [Edit], for id: UUID, work: URL, destination: URL, review: DeletionReview?,
         copies: WorkspaceCopies, previous: DeskWrittenVersions? = nil) throws {
        let previouslyAdded = previous?.added ?? []
        var absent = Set<String>(), reasons: [String: WindowsUndoRefusal] = [:]
        let target = try workspaceIO { try WorkspaceRoot(destination) }
        for edit in edits where edit.after == nil {
            guard let expected = edit.before else { continue }
            if try workspaceIO({ try target.matches(edit.path, nil, checkPermissions: false) }) {
                // The owner has already removed it. Never claim it for Undo.
                absent.insert(edit.path)
                continue
            }
            // An earlier addition has no original in a round-wide undo.
            // Its newly acquired metadata must stay with the owner.
            let canRestore = !previouslyAdded.contains(edit.path)
            if let reason = try workspaceIO({ try target.protection(edit.path, before: expected, savingDownload: canRestore) }) {
                guard review != nil else { throw reason }
                reasons[edit.path] = reason
            }
        }
        self.absent = absent
        kept = Set(reasons.keys)
        writes = edits.compactMap { candidate in
            guard !absent.contains(candidate.path), reasons[candidate.path] == nil else { return nil }
            var edit = candidate
            edit.previouslyAdded = edit.after == nil && previouslyAdded.contains(edit.path)
            // Removing and then recreating a name within one round is an
            // edit of the old original. Retain its mark across that gap.
            if edit.before == nil, let previous, previous.hasExactPermissions,
               previous.paths.contains(edit.path), previous.current[edit.path] == nil {
                edit.previouslyDeleted = previous.originals[edit.path]
            }
            return edit
        }
        guard let review else { return }
        guard !kept.isEmpty else { try review.decide(nil, keeping: []); return }

        // No question about skipping a protected file can override a conflict
        // in another file. Include the contents of all pending edits, even
        // when the set of names and change kinds hasn't changed.
        let integrity = RecoveryIntegrity(snapshots: copies.snapshots)
        let versions = try edits.map { edit -> DeletionReview.Scope.Version in
            if !absent.contains(edit.path) {
                guard try workspaceIO({ try target.matches(edit.path, edit.before, checkPermissions: false) }) else {
                    throw WorkspaceError.conflict([edit.path])
                }
            }
            return try .init(path: Data(edit.path.utf8), original: workspaceIO { try target.reviewVersion(edit.path) },
                             before: edit.before.map(integrity.digest), after: edit.after.map(integrity.digest),
                             reason: reasons[edit.path]?.reason)
        }
        let folders = try [destination, work].map { url -> TransactionFiles.Entry in
            guard let item = try TransactionFiles().entry(at: url), item.kind == .directory else {
                throw WorkspaceError.unsafeFile(url.path)
            }
            return item
        }
        let scope = DeletionReview.Scope(id: id, destination: Data(destination.path.utf8), folders: folders, edits: versions)
        let remaining = writes.map {
            FileChange(path: $0.path, kind: $0.after == nil ? .deleted : ($0.before == nil ? .added : .modified))
        }
        try review.decide(.init(protected: edits.compactMap { reasons[$0.path] }, remaining: remaining, scope: scope), keeping: kept)
    }
}
#endif
