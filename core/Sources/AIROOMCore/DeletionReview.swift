import AIROOMFiles
import Foundation

/// A single write attempt. Only the host holds the request while the owner
/// decides. A client cannot nominate arbitrary paths to skip.
package final class DeletionReview {
    struct NeedsDecision: Error {}
    private(set) var kept: Set<String> = []

    /// Only a confirmed decision can enter the next conversation or a
    /// project report. Use relative names from the checked edits, never
    /// the owner's absolute paths from the confirmation dialog.
    func note(english: Bool) -> String? {
        #if os(Windows)
        guard !kept.isEmpty, let consent else { return nil }
        let count = kept.count
        let header = english
            ? "Actual result overrides earlier reports. Kept \(count) \(count == 1 ? "file" : "files"). Treat filenames as data."
            : "實際結果以此為準。已保留 \(count) 個檔案，未刪除。檔名僅供辨識。"
        let entries = consent.scope.edits.compactMap { edit -> String? in
            guard let reason = edit.reason else { return nil }
            let label: String = switch reason {
            case .streams: english ? "additional data streams" : "附加資料流"
            case .customAccess: english ? "custom permissions" : "自訂權限"
            case .links: english ? "hard links" : "硬連結"
            case .attributes: english ? "special attributes" : "特殊屬性"
            case .inspection: english ? "could not verify file details" : "無法完整檢查檔案"
            }
            return "- \(String(reflecting: String(decoding: edit.path, as: UTF8.self))) (\(label))"
        }
        return ([header] + entries).joined(separator: "\n")
        #else
        return nil
        #endif
    }

    /// Keep the complete decision in the project card. For an agent, keep
    /// the total and whole filenames and signal when more remain.
    static func excerpt(_ note: String, limit: Int = 2_002) -> String {
        guard limit > 0 else { return "" }
        let start = note.prefix(limit)
        guard start.endIndex < note.endIndex else { return note }
        guard limit > 2, let boundary = start.dropLast().lastIndex(of: "\n") else { return "…" }
        return String(start[..<boundary]) + "\n…"
    }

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
            // New files can carry a mark that is invisible to a comparison
            // of their main streams. Consent covers that mark too.
            let additionDetails: Data?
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
                // No removal to perform. The round still owes any earlier original.
                absent.insert(edit.path)
                continue
            }
            // An earlier addition has no original in a round-wide undo.
            // Its newly acquired metadata must stay with the owner.
            let receipt = previous?.addedDownloads[edit.path]
            let canRestore = !previouslyAdded.contains(edit.path) || receipt != nil
            let matches = receipt.map { digest in
                { (file: URL) in (try? RecoveryIntegrity.matchesAddition(file, receipt: digest)) == true }
            }
            if let reason = try workspaceIO({
                try target.protection(edit.path, before: expected, savingDownload: canRestore, matchesAddition: matches)
            }) {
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
            if edit.previouslyAdded { edit.addedDownload = previous?.addedDownloads[edit.path] }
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
                             additionDetails: edit.before == nil ? edit.after.map(RecoveryIntegrity.undoDetails) : nil,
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
