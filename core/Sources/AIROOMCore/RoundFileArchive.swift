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
            let conflict: Bool?
            let proposed: String?
        }
        let project: UUID, round: UUID, task: UUID?
        let review: Data?
        let files: [Row]
    }

    private let copies: WorkspaceCopies
    let folder: URL
    private let directory: TransactionFiles.Entry
    private let index: DeskRecovery.JournalRevision
    private let edits: [Edit]
    private let evidence: Data
    private let proposed: [Edit]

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

    private static func mapping(project: UUID, round: UUID, task: UUID?, edits: [Edit],
                                conflicts: ProjectConflictVersions?, review: Data?) throws -> Data {
        let contents = Index(project: project, round: round, task: task, review: review, files: edits.enumerated().map { i, edit in
            let alternative = conflicts?.alternatives[Data(edit.path.utf8)]
            return .init(path: edit.path, saved: edit.before == nil ? nil : "before-\(i)",
                         replacement: edit.after == nil ? nil : "after-\(i)",
                         conflict: alternative == nil ? nil : true,
                         proposed: alternative?.before == nil ? nil : "proposed-\(i)")
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(contents)
    }

    init(location: URL, project: UUID, round: UUID, task: UUID?, work: URL,
         edits: [WorkspaceDirectory.Edit], copies: WorkspaceCopies,
         preserveReplacementMetadata: Bool = false, conflicts: ProjectConflictVersions? = nil,
         review: Data? = nil, beforeCompletion: () throws -> Void = {}) throws {
        let entries = TransactionFiles()
        let parent = location.deletingLastPathComponent()
        if try entries.entry(at: parent) == nil { try entries.createPrivateDirectory(parent) }
        try copies.requireDirectory(parent)
        let target = try WorkspaceDirectory(work, copies: copies)
        let bytes = try Self.mapping(project: project, round: round, task: task, edits: edits,
                                     conflicts: conflicts, review: review)
        let stage: RoundArchiveStage?
        if task != nil {
            let draft = try RoundArchiveStage.open(at: location, mapping: bytes, edits: edits,
                                                   conflicts: conflicts, copies: copies)
            folder = draft.folder
            directory = draft.directory
            index = draft.index
            stage = draft
        } else {
            // The reduction UI has already advertised this exact destination.
            try entries.createPrivateDirectory(location)
            guard let opened = try entries.entry(at: location), opened.kind == .directory
            else { throw WorkspaceError.invalidPhase }
            let file = location.appendingPathComponent("files.json")
            try entries.writeNew(bytes, to: file)
            let saved = try DeskRecovery.journalSnapshot(file)
            guard saved.data == bytes else { throw WorkspaceError.invalidPhase }
            folder = location
            directory = opened
            index = saved.revision
            stage = nil
        }
        let frozen: [Edit]
        if let conflicts {
            let result = try conflicts.archive(edits, from: target, in: folder, copies: copies,
                                               captured: stage?.captured ?? [])
            frozen = result.edits
            proposed = result.proposals
        } else {
            frozen = try target.snapshot(edits, inside: folder, preserveUnchangedPermissions: true,
                                         preserveReplacementMetadata: preserveReplacementMetadata,
                                         captured: stage?.captured ?? [])
            proposed = []
        }
        for (edit, copy) in zip(edits, frozen) {
            if let source = edit.after {
                guard let replacement = copy.after, try WorkspaceDirectory.equal(source, replacement)
                else { throw WorkspaceError.conflict([edit.path]) }
            }
        }
        self.copies = copies
        self.edits = frozen
        evidence = try Self.fingerprint(frozen + proposed, copies: copies)
        if stage?.completed != true { try beforeCompletion() }
        try verify(in: target)
        if let stage {
            try stage.publish(evidence)
        } else {
            try entries.writeNew(evidence, to: location.appendingPathComponent("complete"))
        }
    }

    func check(in target: WorkspaceDirectory) throws {
        try verify(in: target)
        let marker = folder.appendingPathComponent("complete")
        guard try RoundArchiveFiles.singleFileSize(marker) == Int64(evidence.count),
              try WorkspaceDirectory.readRegularFile(marker).data == evidence
        else { throw WorkspaceError.invalidPhase }
    }

    private func verify(in target: WorkspaceDirectory) throws {
        try copies.requireDirectory(folder.deletingLastPathComponent())
        let mapping = folder.appendingPathComponent("files.json")
        guard try TransactionFiles().entry(at: folder) == directory,
              try RoundArchiveFiles.singleFileSize(mapping) >= 0,
              try DeskRecovery.journalSnapshot(mapping).revision == index,
              try Self.fingerprint(edits + proposed, copies: copies) == evidence else { throw WorkspaceError.invalidPhase }
        for edit in edits + proposed {
            if let url = edit.before { _ = try RoundArchiveFiles.singleFileSize(url) }
            if let url = edit.after { _ = try RoundArchiveFiles.singleFileSize(url) }
        }
        try target.preflight(edits)
    }

    /// Decisions use only the versions previously copied and verified.
    /// A later change in the live round cannot become an approval.
    func settle(_ pending: InterruptedTaskMerge.Pending, action: RoundLimitReview.Action,
                apply: () throws -> Void) throws {
        try pending.settle(copies: copies, keeping: action == .withdraw ? nil : edits,
                           proposals: proposed, takingRound: action == .useRound, apply: apply)
    }

    /// Each replacement is conditional on the original still matching.
    /// A restart presents only the work that still needs a decision.
    func restore(in target: WorkspaceDirectory, afterFile: () throws -> Void) throws {
        guard proposed.isEmpty else { throw WorkspaceError.invalidPhase }
        for edit in edits {
            try target.recover([edit])
            try afterFile()
        }
    }
}
