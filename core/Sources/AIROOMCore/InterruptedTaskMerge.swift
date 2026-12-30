import AIROOMFiles
import Foundation

/// Only an interrupted task's own contribution may be undone in the private round.
/// Resolve files from the two trusted copies, never from the journal's strings.
struct InterruptedTaskMerge {
    private struct Record: Decodable {
        struct Change: Decodable {
            let path, before, after: String
        }
        let destination: String
        let edits: [Change]
    }

    private let task: UUID
    private let marker: URL
    private let revision: DeskRecovery.JournalRevision

    static func unwind(task: UUID, marker: URL, destination: URL, target: WorkspaceDirectory,
                       edits: [WorkspaceDirectory.Edit]) throws -> Self {
        let snapshot = try DeskRecovery.journalSnapshot(marker)
        let pending = Self(task: task, marker: marker, revision: snapshot.revision)
        let undo = try target.recoveryEdits(edits)
        // Older markers can lack details. They authorize no rollback.
        guard !undo.isEmpty else { return pending }
        guard let log = try? JSONDecoder().decode(Record.self, from: snapshot.data),
              log.destination.utf8.elementsEqual(destination.path.utf8) else {
            throw WorkspaceError.recoveryRequired(marker.path)
        }
        var recorded = [Data: Record.Change]()
        for change in log.edits {
            let path = Data(change.path.utf8)
            guard recorded.updateValue(change, forKey: path) == nil else {
                throw WorkspaceError.recoveryRequired(marker.path)
            }
        }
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
        try target.recover(undo)
        return pending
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
