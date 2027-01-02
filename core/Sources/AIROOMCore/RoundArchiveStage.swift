import AIROOMFiles
import Foundation

/// A name shared with another file is not a private archive entry.
/// Use the same check when measuring, reopening and completing a backup.
enum RoundArchiveFiles {
    static func singleFileSize(_ file: URL) throws -> Int64 {
        #if os(Windows)
        let stamp = try WindowsRecycleFiles.identity(of: file)
        guard !stamp.directory, let bytes = WindowsRecycleFiles.size(file, matching: stamp) else {
            throw WorkspaceError.invalidPhase
        }
        #else
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.int64Value == 1,
              let bytes = (attributes[.size] as? NSNumber)?.int64Value else { throw WorkspaceError.invalidPhase }
        #endif
        return bytes
    }
}

/// Reserve the completion bytes *before* copying a draft. The unpublished
/// marker is tied to the directory, its name and the exact owner/index.
/// Only the live inventory chooses which files may be added on restart.
struct RoundArchiveStage {
    typealias Edit = WorkspaceDirectory.Edit
    let folder: URL
    let directory: TransactionFiles.Entry
    let index: DeskRecovery.JournalRevision
    let captured: Set<String>
    private let marker: URL
    let completed: Bool
    private let stamp: TransactionFiles.Entry
    private let evidence: Data

    private static func pending(_ folder: URL, directory: TransactionFiles.Entry,
                                index: DeskRecovery.JournalRevision) -> URL {
        let id = "\(directory.volume)-\(directory.upperNumber)-\(directory.number)-\(folder.lastPathComponent)"
        let name = ContentHash.sha256Hex(Data(id.utf8) + index.digest)
        return folder.appendingPathComponent("pending-" + name)
    }

    static func open(at location: URL, mapping: Data, edits: [Edit],
                     conflicts: ProjectConflictVersions?, copies: WorkspaceCopies) throws -> Self {
        let files = TransactionFiles()
        let parent = location.deletingLastPathComponent()
        let evidence = try RoundFileArchive.fingerprint(edits + (conflicts?.proposals(for: edits) ?? []), copies: copies)
        var candidate: Self?
        for child in try files.children(of: parent) where UUID(uuidString: child.lastPathComponent) != nil {
            let folder = parent.appendingPathComponent(child.lastPathComponent, isDirectory: true)
            let index = folder.appendingPathComponent("files.json")
            guard let directory = try? files.entry(at: folder), directory.kind == .directory,
                  (try? RoundArchiveFiles.singleFileSize(index)) == Int64(mapping.count),
                  let saved = try? DeskRecovery.journalSnapshot(index), saved.data == mapping else { continue }
            let complete = folder.appendingPathComponent("complete")
            let published: Bool
            do { published = try files.entry(at: complete) != nil }
            catch { continue }
            let marker = published ? complete : pending(folder, directory: directory, index: saved.revision)
            guard let stamp = try? files.entry(at: marker), stamp.kind == .regular,
                  (try? RoundArchiveFiles.singleFileSize(marker)) == Int64(evidence.count),
                  (try? DeskRecovery.journalSnapshot(marker).data) == evidence,
                  let names = try? verifiedFiles(in: folder, marker: marker, edits: edits,
                                                 conflicts: conflicts, completed: published) else { continue }
            let stage = Self(folder: folder, directory: directory, index: saved.revision, captured: names,
                             marker: marker, completed: published, stamp: stamp, evidence: evidence)
            // Prefer a fully verified, already published archive. Never
            // fill gaps in one, even if another stage has the same owner.
            if published {
                try stage.check()
                return stage
            }
            candidate = stage
        }
        if let candidate {
            try candidate.check()
            return candidate
        }
        try files.createPrivateDirectory(location)
        guard let directory = try files.entry(at: location), directory.kind == .directory
        else { throw WorkspaceError.invalidPhase }
        let index = location.appendingPathComponent("files.json")
        try files.writeNew(mapping, to: index)
        let saved = try DeskRecovery.journalSnapshot(index)
        guard saved.data == mapping else { throw WorkspaceError.invalidPhase }
        let marker = pending(location, directory: directory, index: saved.revision)
        try files.writeNew(evidence, to: marker)
        guard let stamp = try files.entry(at: marker), stamp.kind == .regular else { throw WorkspaceError.invalidPhase }
        return Self(folder: location, directory: directory, index: saved.revision, captured: [],
                    marker: marker, completed: false, stamp: stamp, evidence: evidence)
    }

    private static func verifiedFiles(in folder: URL, marker: URL, edits: [Edit],
                                      conflicts: ProjectConflictVersions?, completed: Bool) throws -> Set<String> {
        var expected = [String: URL]()
        for (i, edit) in edits.enumerated() {
            expected["before-\(i)"] = edit.before
            expected["after-\(i)"] = edit.after
            expected["proposed-\(i)"] = conflicts?.alternatives[Data(edit.path.utf8)]?.before
        }
        let files = TransactionFiles()
        var names = Set<String>()
        for child in try files.children(of: folder) {
            let name = child.lastPathComponent
            if name == marker.lastPathComponent || name == "files.json" { continue }
            guard let original = expected[name], try RoundArchiveFiles.singleFileSize(child) >= 0,
                  try WorkspaceDirectory.equal(child, original, checkPermissions: true)
            else { throw WorkspaceError.invalidPhase }
            #if os(Windows)
            guard try RecoveryIntegrity.undoDetails(child) == RecoveryIntegrity.undoDetails(original)
            else { throw WorkspaceError.invalidPhase }
            #endif
            names.insert(name)
        }
        guard !completed || names.count == expected.count else { throw WorkspaceError.invalidPhase }
        return names
    }

    private func check() throws {
        let files = TransactionFiles()
        guard try files.entry(at: folder) == directory,
              try files.entry(at: marker) == stamp,
              try RoundArchiveFiles.singleFileSize(marker) == Int64(evidence.count),
              try RoundArchiveFiles.singleFileSize(folder.appendingPathComponent("files.json")) >= 0,
              try DeskRecovery.journalSnapshot(folder.appendingPathComponent("files.json")).revision == index,
              try DeskRecovery.journalSnapshot(marker).data == evidence
        else { throw WorkspaceError.invalidPhase }
        if !completed, try files.entry(at: folder.appendingPathComponent("complete")) != nil {
            throw WorkspaceError.invalidPhase
        }
    }

    /// Creation is exclusive. A failure must propagate, never fall through to
    /// another UUID. A crash between links leaves both names intact.
    /// Files with multiple names are never trusted for a later decision.
    func publish(_ copied: Data) throws {
        guard evidence == copied else { throw WorkspaceError.invalidPhase }
        try check()
        guard !completed else { return }
        let files = TransactionFiles()
        let ready = folder.appendingPathComponent("complete")
        try files.linkExclusive(from: marker, to: ready)
        try files.unlinkDuplicate(marker, keeping: ready, matching: stamp)
    }
}
