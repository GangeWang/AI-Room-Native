import AIROOMFiles
import Foundation

/// Snapshot transaction shared by desk edits and project acceptance. Private destinations
/// come from the host, never from a path embedded in a journal.
final class DeskRecovery {
    enum Target: String, Codable, CaseIterable { case baseline, work, written }

    struct FileEdit: Codable {
        let path: String
        let before: Bool
        let after: Bool
        #if os(Windows)
        var undoDetails: Data? = nil
        #endif

        static func freezing(_ edit: WorkspaceDirectory.Edit) throws -> Self {
            var saved = Self(path: edit.path, before: edit.before != nil, after: edit.after != nil)
            #if os(Windows)
            // Only a deletion or its inverse installs a previously missing original.
            if saved.before != saved.after, let file = edit.before ?? edit.after {
                saved.undoDetails = try RecoveryIntegrity.undoDetails(file)
            }
            #endif
            return saved
        }
    }

    struct Snapshot: Codable {
        let target: Target
        let before: Bool
    }

    struct Record: Codable {
        let id: UUID
        let destination: String
        let edits: [FileEdit]
        let snapshots: [Snapshot]
        var project: ProjectWriteIdentity? = nil
        var digests: [String: Data]? = nil
        var rolledBack = false
        var legacyCleanup: Bool? = nil
        var tracksPreparation: Bool? = nil
    }

    struct JournalRevision: Equatable, Sendable {
        let identity: WorkspaceIdentity
        let digest: Data
    }

    private let folder: URL
    private let journal: URL
    private let targets: [Target: URL]
    private let copies: WorkspaceCopies
    private let files: any ProjectWriteFiles
    private let onCreate: ((String) throws -> Void)?

    init(folder: URL, journal: URL, targets: [Target: URL], copies: WorkspaceCopies = WorkspaceCopies(),
         files: any ProjectWriteFiles = TransactionFiles(), onCreate: ((String) throws -> Void)? = nil) {
        self.folder = folder
        self.journal = journal
        self.targets = targets
        self.copies = copies
        self.files = files
        self.onCreate = onCreate
    }

    func transactionFolder(_ id: UUID) -> URL {
        Self.transactionFolder(id, beside: journal)
    }

    private static func transactionFolder(_ id: UUID, beside journal: URL) -> URL {
        journal.deletingLastPathComponent().appendingPathComponent("transaction-\(id.uuidString)", isDirectory: true)
    }

    func prepare(_ edits: [WorkspaceDirectory.Edit], preservePermissions: Bool, project: ProjectWriteIdentity? = nil,
                 snapshots: ([WorkspaceDirectory.Edit], URL) throws -> [Target: URL]) throws -> Record {
        let id = UUID()
        let transaction = transactionFolder(id)
        try copies.snapshots.createPrivateTransaction(transaction)
        do {
            let destination = try WorkspaceDirectory(folder, copies: copies)
            let files = try destination.snapshot(edits, inside: transaction, preserveUnchangedPermissions: preservePermissions)
            let planned = try snapshots(files, transaction)
            let changes = try Target.allCases.compactMap { target -> Snapshot? in
                guard let source = planned[target], let destination = targets[target] else { return nil }
                let existing = copies.exists(destination)
                if existing { try copies.copy(destination, to: snapshotURL(target, before: true, transaction)) }
                try copies.copy(source, to: snapshotURL(target, before: false, transaction))
                return Snapshot(target: target, before: existing)
            }
            let saved = try files.map(FileEdit.freezing)
            var record = Record(id: id, destination: folder.standardizedFileURL.path, edits: saved,
                                snapshots: changes, project: project)
            record.tracksPreparation = true
            record.digests = try integrity.capture(frozenItems(record, transaction))
            try WorkspaceDirectory.writeJournal(JSONEncoder().encode(record), to: journal)
            return record
        } catch {
            try? copies.remove(transaction)
            throw error
        }
    }

    func apply(_ record: Record, completingUndoAt receipt: URL? = nil, commit: () throws -> Void = {}) throws {
        let transaction = transactionFolder(record.id)
        defer { if !copies.exists(journal) { try? copies.remove(transaction) } }
        try record.project?.validate(folder, journal: journal, files: files)
        try verifyTransaction(record)
        let destination = try WorkspaceDirectory(folder, copies: copies)
        let preparation = try preparation(for: record)
        try destination.applyJournaled(fileEdits(record, transaction), journal: journal, preparation: preparation) {
            do {
                for snapshot in record.snapshots {
                    let target = try targetURL(snapshot.target)
                    let before = snapshot.before ? snapshotURL(snapshot.target, before: true, transaction) : nil
                    guard try sameSnapshot(target, before) else { throw WorkspaceError.conflict([target.path]) }
                }
                for snapshot in record.snapshots {
                    try replaceSnapshot(snapshot.target, with: snapshotURL(snapshot.target, before: false, transaction), in: transaction)
                    #if os(Windows)
                    if snapshot.target == .written, record.project == nil {
                        let written = try targetURL(.written)
                        let originals = written.appendingPathComponent("originals")
                        if try copies.snapshots.isPlainDirectory(originals) {
                            try RecoveryIntegrity.checkUndoVersions(written, files: copies.snapshots.files(in: originals))
                        }
                    }
                    #endif
                }
                try commit()
            } catch {
                if case WorkspaceError.conflict = error, record.project == nil { throw error }
                do { try restoreSnapshots(snapshotsToRestore(record, transaction), in: transaction) }
                catch { throw WorkspaceError.recoveryRequired(journal.path) }
                throw error
            }
        }
        do {
            // Publish completion in the same directory before any best-effort
            // snapshot cleanup. Until then the recovery journal stays live.
            if let receipt { try copies.move(journal, to: receipt) }
            else { try copies.remove(journal) }
        }
        catch { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    private enum Journal {
        case current(Record)
        case legacy(Legacy)
    }

    private func decodeJournal(_ data: Data) throws -> Journal {
        let destination = folder.standardizedFileURL.path
        if let record = try? JSONDecoder().decode(Record.self, from: data) {
            guard PathRules.current.isSame(record.destination, destination),
                  Set(record.edits.map(\.path)).count == record.edits.count,
                  Set(record.snapshots.map(\.target)).count == record.snapshots.count,
                  record.snapshots.allSatisfy({ targets[$0.target] != nil }) else {
                throw WorkspaceError.unsafeFile(journal.path)
            }
            return .current(record)
        }
        guard let legacy = try? JSONDecoder().decode(Legacy.self, from: data),
              PathRules.current.isSame(legacy.destination, destination) else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        return .legacy(legacy)
    }

    static func journalSnapshot(_ journal: URL) throws -> (data: Data, revision: JournalRevision) {
        let file = try WorkspaceDirectory.readRegularFile(journal)
        return (file.data, JournalRevision(identity: file.identity, digest: ContentHash.sha256(file.data)))
    }

    static func archiveManualRecovery(journal: URL, revision: JournalRevision, incompleteStage: URL?,
                                      copies: WorkspaceCopies = WorkspaceCopies(),
                                      trash: (URL) throws -> URL) throws -> DeskWorkspace.DiscardResult {
        let directory = journal.deletingLastPathComponent()
        let snapshot = try journalSnapshot(journal)
        guard snapshot.revision == revision else { throw WorkspaceError.recoveryRequired(journal.path) }
        // Check again before each move, since Trash can take time and the journal is moved last.
        func trashConfirmed(_ item: URL) throws -> URL {
            guard try journalSnapshot(journal).revision == revision else { throw WorkspaceError.recoveryRequired(journal.path) }
            return try trash(item)
        }
        #if os(Windows)
        if let record = try? JSONDecoder().decode(Record.self, from: snapshot.data) {
            try workspaceIO { try WorkspacePreparation.requireNoOriginals(in: transactionFolder(record.id, beside: journal)) }
        }
        #endif
        if let incompleteStage, incompleteStage.path == directory.path {
            return moveToTrash([incompleteStage], copies: copies, trash: trashConfirmed)
        }

        var files = [incompleteStage].compactMap { $0 }
        let decoder = JSONDecoder()
        let current = try? decoder.decode(Record.self, from: snapshot.data)
        if let current, current.legacyCleanup != true {
            files.append(transactionFolder(current.id, beside: journal))
        } else if current?.legacyCleanup == true || (try? decoder.decode(Legacy.self, from: snapshot.data)) != nil {
            let names = journal.lastPathComponent == "write-back.json"
                ? ["baseline-previous", "baseline-next"] : ["undo-expected"]
            files.append(contentsOf: names.map { directory.appendingPathComponent($0, isDirectory: true) })
        }
        for item in files where copies.exists(item) {
            guard try copies.snapshots.isPlainDirectory(item) else { throw WorkspaceError.unsafeFile(item.path) }
        }
        // Keep the journal as the lock until all identified data has moved.
        return moveToTrash(files + [journal], copies: copies, trash: trashConfirmed)
    }

    func availableAction(_ data: Data) -> DeskWorkspace.RecoveryNotice.Action {
        guard let record = try? decodeJournal(data) else { return .inspectUnavailable }
        switch record {
        case .current(let current):
            if current.rolledBack { return .recover }
            do {
                try verifyTransaction(current)
                try preparation(for: current)?.validateReceipt()
                return .recover
            } catch { return .inspectUnavailable }
        case .legacy:
            if (try? legacySnapshots()) != nil { return .recover }
            return isWriteBack ? .inspectLegacyWriteBack : .inspectLegacyUndo
        }
    }

    /// A damaged undo snapshot may prevent restoration without invalidating the
    /// recorded output. Never infer a first write from a missing receipt alone.
    func matchesFirstWrite(_ record: Record, reported: [FileChange]) throws -> Bool {
        guard let round = record.project?.round, !record.rolledBack, !record.edits.isEmpty,
              record.destination == folder.standardizedFileURL.path,
              record.snapshots.count == 1, let snapshot = record.snapshots.first,
              snapshot.target == .written, !snapshot.before, let digests = record.digests,
              Set(record.edits.map(\.path)).count == record.edits.count else { return false }
        let transaction = transactionFolder(record.id)
        guard Set(digests.keys) == Set(frozenItems(record, transaction).map(\.lastPathComponent)) else { return false }
        let stage = journal.deletingLastPathComponent()
        let paths = Set(reported.map(\.path))
        guard try WorkspacePaths.matches(stage, round), record.edits.allSatisfy({ paths.contains($0.path) }) else { return false }
        let staging = WorkspaceStaging(reading: stage.deletingLastPathComponent(), copies: copies, shortNames: true)
        return try staging.matchesFirstWrite(id: round, original: folder, reported: reported, files: files) { target, work in
            for edit in fileEdits(record, transaction) {
                guard let after = edit.after else {
                    guard work[edit.path] == nil else { return false }
                    continue
                }
                guard let file = work[edit.path], let expected = digests[after.lastPathComponent] else { return false }
                // A replacement can inherit permissions from the original. In that case
                // the journal identifies the frozen output rather than the working file.
                var version = file
                if try integrity.digest(file) != expected {
                    guard try copies.snapshots.isPlainDirectory(transaction),
                          try files.entry(at: after)?.kind == .regular, try integrity.digest(after) == expected else { return false }
                    version = after
                }
                // A restored original can have a different mode. Compare the verified
                // contents here; write-back preserves the owner's mode for content edits.
                guard try target.holds(version, at: edit.path) else { return false }
            }
            return true
        }
    }

    /// The caller first verifies the project identity and frozen transaction.
    /// A match of the working copy alone cannot distinguish an interrupted write
    /// from a later edit by the owner.
    func matchesCompletedWrite(_ record: Record) throws -> Bool {
        guard !record.rolledBack, record.digests != nil, !record.edits.isEmpty,
              record.snapshots.count == 1, let snapshot = record.snapshots.first,
              snapshot.target == .written, snapshot.before else { return false }
        let transaction = transactionFolder(record.id)
        let prior = snapshotURL(.written, before: true, transaction)
        let next = snapshotURL(.written, before: false, transaction)
        let current = try targetURL(.written)
        // The old receipt may already have moved out of the way when the
        // install stopped. An absent receipt alone is never enough evidence.
        let displaced = transaction.appendingPathComponent("written-displaced")
        guard try sameSnapshot(current, prior) ||
            (files.entry(at: current) == nil && sameSnapshot(displaced, prior)) else { return false }
        let edits = fileEdits(record, transaction)
        let destination = try WorkspaceDirectory(folder, copies: copies)
        // If even one path is still at its previous version this was a partial write.
        guard try destination.recoveryEdits(edits).count == edits.count else { return false }
        return try WorkspaceStaging.matchesReceiptUpdate(edits, prior: prior, next: next)
    }

    /// Manual acceptance can skip restoring the target. When there is a
    /// verified preparation, settle it before retiring its only evidence.
    func settlePreparation(revision: JournalRevision) throws -> [URL] {
        let snapshot = try Self.journalSnapshot(journal)
        guard snapshot.revision == revision, case .current(let record) = try decodeJournal(snapshot.data),
              let identity = record.project, !record.rolledBack else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        guard let preparation = try preparation(for: record) else { return [] }
        try identity.validate(folder, journal: journal, files: files)
        try verifyTransaction(record)
        guard try Self.journalSnapshot(journal).revision == revision else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        try WorkspaceDirectory(folder, copies: copies).recoverPreparation(preparation)
        return try preparation.retainedPaths(in: folder)
    }

    /// Install the verified private receipt, never the working copy or a fresh
    /// snapshot of the owner's files. Leave the journal in place on failure.
    func recordCompletedWrite(revision: JournalRevision) throws -> [URL] {
        let snapshot = try Self.journalSnapshot(journal)
        guard snapshot.revision == revision, case .current(let record) = try decodeJournal(snapshot.data),
              let identity = record.project, record.legacyCleanup != true else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        try identity.validate(folder, journal: journal, files: files)
        try verifyTransaction(record)
        guard try matchesCompletedWrite(record), try Self.journalSnapshot(journal).revision == revision else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        let transaction = transactionFolder(record.id)
        let destination = try WorkspaceDirectory(folder, copies: copies)
        let preparation = try preparation(for: record)
        try destination.recoverPreparation(preparation)
        let kept = try preparation?.retainedPaths(in: folder) ?? []
        try replaceSnapshot(.written, with: snapshotURL(.written, before: false, transaction), in: transaction)
        return kept
    }

    func recover(revision: JournalRevision? = nil, trash: (URL) throws -> URL) throws -> DeskWorkspace.DiscardResult {
        let snapshot = try Self.journalSnapshot(journal)
        guard revision == nil || revision == snapshot.revision else { throw WorkspaceError.recoveryRequired(journal.path) }
        let value = try decodeJournal(snapshot.data)
        guard case .current(var record) = value else {
            if case .legacy(let legacy) = value { return try recoverLegacy(legacy, trash: trash) }
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        try record.project?.validate(folder, journal: journal, files: files)
        let transaction = transactionFolder(record.id)
        var kept: [URL] = []
        if !record.rolledBack {
            try verifyTransaction(record)
            let destination = try WorkspaceDirectory(folder, copies: copies)
            let preparation = try preparation(for: record)
            let returning = try destination.restorableOriginals(preparation)
            let edits = try destination.recoveryEdits(fileEdits(record, transaction).filter { !returning.contains($0.path) })
            let snapshots = try snapshotsToRestore(record, transaction)
            if let revision, try Self.journalSnapshot(journal).revision != revision {
                throw WorkspaceError.recoveryRequired(journal.path)
            }
            // The current file may not have changed yet. An interrupted
            // preparation is still ours even when no reverse edits are needed.
            let restored = try destination.recoverPreparation(preparation, restoring: true)
            guard restored == returning else { throw WorkspaceError.recoveryRequired(journal.path) }
            kept = try preparation?.retainedPaths(in: folder) ?? []
            try destination.recover(edits, preparation: preparation)
            try restoreSnapshots(snapshots, in: transaction)
            record.rolledBack = true
            try copies.snapshots.write(JSONEncoder().encode(record), to: journal, atomic: true)
        }
        #if os(Windows)
        try workspaceIO { try WorkspacePreparation.requireNoOriginals(in: transaction) }
        #endif
        if record.legacyCleanup == true {
            let directory = journal.deletingLastPathComponent()
            return Self.moveToTrash([directory.appendingPathComponent("baseline-previous"),
                                     directory.appendingPathComponent("baseline-next"), journal], copies: copies, trash: trash)
        }
        var result: DeskWorkspace.DiscardResult
        if revision != nil {
            let saved = try Self.journalSnapshot(journal)
            guard let finished = try? JSONDecoder().decode(Record.self, from: saved.data),
                  finished.id == record.id, finished.rolledBack else { throw WorkspaceError.recoveryRequired(journal.path) }
            result = try Self.archiveManualRecovery(journal: journal, revision: saved.revision,
                                                    incompleteStage: nil, copies: copies, trash: trash)
        } else {
            result = Self.moveToTrash([transaction, journal], copies: copies, trash: trash)
        }
        result.retainedPreparations = kept
        return result
    }

    private var integrity: RecoveryIntegrity { RecoveryIntegrity(snapshots: copies.snapshots) }

    /// Derive every path from known targets and edit indices, never from the digest keys.
    private func frozenItems(_ record: Record, _ transaction: URL) -> [URL] {
        var items = fileEdits(record, transaction).flatMap { [$0.before, $0.after].compactMap { $0 } }
        for snapshot in record.snapshots {
            if snapshot.before { items.append(snapshotURL(snapshot.target, before: true, transaction)) }
            items.append(snapshotURL(snapshot.target, before: false, transaction))
        }
        return items
    }

    private func verifyTransaction(_ record: Record) throws {
        let directory = transactionFolder(record.id)
        guard try copies.snapshots.isPlainDirectory(directory) else { throw WorkspaceError.unsafeFile(directory.path) }
        // Old transactions still use their original per-file and receipt conflict checks.
        if let digests = record.digests {
            try integrity.verify(frozenItems(record, directory), against: digests)
        }
        #if os(Windows)
        for (edit, saved) in zip(fileEdits(record, directory), record.edits) {
            if let expected = saved.undoDetails {
                guard let file = edit.before ?? edit.after, try RecoveryIntegrity.undoDetails(file) == expected else {
                    throw WorkspaceError.unsafeFile(edit.path)
                }
            }
        }
        #endif
    }

    /// Bind temporary files to the frozen edit slots, including the inverse
    /// writes of a rollback. Older journals never authorize removing a sibling.
    private func preparation(for record: Record) throws -> WorkspacePreparation? {
        guard record.tracksPreparation == true, record.digests != nil else {
            #if os(Windows)
            try workspaceIO { try WorkspacePreparation.requireNoOriginals(in: transactionFolder(record.id)) }
            #endif
            // A pre-digest journal can still restore its originals, but never
            // use an unverified sidecar to authorize removing another file.
            if record.tracksPreparation == true,
               try files.entry(at: transactionFolder(record.id).appendingPathComponent("preparing.json")) != nil {
                throw WorkspaceError.recoveryRequired(journal.path)
            }
            return nil
        }
        var paths: [String: String] = [:]
        for (index, edit) in record.edits.enumerated() {
            if edit.before { paths["before-\(index)"] = edit.path }
            if edit.after { paths["after-\(index)"] = edit.path }
        }
        return try workspaceIO {
            try WorkspacePreparation(directory: transactionFolder(record.id), transaction: record.id, destinations: paths,
                                     digest: { read in
                                         let stream = ContentHash.sha256Stream()
                                         try read(stream.update)
                                         return stream.finalize()
                                     }, onCreate: onCreate)
        }
    }

    private func fileEdits(_ record: Record, _ transaction: URL) -> [WorkspaceDirectory.Edit] {
        record.edits.enumerated().map { index, edit in
            WorkspaceDirectory.Edit(path: edit.path,
                                    before: edit.before ? transaction.appendingPathComponent("before-\(index)") : nil,
                                    after: edit.after ? transaction.appendingPathComponent("after-\(index)") : nil,
                                    checkPermissions: true)
        }
    }

    private func snapshotURL(_ target: Target, before: Bool, _ transaction: URL) -> URL {
        transaction.appendingPathComponent("\(target.rawValue)-\(before ? "before" : "after")")
    }

    private func targetURL(_ target: Target) throws -> URL {
        guard let url = targets[target] else { throw WorkspaceError.unsafeFile(journal.path) }
        return url
    }

    private func snapshotsToRestore(_ record: Record, _ transaction: URL) throws -> [(Target, URL?)] {
        var replacements: [(Target, URL?)] = [], conflicts: [String] = []
        for snapshot in record.snapshots.reversed() {
            let current = try targetURL(snapshot.target)
            let before = snapshot.before ? snapshotURL(snapshot.target, before: true, transaction) : nil
            if try sameSnapshot(current, before) { continue }
            let after = snapshotURL(snapshot.target, before: false, transaction)
            let displaced = transaction.appendingPathComponent("\(snapshot.target.rawValue)-displaced")
            if try sameSnapshot(current, after) || (!copies.exists(current) && sameSnapshot(displaced, before)) {
                replacements.append((snapshot.target, before))
            } else {
                conflicts.append(current.path)
            }
        }
        guard conflicts.isEmpty else { throw WorkspaceError.conflict(conflicts) }
        return replacements
    }

    private func restoreSnapshots(_ snapshots: [(Target, URL?)], in transaction: URL) throws {
        for (target, before) in snapshots { try replaceSnapshot(target, with: before, in: transaction) }
    }

    private func replaceSnapshot(_ target: Target, with source: URL?, in transaction: URL) throws {
        let destination = try targetURL(target)
        let fresh = transaction.appendingPathComponent("install-\(UUID().uuidString)")
        if let source { try copies.copy(source, to: fresh) }
        if copies.exists(destination) {
            let displaced = transaction.appendingPathComponent("\(target.rawValue)-displaced")
            let storage = copies.exists(displaced)
                ? transaction.appendingPathComponent("displaced-\(UUID().uuidString)") : displaced
            try copies.move(destination, to: storage)
        }
        if source != nil { try copies.move(fresh, to: destination) }
    }

    private func sameSnapshot(_ current: URL, _ expected: URL?) throws -> Bool {
        guard let expected else { return !copies.exists(current) }
        guard copies.exists(expected) else { throw WorkspaceError.missing(expected.path) }
        guard copies.exists(current) else { return false }
        return try workspaceIO { try copies.snapshots.sameTree(current, expected) }
    }

    private static func moveToTrash(_ files: [URL], copies: WorkspaceCopies,
                                    trash: (URL) throws -> URL) -> DeskWorkspace.DiscardResult {
        let existing = files.filter { copies.exists($0) }
        var moved: [URL] = []
        for (index, item) in existing.enumerated() {
            do { moved.append(try trash(item)) }
            catch { return .init(trashedSnapshots: moved, remainingSnapshots: Array(existing[index...])) }
        }
        return .init(trashedSnapshots: moved, remainingSnapshots: [])
    }

    private struct Legacy: Codable {
        struct Edit: Codable {
            let path: String
            let before: String
            let after: String
        }
        let destination: String
        let edits: [Edit]
    }

    private var isWriteBack: Bool { journal.lastPathComponent == "write-back.json" }

    private func legacySnapshots() throws -> (before: URL, after: URL) {
        // The old format did not record the work or manifest before swapping private snapshots.
        // Only recover automatically when that older transaction's private state can be verified.
        let directory = journal.deletingLastPathComponent()
        if isWriteBack {
            let before = directory.appendingPathComponent("baseline-previous")
            let after = directory.appendingPathComponent("baseline-next")
            guard copies.exists(after), try sameSnapshot(targetURL(.baseline), before) else {
                throw WorkspaceError.recoveryRequired(journal.path)
            }
            return (before, after)
        }
        guard targets.isEmpty else { throw WorkspaceError.recoveryRequired(journal.path) }
        let before = directory.appendingPathComponent("personal-after")
        let after = directory.appendingPathComponent("work")
        guard copies.exists(before), copies.exists(after) else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        return (before, after)
    }

    private func recoverLegacy(_ legacy: Legacy, trash: (URL) throws -> URL) throws -> DeskWorkspace.DiscardResult {
        let directory = journal.deletingLastPathComponent()
        let (before, after) = try legacySnapshots()
        let edits = try legacy.edits.map { edit in
            try WorkspaceDirectory.pathComponents(edit.path)
            func side(_ path: String, in parent: URL) throws -> URL? {
                guard !path.isEmpty else { return nil }
                let candidate = parent.appendingPathComponent(edit.path)
                let resolvedParent = parent.resolvingSymlinksInPath().path
                guard resolvedParent.hasPrefix(directory.resolvingSymlinksInPath().path + "/"),
                      candidate.path == path, candidate.resolvingSymlinksInPath().path.hasPrefix(resolvedParent + "/") else {
                    throw WorkspaceError.unsafeFile(path)
                }
                return candidate
            }
            return WorkspaceDirectory.Edit(path: edit.path, before: try side(edit.before, in: before), after: try side(edit.after, in: after))
        }
        let destination = try WorkspaceDirectory(folder, copies: copies)
        try destination.recover(destination.recoveryEdits(edits))
        if isWriteBack {
            let cleanup = Record(id: UUID(), destination: legacy.destination, edits: [], snapshots: [],
                                 rolledBack: true, legacyCleanup: true)
            try copies.snapshots.write(JSONEncoder().encode(cleanup), to: journal, atomic: true)
            return Self.moveToTrash([before, after, journal], copies: copies, trash: trash)
        }
        return Self.moveToTrash([journal], copies: copies, trash: trash)
    }
}
