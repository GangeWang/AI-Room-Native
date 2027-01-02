import AIROOMFiles
import Foundation

#if os(Windows)
package typealias WindowsUndoRefusal = AIROOMFiles.WindowsOriginalKept
#endif

/// Preserve the public Core error contract across the filesystem boundary.
func workspaceIO<T>(_ operation: () throws -> T) throws -> T {
    do { return try operation() }
    catch let error as WorkspaceFileError {
        switch error {
        case .missing(let path): throw WorkspaceError.missing(path)
        case .unsafeFile(let path): throw WorkspaceError.unsafeFile(path)
        case .conflict(let paths): throw WorkspaceError.conflict(paths)
        case .recoveryRequired(let path): throw WorkspaceError.recoveryRequired(path)
        }
    }
}

/// Owns the worktree's paging, conflict checks and transaction order.
final class WorkspaceDirectory {
    struct Edit {
        var path: String
        var before: URL?
        var after: URL?
        var checkPermissions = false
        #if os(Windows)
        var previouslyAdded = false
        var addedDownload: RecoveryIntegrity.AddedDownload?
        var previouslyDeleted: URL?
        #endif
    }

    private let root: WorkspaceRoot
    private let folder: URL
    private let copies: WorkspaceCopies

    init(_ folder: URL, copies: WorkspaceCopies = WorkspaceCopies()) throws {
        self.folder = folder
        self.copies = copies
        root = try workspaceIO { try WorkspaceRoot(folder) }
    }

    static func canComparePOSIXPermissions(on fileSystem: String) -> Bool {
        WorkspaceRoot.canComparePOSIXPermissions(on: fileSystem)
    }

    @discardableResult
    static func pathComponents(_ path: String) throws -> [String] {
        try workspaceIO { try WorkspaceRoot.pathComponents(path) }
    }

    static func equal(_ first: URL, _ second: URL, checkPermissions: Bool = false) throws -> Bool {
        try workspaceIO { try WorkspaceRoot.equal(first, second, checkPermissions: checkPermissions) }
    }

    static func readRegularFile(_ url: URL) throws -> (data: Data, identity: WorkspaceIdentity) {
        try workspaceIO { try WorkspaceRoot.readRegularFile(url) }
    }

    struct TextPage: Encodable {
        let text: String
        let nextOffset: Int?
    }

    func readText(_ path: String, offset: Int, limit: Int) throws -> TextPage {
        guard offset >= 0, limit >= 0, limit < Int.max else { throw WorkspaceError.unsafeFile(path) }
        let bytes = try workspaceIO { try root.read(path, offset: offset, count: limit + 1) }
        guard !bytes.contains(0) else { throw WorkspaceError.unsafeFile(path) }

        if bytes.count <= limit, let text = String(data: bytes, encoding: .utf8) {
            return TextPage(text: text, nextOffset: nil)
        }
        if bytes.count > limit {
            // Back up to a UTF-8 scalar boundary. The next page starts at
            // the first byte that was left out of this page.
            for end in stride(from: limit, through: max(1, limit - 3), by: -1) {
                let (nextOffset, overflow) = offset.addingReportingOverflow(end)
                if !overflow, let text = String(data: bytes.prefix(end), encoding: .utf8) {
                    return TextPage(text: text, nextOffset: nextOffset)
                }
            }
        }
        throw WorkspaceError.unsafeFile(path)
    }

    struct DirectoryPage: Encodable {
        let entries: [String]
        let nextAfter: String?
    }

    func listEntries(_ path: String, after: String?, limit: Int) throws -> DirectoryPage {
        // Use the same byte order for sorting and the cursor comparison.
        func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

        var entries: [String] = []
        try workspaceIO {
            try root.forEachName(in: path) { name in
                guard WorktreePath.normalize(name) == name,
                      after.map({ precedes($0, name) }) ?? true else { return }
                entries.append(name)
                if entries.count == 2 * (limit + 1) {
                    entries.sort(by: precedes)
                    entries.removeLast(limit + 1)
                }
            }
        }
        let page = Array(entries.sorted(by: precedes).prefix(limit))
        return DirectoryPage(entries: page, nextAfter: entries.count > limit ? page.last : nil)
    }

    func transact(_ edits: [Edit], journal: URL, commit: () throws -> Void = {}) throws {
        guard !copies.exists(journal) else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        try preflight(edits)
        #if os(Windows)
        // An in-process task merge normally writes straight from the task.
        // A new download needs a fixed source for both installation and
        // rollback. Never authorize removing a stream from a mutable copy.
        var frozen: URL?
        defer {
            if let frozen, !copies.exists(journal) { try? copies.remove(frozen) }
        }
        let edits = try edits.enumerated().map { index, edit -> Edit in
            guard edit.before == nil, let file = edit.after,
                  try RecoveryIntegrity.addedDownload(file) != nil else { return edit }
            let directory = frozen ?? journal.deletingLastPathComponent().appendingPathComponent("downloads-\(UUID())")
            if frozen == nil {
                try workspaceIO { try copies.snapshots.createPrivateTransaction(directory) }
                frozen = directory
            }
            let saved = directory.appendingPathComponent("after-\(index)")
            try workspaceIO { try root.saveReplacement(file, to: saved, expected: nil, before: nil) }
            return Edit(path: edit.path, before: nil, after: saved, checkPermissions: true)
        }
        #endif
        let entries = edits.map {
            ["path": $0.path, "before": $0.before?.path ?? "", "after": $0.after?.path ?? ""]
        }
        let data = try JSONSerialization.data(withJSONObject: ["destination": folder.path, "edits": entries],
                                              options: [.prettyPrinted, .sortedKeys])
        try Self.writeJournal(data, to: journal)
        try applyJournaled(edits, journal: journal, usingSnapshots: false, commit: commit)
        do { try copies.remove(journal) }
        catch { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    func preflight(_ edits: [Edit]) throws {
        let conflicts = try edits.filter { try !matches($0.path, $0.before, checkPermissions: $0.checkPermissions) }.map(\.path)
        guard conflicts.isEmpty else { throw WorkspaceError.conflict(conflicts) }
    }

    static func writeJournal(_ data: Data, to journal: URL) throws {
        try workspaceIO { try WorkspaceRoot.writeJournal(data, to: journal) }
    }

    func applyJournaled(_ edits: [Edit], journal: URL, usingSnapshots: Bool = true,
                        preparation: WorkspacePreparation? = nil, commit: () throws -> Void) throws {
        try workspaceIO { try preparation?.requireClear() }
        var applied: [Edit] = []
        #if os(Windows)
        let removals = WorkspaceRoot.PendingRemovals(in: root, beside: journal)
        #endif
        do {
            try preflight(edits)
            for edit in edits {
                #if os(Windows)
                if let before = edit.before, edit.after == nil {
                    try workspaceIO { try removals.hold(edit.path, expected: before, verifyingSnapshot: usingSnapshots) }
                    continue
                }
                #endif
                try replace(edit.path, expected: edit.before, with: edit.after, checkPermissions: edit.checkPermissions, preparation: preparation)
                applied.append(edit)
            }
            try commit()
        } catch {
            var restored = true
            for edit in applied.reversed() {
                do { try replace(edit.path, expected: edit.after, with: edit.before, checkPermissions: edit.checkPermissions, preparation: preparation) }
                catch { restored = false }
            }
            #if os(Windows)
            try workspaceIO { try removals.rollback() }
            #endif
            if case WorkspaceError.recoveryRequired = error { throw error }
            do { try preparation?.requireClear() }
            catch { throw WorkspaceError.recoveryRequired(journal.path) }
            if !restored { throw WorkspaceError.recoveryRequired(journal.path) }
            try? copies.remove(journal)
            throw error
        }
        #if os(Windows)
        // The accompanying metadata is already committed. A cleanup failure
        // keeps the original and the journal, and must not roll back other edits.
        try workspaceIO { try removals.commit() }
        #endif
    }

    #if os(Windows)
    /// Replacing contents cannot change the destination's download streams.
    /// A rejected deletion must not leave a permanently retired question.
    static func preservesMetadata(_ edits: [Edit], folder: URL) throws -> Bool {
        let root = try workspaceIO { try WorkspaceRoot(folder) }
        for edit in edits {
            guard let before = edit.before else { continue }
            if let after = edit.after {
                guard try RecoveryIntegrity.undoDetails(before) == RecoveryIntegrity.undoDetails(after)
                else { return false }
            } else if try workspaceIO({ try root.protection(edit.path, before: before) }) != nil {
                return false
            }
        }
        return true
    }
    #endif

    /// Copy a reviewed version without authorizing replacement or deletion.
    func archive(_ path: String, from expected: URL?, to destination: URL,
                 captured: Set<String> = []) throws -> URL? {
        guard let expected else {
            guard try holds(nil, at: path) else { throw WorkspaceError.conflict([path]) }
            return nil
        }
        if captured.contains(destination.lastPathComponent) { return destination }
        try workspaceIO { try root.saveOriginal(path, expected: expected, to: destination, checkPermissions: true) }
        return destination
    }

    /// Capture the on-disk original and the exact replacement before exposing a recovery record.
    func snapshot(_ edits: [Edit], inside folder: URL, preserveUnchangedPermissions: Bool,
                  preserveReplacementMetadata: Bool = false, captured: Set<String> = []) throws -> [Edit] {
        try preflight(edits)
        return try edits.enumerated().map { index, edit in
            var before: URL?
            if let expected = edit.before {
                let saved = folder.appendingPathComponent("before-\(index)")
                try workspaceIO {
                    if captured.contains(saved.lastPathComponent) { return }
                    #if os(Windows)
                    let capture = (preserveUnchangedPermissions && !edit.previouslyAdded) || edit.addedDownload != nil
                    try root.saveOriginal(edit.path, expected: expected, to: saved, checkPermissions: edit.checkPermissions,
                                          removing: edit.after == nil, forward: capture)
                    if let download = edit.addedDownload, try !download.matches(saved) {
                        throw WorkspaceError.conflict([edit.path])
                    }
                    #else
                    try root.saveOriginal(edit.path, expected: expected, to: saved, checkPermissions: edit.checkPermissions)
                    #endif
                }
                before = saved
            }
            var after: URL?
            if let replacement = edit.after {
                let saved = folder.appendingPathComponent("after-\(index)")
                try workspaceIO {
                    if captured.contains(saved.lastPathComponent) { return }
                    #if os(Windows)
                    // Rebasing an internal task needs the exact reviewed file, including download metadata.
                    let restore = preserveReplacementMetadata || (!preserveUnchangedPermissions && edit.before == nil)
                        ? replacement : edit.previouslyDeleted
                    try root.saveReplacement(replacement, to: saved, expected: preserveUnchangedPermissions ? edit.before : nil,
                                             before: before, restoringFrom: restore)
                    #else
                    try root.saveReplacement(replacement, to: saved,
                                             expected: preserveUnchangedPermissions ? edit.before : nil, before: before)
                    #endif
                }
                after = saved
            }
            return Edit(path: edit.path, before: before, after: after, checkPermissions: true)
        }
    }

    /// Classify all paths before recovery writes anything. Return the reverse edits still needed.
    func recoveryEdits(_ edits: [Edit]) throws -> [Edit] {
        var needed: [Edit] = [], conflicts: [String] = []
        for edit in edits.reversed() {
            if try matches(edit.path, edit.before, checkPermissions: edit.checkPermissions) { continue }
            if try matches(edit.path, edit.after, checkPermissions: edit.checkPermissions) {
                #if os(Windows)
                if edit.before == nil, edit.after != nil {
                    try workspaceIO { try root.checkRecoveryRemoval(edit.path, frozen: edit.checkPermissions ? edit.after : nil) }
                }
                #endif
                needed.append(Edit(path: edit.path, before: edit.after, after: edit.before, checkPermissions: edit.checkPermissions))
            } else {
                conflicts.append(edit.path)
            }
        }
        guard conflicts.isEmpty else { throw WorkspaceError.conflict(conflicts) }
        return needed
    }

    func recoverPreparation(_ preparation: WorkspacePreparation?) throws {
        guard let preparation else { return }
        try workspaceIO { try root.recoverPreparation(preparation) }
    }

    func recover(_ edits: [Edit], preparation: WorkspacePreparation? = nil) throws {
        for edit in edits {
            try replace(edit.path, expected: edit.before, with: edit.after, checkPermissions: edit.checkPermissions, preparation: preparation)
        }
    }

    /// Whether the file at `path` has the content of `file`; nil means there is no file.
    func holds(_ file: URL?, at path: String) throws -> Bool { try matches(path, file, checkPermissions: false) }

    private func matches(_ path: String, _ expected: URL?, checkPermissions: Bool) throws -> Bool {
        try workspaceIO { try root.matches(path, expected, checkPermissions: checkPermissions) }
    }

    private func replace(_ path: String, expected: URL?, with replacement: URL?, checkPermissions: Bool,
                         preparation: WorkspacePreparation?) throws {
        try workspaceIO {
            try preparation?.requireClear()
            try root.replace(path, expected: expected, with: replacement, checkPermissions: checkPermissions, preparation: preparation)
            try preparation?.requireClear()
        }
    }
}
