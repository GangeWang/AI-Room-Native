import AIROOMFiles
import Foundation

/// Only an interrupted task's own contribution may be undone in the private round.
/// Resolve files from the two trusted copies, never from the journal's strings.
struct InterruptedTaskMerge {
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
            guard !edits.isEmpty, !other.edits.isEmpty else { throw WorkspaceError.recoveryRequired(marker.path) }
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
            // A legacy {} can be retried, but cannot authorize a reverse edit.
            if let log = try? JSONDecoder().decode(Record.self, from: snapshot.data),
               log.destination.utf8.elementsEqual(destination.path.utf8) {
                record = log
            } else if (try? JSONDecoder().decode([String: String].self, from: snapshot.data))?.isEmpty == true {
                record = nil
            } else {
                throw WorkspaceError.recoveryRequired(url.path)
            }
        }

        func check() throws {
            guard try DeskRecovery.journalSnapshot(url).revision == revision else {
                throw WorkspaceError.recoveryRequired(url.path)
            }
        }

        /// Keep the old marker until the new one has been written in full.
        func replacing(with next: Record) throws -> DeskRecovery.JournalRevision {
            let file = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            let data = try JSONEncoder().encode(next)
            try WorkspaceDirectory.writeJournal(data, to: file)
            do {
                try check()
                try FilePublication.publish(file, to: url)
            } catch {
                try? TransactionFiles().unlinkIfPresent(file)
                throw error
            }
            let saved = try DeskRecovery.journalSnapshot(url)
            guard saved.data == data else { throw WorkspaceError.recoveryRequired(url.path) }
            return saved.revision
        }
    }

    /// The normal writer never journals an empty edit list. An empty marker
    /// means the over-budget task has already been withdrawn. Do not reinstall
    /// its stale copy even if another task has since made room for it.
    static func prepareRetry(in stage: URL, destination: URL, copies: WorkspaceCopies) throws {
        let marker = stage.appendingPathComponent("interrupted.json")
        let journal = stage.appendingPathComponent("write-back.json")
        let files = TransactionFiles()
        if try files.entry(at: journal) != nil {
            let newer = try Journal(journal, destination: destination)
            if try files.entry(at: marker) == nil {
                try copies.move(journal, to: marker)
            } else {
                let older = try Journal(marker, destination: destination)
                guard let first = older.record, let second = newer.record else {
                    throw WorkspaceError.recoveryRequired(marker.path)
                }
                let union = try first.combining(second, at: marker)
                try newer.check()
                _ = try older.replacing(with: union)
                try newer.check()
                try files.unlinkIfPresent(journal)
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
        let recorded = try journal.record?.indexed(at: marker) ?? [:]
        // Directory enumeration may give /private/var where the stage used /var.
        // Compare only the two spellings supplied by the app, never resolve a logged path.
        let stage = marker.deletingLastPathComponent()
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
