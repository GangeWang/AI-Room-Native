import Foundation

/// The journal names only files in this topic's recovery directory and known private destinations.
final class DeskRecovery {
    enum Target: String, Codable, CaseIterable { case baseline, work, written }

    struct FileEdit: Codable {
        let path: String
        let before: Bool
        let after: Bool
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
        var rolledBack = false
        var legacyCleanup: Bool? = nil
    }

    private let folder: URL
    private let journal: URL
    private let targets: [Target: URL]
    private let fm = FileManager.default

    init(folder: URL, journal: URL, targets: [Target: URL]) {
        self.folder = folder
        self.journal = journal
        self.targets = targets
    }

    func transactionFolder(_ id: UUID) -> URL {
        journal.deletingLastPathComponent().appendingPathComponent("transaction-\(id.uuidString)", isDirectory: true)
    }

    func prepare(_ edits: [WorkspaceDirectory.Edit], preservePermissions: Bool,
                 snapshots: ([WorkspaceDirectory.Edit], URL) throws -> [Target: URL]) throws -> Record {
        let id = UUID()
        let transaction = transactionFolder(id)
        try fm.createDirectory(at: transaction, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let destination = try WorkspaceDirectory(folder)
            let files = try destination.snapshot(edits, inside: transaction, preserveUnchangedPermissions: preservePermissions)
            let planned = try snapshots(files, transaction)
            let changes = try Target.allCases.compactMap { target -> Snapshot? in
                guard let source = planned[target], let destination = targets[target] else { return nil }
                let existing = fm.fileExists(atPath: destination.path)
                if existing { try fm.copyItem(at: destination, to: snapshotURL(target, before: true, transaction)) }
                try fm.copyItem(at: source, to: snapshotURL(target, before: false, transaction))
                return Snapshot(target: target, before: existing)
            }
            let record = Record(id: id, destination: folder.standardizedFileURL.path, edits: files.map {
                FileEdit(path: $0.path, before: $0.before != nil, after: $0.after != nil)
            }, snapshots: changes)
            try WorkspaceDirectory.writeJournal(JSONEncoder().encode(record), to: journal)
            return record
        } catch {
            try? fm.removeItem(at: transaction)
            throw error
        }
    }

    func apply(_ record: Record) throws {
        let transaction = transactionFolder(record.id)
        defer { if !fm.fileExists(atPath: journal.path) { try? fm.removeItem(at: transaction) } }
        let destination = try WorkspaceDirectory(folder)
        try destination.applyJournaled(fileEdits(record, transaction), journal: journal) {
            do {
                for snapshot in record.snapshots {
                    let target = try targetURL(snapshot.target)
                    let before = snapshot.before ? snapshotURL(snapshot.target, before: true, transaction) : nil
                    guard try sameSnapshot(target, before) else { throw WorkspaceError.conflict([target.path]) }
                }
                for snapshot in record.snapshots {
                    try replaceSnapshot(snapshot.target, with: snapshotURL(snapshot.target, before: false, transaction), in: transaction)
                }
            } catch {
                if case WorkspaceError.conflict = error { throw error }
                do { try restoreSnapshots(snapshotsToRestore(record, transaction), in: transaction) }
                catch { throw WorkspaceError.recoveryRequired(journal.path) }
                throw error
            }
        }
        do { try fm.removeItem(at: journal) }
        catch { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    func recover(trash: (URL) throws -> URL) throws -> DeskWorkspace.DiscardResult {
        let values = try journal.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw WorkspaceError.unsafeFile(journal.path) }
        let data = try Data(contentsOf: journal)
        guard var record = try? JSONDecoder().decode(Record.self, from: data) else {
            return try recoverLegacy(data, trash: trash)
        }
        guard record.destination == folder.standardizedFileURL.path,
              Set(record.edits.map(\.path)).count == record.edits.count,
              Set(record.snapshots.map(\.target)).count == record.snapshots.count else {
            throw WorkspaceError.unsafeFile(journal.path)
        }
        let transaction = transactionFolder(record.id)
        if !record.rolledBack {
            let values = try transaction.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw WorkspaceError.unsafeFile(transaction.path) }
            let destination = try WorkspaceDirectory(folder)
            let edits = try destination.recoveryEdits(fileEdits(record, transaction))
            let snapshots = try snapshotsToRestore(record, transaction)
            try destination.recover(edits)
            try restoreSnapshots(snapshots, in: transaction)
            record.rolledBack = true
            try JSONEncoder().encode(record).write(to: journal, options: .atomic)
        }
        if record.legacyCleanup == true {
            let directory = journal.deletingLastPathComponent()
            return moveToTrash([directory.appendingPathComponent("baseline-previous"),
                                directory.appendingPathComponent("baseline-next"), journal], trash: trash)
        }
        return moveToTrash([transaction, journal], trash: trash)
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
            if try sameSnapshot(current, after) || (!fm.fileExists(atPath: current.path) && sameSnapshot(displaced, before)) {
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
        if let source { try fm.copyItem(at: source, to: fresh) }
        if fm.fileExists(atPath: destination.path) {
            let displaced = transaction.appendingPathComponent("\(target.rawValue)-displaced")
            let storage = fm.fileExists(atPath: displaced.path)
                ? transaction.appendingPathComponent("displaced-\(UUID().uuidString)") : displaced
            try fm.moveItem(at: destination, to: storage)
        }
        if source != nil { try fm.moveItem(at: fresh, to: destination) }
    }

    private func sameSnapshot(_ current: URL, _ expected: URL?) throws -> Bool {
        guard let expected else { return !fm.fileExists(atPath: current.path) }
        guard fm.fileExists(atPath: expected.path) else { throw WorkspaceError.missing(expected.path) }
        guard fm.fileExists(atPath: current.path) else { return false }
        return try sameTree(current, expected)
    }

    private func sameTree(_ a: URL, _ b: URL) throws -> Bool {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]
        let left = try a.resourceValues(forKeys: keys), right = try b.resourceValues(forKeys: keys)
        if left.isSymbolicLink == true || right.isSymbolicLink == true {
            guard left.isSymbolicLink == true, right.isSymbolicLink == true else { return false }
            return try fm.destinationOfSymbolicLink(atPath: a.path) == fm.destinationOfSymbolicLink(atPath: b.path)
        }
        if left.isRegularFile == true && right.isRegularFile == true {
            return try WorkspaceDirectory.equal(a, b, checkPermissions: true)
        }
        guard left.isDirectory == true, right.isDirectory == true else { return false }
        let names = try fm.contentsOfDirectory(atPath: a.path).sorted()
        guard try names == fm.contentsOfDirectory(atPath: b.path).sorted() else { return false }
        return try names.allSatisfy { try sameTree(a.appendingPathComponent($0), b.appendingPathComponent($0)) }
    }

    private func moveToTrash(_ files: [URL], trash: (URL) throws -> URL) -> DeskWorkspace.DiscardResult {
        var moved: [URL] = []
        for (index, item) in files.enumerated() where fm.fileExists(atPath: item.path) {
            do { moved.append(try trash(item)) }
            catch { return .init(trashedSnapshots: moved, remainingSnapshots: Array(files[index...])) }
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

    private func recoverLegacy(_ data: Data, trash: (URL) throws -> URL) throws -> DeskWorkspace.DiscardResult {
        // The old format did not record the work or manifest before swapping private snapshots.
        // Only recover automatically when that older transaction's private state can be verified.
        let directory = journal.deletingLastPathComponent()
        guard let legacy = try? JSONDecoder().decode(Legacy.self, from: data),
              legacy.destination == folder.standardizedFileURL.path else { throw WorkspaceError.recoveryRequired(journal.path) }
        let before: URL, after: URL
        if journal.lastPathComponent == "write-back.json" {
            before = directory.appendingPathComponent("baseline-previous")
            after = directory.appendingPathComponent("baseline-next")
            guard try sameSnapshot(targetURL(.baseline), before) else { throw WorkspaceError.recoveryRequired(journal.path) }
        } else {
            guard targets.isEmpty else { throw WorkspaceError.recoveryRequired(journal.path) }
            before = directory.appendingPathComponent("personal-after")
            after = directory.appendingPathComponent("work")
        }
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
        let destination = try WorkspaceDirectory(folder)
        try destination.recover(destination.recoveryEdits(edits))
        if journal.lastPathComponent == "write-back.json" {
            let cleanup = Record(id: UUID(), destination: legacy.destination, edits: [], snapshots: [],
                                 rolledBack: true, legacyCleanup: true)
            try JSONEncoder().encode(cleanup).write(to: journal, options: .atomic)
            return moveToTrash([before, after, journal], trash: trash)
        }
        return moveToTrash([journal], trash: trash)
    }
}
