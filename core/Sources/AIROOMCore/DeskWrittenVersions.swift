import AIROOMFiles
import Foundation

/// What the desk wrote in this round, possibly over several Apply commands.
/// An original belongs to the first edit, a current version to the last.
/// Paths already removed by the owner must never be recreated by Undo.
struct DeskWrittenVersions {
    let paths: Set<String>
    let originals, current: [String: URL]
    let hasExactPermissions: Bool
    private let copies: WorkspaceCopies

    init(round: URL, baseline: URL, copies: WorkspaceCopies) throws {
        self.copies = copies
        let written = round.appendingPathComponent("written", isDirectory: true)
        let modern = copies.exists(written)
        let manifest = modern ? written.appendingPathComponent("paths.json") : round.appendingPathComponent("written-paths.json")
        hasExactPermissions = modern
        guard copies.exists(manifest) else {
            if modern { throw WorkspaceError.recoveryRequired(written.path) }
            paths = []
            originals = [:]
            current = [:]
            return
        }
        let list = try JSONDecoder().decode([String].self, from: copies.read(manifest))
        for path in list { try WorkspaceDirectory.pathComponents(path) }
        paths = Set(list)
        let first = modern ? written.appendingPathComponent("originals") : round.appendingPathComponent("baseline")
        let last = modern ? written.appendingPathComponent("current") : baseline
        originals = try workspaceIO { try copies.snapshots.files(in: first) }
        current = try workspaceIO { try copies.snapshots.files(in: last) }
        #if os(Windows)
        if modern { try RecoveryIntegrity.checkUndoVersions(written, files: originals) }
        #endif
    }

    var added: Set<String> { paths.subtracting(originals.keys) }

    func updating(_ edits: [WorkspaceDirectory.Edit], in folder: URL, forgetting ownerPaths: Set<String>) throws -> URL {
        let written = folder.appendingPathComponent("written-next", isDirectory: true)
        let first = written.appendingPathComponent("originals", isDirectory: true)
        let last = written.appendingPathComponent("current", isDirectory: true)
        for directory in [first, last] { try copies.create(directory) }
        let updates = Dictionary(uniqueKeysWithValues: edits.map { ($0.path, $0) })
        let next = paths.subtracting(ownerPaths).union(updates.keys).sorted()
        #if os(Windows)
        var details: [String: Data] = [:]
        #endif
        for path in next {
            let edit = updates[path]
            let original = paths.contains(path) ? originals[path] : edit?.before
            let latest = edit != nil ? edit?.after : current[path]
            if let original {
                #if os(Windows)
                // A download mark can arrive between an edit and a later deletion.
                let metadata = latest == nil ? edit?.before ?? original : original
                details[path] = try RecoveryIntegrity.undoDetails(metadata)
                if metadata != original {
                    let file = first.appendingPathComponent(path)
                    try copies.create(file.deletingLastPathComponent())
                    try workspaceIO { try WorkspaceRoot.saveUndoVersion(original, details: metadata, to: file) }
                } else {
                    try copy(original, into: first, path: path)
                }
                #else
                try copy(original, into: first, path: path)
                #endif
            }
            if let latest { try copy(latest, into: last, path: path) }
        }
        #if os(Windows)
        try copies.snapshots.write(JSONEncoder().encode(details), to: written.appendingPathComponent("undo-details.json"), atomic: false)
        #endif
        try copies.snapshots.write(JSONEncoder().encode(next), to: written.appendingPathComponent("paths.json"), atomic: false)
        return written
    }

    private func copy(_ source: URL, into directory: URL, path: String) throws {
        let file = directory.appendingPathComponent(path)
        try copies.create(file.deletingLastPathComponent())
        try copies.copy(source, to: file)
    }
}
