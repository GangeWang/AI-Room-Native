import AIROOMFiles
import Foundation

/// Only an interrupted task's own contribution may be undone in the private round.
/// Resolve files from the two trusted copies, never from the journal's strings.
struct InterruptedTaskMerge {
    /// Publication boundaries where a competing recovery can replace either file.
    enum Checkpoint { case combined, staged, published, verified }

    private struct Record: Codable {
        struct Change: Codable {
            let path, before, after: String
        }
        let destination: String
        let edits: [Change]

        func indexed(at marker: URL) throws -> [Data: Change] {
            var recorded = [Data: Change]()
            for change in edits {
                let path = Data(change.path.utf8)
                guard recorded.updateValue(change, forKey: path) == nil else {
                    throw WorkspaceError.recoveryRequired(marker.path)
                }
            }
            return recorded
        }

        /// A second crash can leave a subset of the first attempt. Replaying the
        /// union after a crash between publication and unlink must be harmless.
        func combining(_ other: Record, at marker: URL) throws -> Record {
            let first = try indexed(at: marker)
            _ = try other.indexed(at: marker)
            var combined = edits
            for change in other.edits {
                if let earlier = first[Data(change.path.utf8)] {
                    guard earlier.before.utf8.elementsEqual(change.before.utf8),
                          earlier.after.utf8.elementsEqual(change.after.utf8) else {
                        throw WorkspaceError.recoveryRequired(marker.path)
                    }
                } else {
                    combined.append(change)
                }
            }
            return Record(destination: destination, edits: combined)
        }
    }

    private struct Journal {
        let url: URL
        let revision: DeskRecovery.JournalRevision
        let record: Record?

        init(_ url: URL, destination: URL) throws {
            let snapshot = try DeskRecovery.journalSnapshot(url)
            self.url = url
            revision = snapshot.revision
            // Forward progress uses the current copies. A truncated log, a legacy
            // {} or a log from another location cannot authorize a reverse edit.
            // A retired marker grants no edits, so it survives moving the copies.
            let decoded = try? JSONDecoder().decode(Record.self, from: snapshot.data)
            record = decoded.flatMap { log in
                log.edits.isEmpty || log.destination.utf8.elementsEqual(destination.path.utf8) ? log : nil
            }
        }

        func check() throws {
            guard try DeskRecovery.journalSnapshot(url).revision == revision else {
                throw WorkspaceError.recoveryRequired(url.path)
            }
        }

        /// Keep the old marker until the new one has been written in full.
        func replacing(with next: Record, observe: (Checkpoint) throws -> Void = { _ in }) throws -> DeskRecovery.JournalRevision {
            let file = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            let data = try JSONEncoder().encode(next)
            try WorkspaceDirectory.writeJournal(data, to: file)
            let staged: DeskRecovery.JournalRevision
            do {
                staged = try DeskRecovery.journalSnapshot(file).revision
                try observe(.staged)
                try check()
                try FilePublication.publish(file, to: url)
            } catch {
                try? TransactionFiles().unlinkIfPresent(file)
                throw error
            }
            try observe(.published)
            let saved = try DeskRecovery.journalSnapshot(url)
            guard saved.revision == staged, saved.data == data else { throw WorkspaceError.recoveryRequired(url.path) }
            return saved.revision
        }
    }

    // Keep both pieces of incompatible evidence outside work and baseline.
    // The first preserved file also prevents a later retry from using just one
    // record to authorize undo. A successful merge discards the whole stage.
    private static let preserved = "unmerged.json"

    private static func reconcile(_ older: Journal, _ newer: Journal, copies: WorkspaceCopies,
                                  observe: (Checkpoint) throws -> Void) throws {
        let marker = older.url, journal = newer.url
        let files = TransactionFiles()
        guard older.record?.edits.isEmpty != true, newer.record?.edits.isEmpty != true else {
            throw WorkspaceError.recoveryRequired(marker.path)
        }
        // Combining inspects decoded values only. Never absorb filesystem or
        // publication errors as evidence of an incompatible log.
        if let first = older.record, let second = newer.record,
           let union = try? first.combining(second, at: marker) {
            try observe(.combined)
            try newer.check()
            let published = try older.replacing(with: union, observe: observe)
            try observe(.verified)
            guard try DeskRecovery.journalSnapshot(marker).revision == published else {
                throw WorkspaceError.recoveryRequired(marker.path)
            }
            try newer.check()
            try files.unlinkIfPresent(journal)
        } else {
            let stage = marker.deletingLastPathComponent()
            let saved = stage.appendingPathComponent(preserved)
            let unused = try files.entry(at: saved) == nil ? saved : stage.appendingPathComponent(UUID().uuidString)
            try older.check()
            try newer.check()
            try copies.move(journal, to: unused)
        }
    }

    /// The normal writer never journals an empty edit list. An empty marker
    /// means the over-budget task has already been withdrawn. Do not reinstall
    /// its stale copy even if another task has since made room for it.
    static func prepareRetry(in stage: URL, destination: URL, copies: WorkspaceCopies,
                             observe: (Checkpoint) throws -> Void = { _ in }) throws {
        let marker = stage.appendingPathComponent("interrupted.json")
        let journal = stage.appendingPathComponent("write-back.json")
        let files = TransactionFiles()
        if try files.entry(at: journal) != nil {
            let newer = try Journal(journal, destination: destination)
            if try files.entry(at: marker) == nil {
                try copies.move(journal, to: marker)
            } else {
                let older = try Journal(marker, destination: destination)
                try reconcile(older, newer, copies: copies, observe: observe)
            }
        }
        let pending = try Journal(marker, destination: destination)
        if pending.record?.edits.isEmpty == true { throw WorkspaceError.exceedsLimit(destination.path) }
    }

    private let task: UUID
    private let marker: URL
    private let revision: DeskRecovery.JournalRevision

    static func unwind(task: UUID, marker: URL, destination: URL,
                       changes: () throws -> (WorkspaceDirectory, [WorkspaceDirectory.Edit])) throws -> Self {
        let journal = try Journal(marker, destination: destination)
        if journal.record?.edits.isEmpty == true {
            return Self(task: task, marker: marker, revision: journal.revision)
        }
        let (target, edits) = try changes()
        let undo = try target.recoveryEdits(edits)
        let stage = marker.deletingLastPathComponent()
        if !undo.isEmpty, try TransactionFiles().entry(at: stage.appendingPathComponent(preserved)) != nil {
            throw WorkspaceError.recoveryRequired(marker.path)
        }
        let recorded = try undo.isEmpty ? [:] : journal.record?.indexed(at: marker) ?? [:]
        // Directory enumeration may give /private/var where the stage used /var.
        // Compare only the two spellings supplied by the app, never resolve a logged path.
        func matches(_ value: String, _ file: URL?, in copy: String, path: String) -> Bool {
            guard let file else { return value.isEmpty }
            let expected = stage.appendingPathComponent(copy).appendingPathComponent(path)
            return value.utf8.elementsEqual(file.path.utf8) || value.utf8.elementsEqual(expected.path.utf8)
        }
        // Each reverse edit exchanges the original before and after.
        for edit in undo {
            guard let entry = recorded[Data(edit.path.utf8)],
                  matches(entry.before, edit.after, in: "baseline", path: edit.path),
                  matches(entry.after, edit.before, in: "work", path: edit.path) else {
                throw WorkspaceError.recoveryRequired(marker.path)
            }
        }
        try journal.check()
        try target.recover(undo)
        // Retire the authorization even if the first write never reached disk.
        // A sibling may now independently make an identical change.
        let retired = try journal.replacing(with: Record(destination: destination.path, edits: []))
        return Self(task: task, marker: marker, revision: retired)
    }

    /// The archive must remember the copy and the delivered prefix first.
    func finish(in tasks: WorkspaceStaging) throws {
        try tasks.requireNoWriteBack(task)
        guard try tasks.checkedDirectory(task).appendingPathComponent("interrupted.json") == marker,
              try DeskRecovery.journalSnapshot(marker).revision == revision else {
            throw WorkspaceError.recoveryRequired(marker.path)
        }
        try TransactionFiles().unlinkIfPresent(marker)
    }
}
