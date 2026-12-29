import AIROOMFiles
import Foundation

/// What the desk wrote in this round, possibly over several Apply commands.
/// An original belongs to the first edit, a current version to the last.
/// An owner removing our edit does not give up their pre-round original.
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
        let downloads = written.appendingPathComponent(Self.downloads)
        if modern, try TransactionFiles().entry(at: downloads) != nil {
            let data = try WorkspaceDirectory.readRegularFile(downloads).data
            let receipts = try JSONDecoder().decode([String: Data].self, from: data)
            let additions = added
            for (path, receipt) in receipts {
                guard additions.contains(path), let installed = current[path] else {
                    throw WorkspaceError.recoveryRequired(written.path)
                }
                addedDownloads[path] = .init(receipt: receipt, installed: installed)
            }
        }
        #endif
    }

    var added: Set<String> { paths.subtracting(originals.keys) }

    #if os(Windows)
    /// Only marks installed with an addition can be removed with it.
    /// Previous formats recorded no such marks. Never infer ownership from
    /// a later edit, which might carry a stream added by the owner.
    private(set) var addedDownloads: [String: RecoveryIntegrity.AddedDownload] = [:]
    private static let downloads = "added-downloads.json"
    #endif

    func updating(_ edits: [WorkspaceDirectory.Edit], in folder: URL, absent: Set<String>, kept: Set<String>) throws -> URL {
        let written = folder.appendingPathComponent("written-next", isDirectory: true)
        let first = written.appendingPathComponent("originals", isDirectory: true)
        let last = written.appendingPathComponent("current", isDirectory: true)
        for directory in [first, last] { try copies.create(directory) }
        let updates = Dictionary(uniqueKeysWithValues: edits.map { ($0.path, $0) })
        // Relinquish additions the owner removed or chose to keep. Do not
        // acquire untouched paths, or forget the first version of an edit.
        let relinquished = added.intersection(absent.union(kept))
        let next = paths.subtracting(relinquished).union(updates.keys).sorted()
        #if os(Windows)
        var details: [String: Data] = [:]
        var downloads: [String: Data] = [:]
        #endif
        for path in next {
            let edit = updates[path]
            let original = paths.contains(path) ? originals[path] : edit?.before
            let latest = edit != nil || absent.contains(path) ? edit?.after : current[path]
            if let original {
                #if os(Windows)
                // A download mark can arrive between an edit and a later deletion.
                let metadata = latest == nil ? edit?.before ?? original : original
                details[path] = try RecoveryIntegrity.undoDetails(metadata)
                try copy(original, into: first, path: path, details: metadata)
                #else
                try copy(original, into: first, path: path)
                #endif
            }
            if let latest {
                #if os(Windows)
                // A later edit only supplies new bytes. Keep the installed
                // mark and flags with those bytes for a future unblock check.
                let prior = edit?.before == nil ? nil : addedDownloads[path]?.installed
                try copy(latest, into: last, path: path, details: prior)
                if original == nil {
                    if let edit, edit.before == nil {
                        downloads[path] = try RecoveryIntegrity.addedDownload(latest)
                    } else {
                        downloads[path] = addedDownloads[path]?.receipt
                    }
                }
                #else
                try copy(latest, into: last, path: path)
                #endif
            }
        }
        #if os(Windows)
        if !downloads.isEmpty {
            try copies.snapshots.write(JSONEncoder().encode(downloads), to: written.appendingPathComponent(Self.downloads), atomic: false)
        }
        try copies.snapshots.write(JSONEncoder().encode(details), to: written.appendingPathComponent("undo-details.json"), atomic: false)
        #endif
        try copies.snapshots.write(JSONEncoder().encode(next), to: written.appendingPathComponent("paths.json"), atomic: false)
        return written
    }

    private func copy(_ source: URL, into directory: URL, path: String, details: URL? = nil) throws {
        let file = directory.appendingPathComponent(path)
        try copies.create(file.deletingLastPathComponent())
        #if os(Windows)
        if let details, details != source {
            try workspaceIO { try WorkspaceRoot.saveUndoVersion(source, details: details, to: file) }
            return
        }
        #endif
        try copies.copy(source, to: file)
    }
}
