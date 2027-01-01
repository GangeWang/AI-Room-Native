import AIROOMFiles
import Foundation

/// A retained, owner-readable backup outside tasks and rounds. The index
/// describes the files; it is never used to select a destination for writes.
struct RoundFileArchive {
    private typealias Edit = WorkspaceDirectory.Edit
    private struct Index: Encodable {
        struct Row: Encodable {
            let path: String
            let saved: String?
            let replacement: String?
        }
        let project: UUID, round: UUID, task: UUID?
        let files: [Row]
    }

    private let copies: WorkspaceCopies
    let folder: URL
    private let directory: TransactionFiles.Entry
    private let index: DeskRecovery.JournalRevision
    private let edits: [Edit]
    private let evidence: Data

    static func fingerprint(_ edits: [WorkspaceDirectory.Edit], copies: WorkspaceCopies) throws -> Data {
        let stream = ContentHash.sha256Stream()
        let integrity = RecoveryIntegrity(snapshots: copies.snapshots)
        for edit in edits {
            stream.update(ContentHash.sha256(Data(edit.path.utf8)))
            for file in [edit.before, edit.after] {
                guard let file else { stream.update(Data([0])); continue }
                guard try copies.kind(of: file) == .regular else { throw WorkspaceError.unsafeFile(edit.path) }
                stream.update(Data([1]))
                stream.update(try integrity.digest(file))
                #if os(Windows)
                stream.update(try RecoveryIntegrity.undoDetails(file))
                #endif
            }
        }
        return stream.finalize()
    }

    private static func mapping(project: UUID, round: UUID, task: UUID?, edits: [Edit]) throws -> Data {
        let contents = Index(project: project, round: round, task: task, files: edits.enumerated().map { i, edit in
            .init(path: edit.path, saved: edit.before == nil ? nil : "before-\(i)",
                  replacement: edit.after == nil ? nil : "after-\(i)")
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(contents)
    }

    /// A rejected checkpoint can leave a complete copy even across relaunch.
    /// A match is a hint only. Rebuild every path from the live inventory
    /// and require the same protection as a newly written archive.
    static func retainedTask(in parent: URL, project: UUID, round: UUID, task: UUID,
                             edits: [WorkspaceDirectory.Edit], copies: WorkspaceCopies) throws -> RoundFileArchive? {
        let entries = TransactionFiles()
        guard try entries.entry(at: parent) != nil else { return nil }
        try copies.requireDirectory(parent)
        let expected = try mapping(project: project, round: round, task: task, edits: edits)
        var evidence: Data?
        for folder in try entries.children(of: parent) where UUID(uuidString: folder.lastPathComponent) != nil {
            let file = folder.appendingPathComponent("files.json")
            guard let opened = try? entries.entry(at: folder), opened.kind == .directory,
                  (try? entries.entry(at: file)?.kind) == .regular, (try? copies.size(of: file)) == expected.count,
                  let index = try? DeskRecovery.journalSnapshot(file), index.data == expected else { continue }
            if evidence == nil { evidence = try fingerprint(edits, copies: copies) }
            guard let evidence else { continue }
            let frozen = edits.enumerated().map { i, edit in
                Edit(path: edit.path,
                     before: edit.before == nil ? nil : folder.appendingPathComponent("before-\(i)"),
                     after: edit.after == nil ? nil : folder.appendingPathComponent("after-\(i)"),
                     checkPermissions: true)
            }
            let marker = folder.appendingPathComponent("complete")
            guard (try? entries.entry(at: marker)?.kind) == .regular, (try? copies.size(of: marker)) == evidence.count,
                  (try? DeskRecovery.journalSnapshot(marker).data) == evidence,
                  (try? fingerprint(frozen, copies: copies)) == evidence else { continue }
            return RoundFileArchive(folder: folder, directory: opened, index: index.revision,
                                    edits: frozen, evidence: evidence, copies: copies)
        }
        return nil
    }

    private init(folder: URL, directory: TransactionFiles.Entry, index: DeskRecovery.JournalRevision,
                 edits: [Edit], evidence: Data, copies: WorkspaceCopies) {
        self.folder = folder
        self.directory = directory
        self.index = index
        self.edits = edits
        self.evidence = evidence
        self.copies = copies
    }

    init(location: URL, project: UUID, round: UUID, task: UUID?, work: URL,
         edits: [WorkspaceDirectory.Edit], copies: WorkspaceCopies, preserveReplacementMetadata: Bool = false) throws {
        let entries = TransactionFiles()
        let parent = location.deletingLastPathComponent()
        if try entries.entry(at: parent) == nil { try entries.createPrivateDirectory(parent) }
        try copies.requireDirectory(parent)
        try entries.createPrivateDirectory(location)
        guard let opened = try entries.entry(at: location), opened.kind == .directory else { throw WorkspaceError.invalidPhase }
        let target = try WorkspaceDirectory(work, copies: copies)
        // Write the mapping first. Even if the process stops part-way
        // through copying, every completed file can be identified.
        let file = location.appendingPathComponent("files.json")
        let bytes = try Self.mapping(project: project, round: round, task: task, edits: edits)
        try entries.writeNew(bytes, to: file)
        let saved = try DeskRecovery.journalSnapshot(file)
        guard saved.data == bytes else { throw WorkspaceError.invalidPhase }
        let frozen = try target.snapshot(edits, inside: location, preserveUnchangedPermissions: true,
                                         preserveReplacementMetadata: preserveReplacementMetadata)
        for (edit, copy) in zip(edits, frozen) {
            if let source = edit.after {
                guard let replacement = copy.after, try WorkspaceDirectory.equal(source, replacement)
                else { throw WorkspaceError.conflict([edit.path]) }
            }
        }
        self.copies = copies
        folder = location
        directory = opened
        index = saved.revision
        self.edits = frozen
        evidence = try Self.fingerprint(frozen, copies: copies)
        try check(in: target)
        try entries.writeNew(evidence, to: location.appendingPathComponent("complete"))
    }

    func check(in target: WorkspaceDirectory) throws {
        try copies.requireDirectory(folder.deletingLastPathComponent())
        guard try TransactionFiles().entry(at: folder) == directory,
              try DeskRecovery.journalSnapshot(folder.appendingPathComponent("files.json")).revision == index,
              try Self.fingerprint(edits, copies: copies) == evidence else { throw WorkspaceError.invalidPhase }
        try target.preflight(edits)
    }

    /// Each replacement is conditional on the original still matching.
    /// A restart presents only the work that still needs a decision.
    func restore(in target: WorkspaceDirectory, afterFile: () throws -> Void) throws {
        for edit in edits {
            try target.recover([edit])
            try afterFile()
        }
    }
}
