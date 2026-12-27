import AIROOMFiles
import Foundation

/// Personal folders are edited in place. Other folders are edited in a per-topic
/// copy and written back only on request.
public final class DeskWorkspace {
    public let root: URL
    public let staging: WorkspaceStaging
    private let copies: WorkspaceCopies
    private let trashSnapshot: (URL) throws -> URL
    private var runningPersonalRounds: Set<UUID> = []

    public struct DiscardResult: Equatable, Sendable {
        public let trashedSnapshots: [URL]
        public let remainingSnapshots: [URL]
    }

    public struct RecoveryNotice: Equatable {
        public enum Action: Equatable { case recover, inspectLegacyWriteBack, inspectLegacyUndo, inspectUnavailable }
        public let journal: URL
        public let action: Action
        fileprivate let revision: DeskRecovery.JournalRevision?
        public var canFinishManually: Bool { action != .recover && revision != nil }
    }

    public convenience init(root: URL) throws {
        try self.init(root: root, trashSnapshot: SystemTrash().move)
    }

    /// A host may provide its own reversible move. Return the destination only after success.
    public convenience init(root: URL, trashSnapshot: @escaping (URL) throws -> URL) throws {
        try self.init(root: root, copies: WorkspaceCopies(), trashSnapshot: trashSnapshot)
    }

    init(root: URL, copies: WorkspaceCopies, trashSnapshot: @escaping (URL) throws -> URL) throws {
        self.root = root.standardizedFileURL
        self.trashSnapshot = trashSnapshot
        #if os(Windows)
        self.copies = copies.keepingFileDates()
        #else
        self.copies = copies
        #endif
        try Self.requirePrivateDirectory(self.root)
        try Self.requirePrivateDirectory(self.root.appendingPathComponent("copies", isDirectory: true))
        try copies.create(self.root, privateRoot: true)
        staging = try WorkspaceStaging(storage: self.root.appendingPathComponent("copies", isDirectory: true), copies: copies)
    }

    public func personalFolder(_ agent: MemberID) throws -> URL {
        // An imported member id must not lead elsewhere through a Windows separator or device.
        guard PathRules.current == .posix || PathRules.windows.isPlainName(agent.handle) else { throw WorkspaceError.unsafeFile(agent.handle) }
        let members = root.appendingPathComponent("members", isDirectory: true)
        let member = members.appendingPathComponent(agent.handle, isDirectory: true)
        let folder = member.appendingPathComponent("home", isDirectory: true)
        for directory in [root, members, member, folder] { try Self.requirePrivateDirectory(directory) }
        try copies.create(folder)
        return folder
    }

    /// The user can select a project living below a junction. Inside our own
    /// private storage, however, each existing container must be a real folder.
    /// Check parents before children. A missing path may be created or recovered.
    private static func requirePrivateDirectory(_ directory: URL) throws {
        #if os(Windows)
        if let entry = try TransactionFiles().entry(at: directory), entry.kind != .directory {
            throw WorkspaceError.unsafeFile(directory.path)
        }
        #endif
    }

    private func checkTopicPaths(_ topic: UUID) throws {
        #if os(Windows)
        let stage = staging.stageDirectory(topic), round = roundDirectory(topic)
        let written = round.appendingPathComponent("written", isDirectory: true)
        for directory in [root, stage.deletingLastPathComponent(), stage,
                          staging.workingDirectory(topic), staging.baselineDirectory(topic),
                          round.deletingLastPathComponent(), round, written,
                          round.appendingPathComponent("work", isDirectory: true),
                          round.appendingPathComponent("baseline", isDirectory: true),
                          round.appendingPathComponent("personal-after", isDirectory: true)] {
            try Self.requirePrivateDirectory(directory)
        }
        for file in [stage.appendingPathComponent("write-back.json"), round.appendingPathComponent("undo.json"),
                     written.appendingPathComponent("paths.json"), round.appendingPathComponent("written-paths.json")] {
            if let entry = try TransactionFiles().entry(at: file), entry.kind == .other {
                throw WorkspaceError.unsafeFile(file.path)
            }
        }
        #endif
    }

    func existingCopy(topic: UUID) throws -> URL? {
        try checkTopicPaths(topic)
        let work = staging.workingDirectory(topic)
        return copies.exists(work) ? work : nil
    }

    public func hasCopy(topic: UUID) -> Bool { (try? existingCopy(topic: topic)) != nil }

    func preview(topic: UUID, file: String) throws -> (before: String, after: String) {
        try checkTopicPaths(topic)
        return try staging.preview(id: topic, file: file)
    }

    public func hasCompleteCopy(topic: UUID) -> Bool {
        (try? checkTopicPaths(topic)) != nil && staging.isComplete(topic)
    }

    public func workingFolder(topic: UUID, agent: MemberID, original: String) throws -> URL {
        guard !original.isEmpty else { return try personalFolder(agent) }
        try checkTopicPaths(topic)
        if staging.isComplete(topic) { return staging.workingDirectory(topic) }
        return try staging.prepare(id: topic, source: URL(fileURLWithPath: original))
    }

    /// Empty only when the topic has no copy at all. A copy that lacks one of its folders cannot be compared, so it throws.
    public func changes(topic: UUID) throws -> [FileChange] {
        try checkTopicPaths(topic)
        guard exists(staging.stageDirectory(topic)) else { return [] }
        try staging.requireFinished(topic)
        return try WorkspaceStaging.compare(staging.inventory(staging.baselineDirectory(topic)),
                                            staging.inventory(staging.workingDirectory(topic)), checkPermissions: true)
    }

    private func roundDirectory(_ topic: UUID) -> URL {
        root.appendingPathComponent("rounds/\(topic.uuidString)", isDirectory: true)
    }

    private func exists(_ url: URL) -> Bool { copies.exists(url) }

    public func recoveryJournal(topic: UUID) -> URL? {
        guard (try? checkTopicPaths(topic)) != nil else { return nil }
        return existingJournal(topic)
    }

    private func existingJournal(_ topic: UUID) -> URL? {
        [roundDirectory(topic).appendingPathComponent("undo.json"),
         staging.stageDirectory(topic).appendingPathComponent("write-back.json")].first(where: exists)
    }

    public func recoveryNotice(topic: UUID, agent: MemberID, original: String) -> RecoveryNotice? {
        guard let journal = recoveryJournal(topic: topic) else { return nil }
        guard let snapshot = try? DeskRecovery.journalSnapshot(journal) else {
            return RecoveryNotice(journal: journal, action: .inspectUnavailable, revision: nil)
        }
        let transaction = try? recovery(for: journal, topic: topic, agent: agent, original: original)
        return RecoveryNotice(journal: journal, action: transaction?.availableAction(snapshot.data) ?? .inspectUnavailable,
                              revision: snapshot.revision)
    }

    private func checkJournal(_ topic: UUID) throws {
        try checkTopicPaths(topic)
        if let journal = existingJournal(topic) { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    public func recover(topic: UUID, agent: MemberID, original: String) throws -> DiscardResult {
        guard let journal = recoveryJournal(topic: topic) else { throw WorkspaceError.invalidPhase }
        let recovery = try recovery(for: journal, topic: topic, agent: agent, original: original)
        return try recovery.recover(trash: trashSnapshot)
    }

    public func finishManualRecovery(topic: UUID, agent: MemberID, original: String,
                                     notice: RecoveryNotice) throws -> DiscardResult {
        guard notice.canFinishManually, let revision = notice.revision, !runningPersonalRounds.contains(topic) else {
            throw WorkspaceError.invalidPhase
        }
        try checkTopicPaths(topic)
        guard let current = recoveryNotice(topic: topic, agent: agent, original: original) else {
            return DiscardResult(trashedSnapshots: [], remainingSnapshots: [])
        }
        guard current == notice else { throw WorkspaceError.recoveryRequired(current.journal.path) }

        let directory = current.journal.deletingLastPathComponent()
        let isWriteBack = current.journal.lastPathComponent == "write-back.json"
        try requirePrivateRecoveryDirectory(directory, under: isWriteBack ? "copies" : "rounds", topic: topic)

        let stage = staging.stageDirectory(topic)
        var incompleteStage: URL?
        if !original.isEmpty, exists(stage),
           isWriteBack || !exists(stage.appendingPathComponent("write-back.json")),
           !hasCompleteCopy(topic: topic) {
            // An incomplete copy cannot start another round. Save it intact so the next round can rebuild from disk.
            try requirePrivateRecoveryDirectory(stage, under: "copies", topic: topic)
            incompleteStage = stage
        }
        if !original.isEmpty {
            let source = URL(fileURLWithPath: original).resolvingSymlinksInPath()
            for folder in [directory, incompleteStage].compactMap({ $0 }) {
                guard !copies.overlaps(source, folder.resolvingSymlinksInPath()) else {
                    throw WorkspaceError.unsafeFile(source.path)
                }
            }
        }
        return try DeskRecovery.archiveManualRecovery(journal: current.journal, revision: revision, incompleteStage: incompleteStage,
                                                      copies: copies, trash: trashSnapshot)
    }

    private func requirePrivateRecoveryDirectory(_ directory: URL, under parent: String, topic: UUID) throws {
        let expected = root.resolvingSymlinksInPath().appendingPathComponent(parent).appendingPathComponent(topic.uuidString)
        guard isRegularDirectory(directory), directory.resolvingSymlinksInPath().path == expected.path else {
            throw WorkspaceError.unsafeFile(directory.path)
        }
    }

    private func isRegularDirectory(_ directory: URL) -> Bool {
        (try? copies.snapshots.isPlainDirectory(directory)) == true
    }

    private func recovery(for journal: URL, topic: UUID, agent: MemberID?, original: String) throws -> DeskRecovery {
        if original.isEmpty {
            guard let agent, journal.lastPathComponent == "undo.json" else { throw WorkspaceError.unsafeFile(journal.path) }
            return DeskRecovery(folder: try personalFolder(agent), journal: journal, targets: [:], copies: copies)
        }
        let folder = try staging.validatedWriteFolder(URL(fileURLWithPath: original))
        var targets: [DeskRecovery.Target: URL] = [.baseline: staging.baselineDirectory(topic)]
        if journal.lastPathComponent == "write-back.json" {
            targets[.written] = roundDirectory(topic).appendingPathComponent("written", isDirectory: true)
        } else {
            targets[.work] = staging.workingDirectory(topic)
        }
        return DeskRecovery(folder: folder, journal: journal, targets: targets, copies: copies)
    }

    public func canUndo(topic: UUID) -> Bool {
        let round = roundDirectory(topic)
        guard (try? checkJournal(topic)) != nil,
              !exists(round.appendingPathComponent("applied.json")),
              isRegularDirectory(round.appendingPathComponent("work")) else { return false }
        if isRegularDirectory(round.appendingPathComponent("baseline")) { return hasCompleteCopy(topic: topic) }
        return isRegularDirectory(round.appendingPathComponent("personal-after"))
    }

    /// Keep the previous snapshot if preparation fails. Retain legacy snapshots
    /// with ambiguous write-back information for manual recovery.
    public func beginRound(topic: UUID, agent: MemberID, original: String) throws {
        _ = try beginRound(topic: topic, agent: agent, original: original, commit: {})
    }

    /// Keep the previous undo point until the owner’s request is durable.
    /// A failed commit rolls back the snapshot replacement as well.
    func beginRound(topic: UUID, agent: MemberID, original: String, commit: () throws -> Void) throws -> URL {
        try checkJournal(topic)
        try recoverInterruptedRound(topic: topic, agent: agent, original: original)
        let round = roundDirectory(topic)
        let parent = round.deletingLastPathComponent()
        // A rebuilt copy must never make snapshots from an older copy eligible again.
        if exists(round), !canUndo(topic: topic) {
            try copies.move(round, to: parent.appendingPathComponent("retained-\(topic)-\(UUID())"))
        }
        let pending = parent.appendingPathComponent("pending-\(UUID().uuidString)")
        try copies.create(pending)
        defer { try? copies.remove(pending) }
        let work = try workingFolder(topic: topic, agent: agent, original: original)
        try copies.copy(work, to: pending.appendingPathComponent("work"))
        if !original.isEmpty {
            try copies.copy(staging.baselineDirectory(topic), to: pending.appendingPathComponent("baseline"))
        }
        try WorkspaceStaging.replaceSnapshots([(round, pending)], copies: copies, commit: commit)
        if original.isEmpty { runningPersonalRounds.insert(topic) }
        return work
    }

    /// The completed turn is the reference for a later conflict check on the shared home.
    public func finishRound(topic: UUID, agent: MemberID, original: String) throws {
        guard original.isEmpty else { return }
        defer { runningPersonalRounds.remove(topic) }
        try checkTopicPaths(topic)
        let round = roundDirectory(topic)
        guard exists(round.appendingPathComponent("work")) else { throw WorkspaceError.invalidPhase }
        try WorkspaceStaging.replaceSnapshots([(round.appendingPathComponent("personal-after"), try personalFolder(agent))], copies: copies)
    }

    /// A fresh DeskWorkspace can complete the snapshot left by a previous process.
    public func recoverInterruptedRound(topic: UUID, agent: MemberID, original: String) throws {
        guard original.isEmpty, !runningPersonalRounds.contains(topic) else { return }
        try checkTopicPaths(topic)
        guard existingJournal(topic) == nil else { return }
        let round = roundDirectory(topic)
        guard exists(round.appendingPathComponent("work")), !exists(round.appendingPathComponent("personal-after")),
              !exists(round.appendingPathComponent("baseline")) else { return }
        // The after snapshot may include edits made while AI Room was closed.
        try copies.snapshots.write(Data(), to: round.appendingPathComponent("interrupted-personal"), atomic: true)
        try finishRound(topic: topic, agent: agent, original: original)
    }

    public func interruptedUndoChanges(topic: UUID) throws -> [FileChange]? {
        let round = roundDirectory(topic)
        guard canUndo(topic: topic), exists(round.appendingPathComponent("interrupted-personal")) else { return nil }
        let before = try snapshotFiles(round.appendingPathComponent("work"))
        let after = try snapshotFiles(round.appendingPathComponent("personal-after"))
        return try WorkspaceStaging.compare(before, after, checkPermissions: true)
    }

    @discardableResult
    public func apply(topic: UUID, original: String) throws -> [FileChange] {
        try checkJournal(topic)
        try staging.requireFinished(topic)
        let round = roundDirectory(topic)
        if exists(round.appendingPathComponent("applied.json")) {
            throw WorkspaceError.recoveryRequired(round.path)
        }
        let work = staging.workingDirectory(topic), baseline = staging.baselineDirectory(topic)
        let before = try staging.inventory(baseline), after = try staging.inventory(work)
        let changes = try WorkspaceStaging.compare(before, after, checkPermissions: true)
        guard !changes.isEmpty else { return [] }
        let edits = changes.map { WorkspaceDirectory.Edit(path: $0.path, before: before[$0.path], after: after[$0.path]) }
        let journal = staging.stageDirectory(topic).appendingPathComponent("write-back.json")
        let transaction = try recovery(for: journal, topic: topic, agent: nil, original: original)
        let keepUndo = canUndo(topic: topic)
        let record = try transaction.prepare(edits, preservePermissions: true) { installed, folder in
            guard keepUndo else { return [.baseline: work] }
            let versions = try writtenVersions(round: round, baseline: baseline)
            let written = folder.appendingPathComponent("written-next", isDirectory: true)
            let originals = written.appendingPathComponent("originals", isDirectory: true)
            let current = written.appendingPathComponent("current", isDirectory: true)
            for directory in [originals, current] { try copies.create(directory) }
            let updated = Dictionary(uniqueKeysWithValues: installed.map { ($0.path, $0) })
            let paths = Set(versions.paths).union(updated.keys).sorted()
            for path in paths {
                let edit = updated[path]
                let firstOriginal = versions.paths.contains(path) ? versions.originals[path] : edit?.before
                let latest = edit != nil ? edit?.after : versions.current[path]
                try copyVersion(firstOriginal, into: originals, path: path)
                try copyVersion(latest, into: current, path: path)
            }
            try copies.snapshots.write(JSONEncoder().encode(paths), to: written.appendingPathComponent("paths.json"), atomic: false)
            return [.baseline: work, .written: written]
        }
        try transaction.apply(record)
        return changes
    }

    public func undoRound(topic: UUID, agent: MemberID, original: String, reviewedPaths: Set<String>? = nil) throws {
        try checkJournal(topic)
        try recoverInterruptedRound(topic: topic, agent: agent, original: original)
        guard canUndo(topic: topic) else { throw WorkspaceError.invalidPhase }
        let round = roundDirectory(topic)
        let work = round.appendingPathComponent("work")
        let journal = round.appendingPathComponent("undo.json")
        let transaction = try recovery(for: journal, topic: topic, agent: agent, original: original)
        let record: DeskRecovery.Record
        if original.isEmpty {
            let before = try snapshotFiles(work)
            let after = try snapshotFiles(round.appendingPathComponent("personal-after"))
            var changes = try WorkspaceStaging.compare(before, after, checkPermissions: true)
            if !changes.isEmpty, exists(round.appendingPathComponent("interrupted-personal")) {
                guard let reviewedPaths, !reviewedPaths.isEmpty, reviewedPaths.isSubset(of: Set(changes.map(\.path))) else {
                    throw WorkspaceError.interruptedUndoRequiresReview
                }
                changes = changes.filter { reviewedPaths.contains($0.path) }
            }
            let edits = changes.map {
                WorkspaceDirectory.Edit(path: $0.path, before: after[$0.path], after: before[$0.path], checkPermissions: true)
            }
            record = try transaction.prepare(edits, preservePermissions: false) { _, _ in [:] }
        } else {
            let baseline = round.appendingPathComponent("baseline")
            let versions = try writtenVersions(round: round, baseline: staging.baselineDirectory(topic))
            let edits = versions.paths.sorted().compactMap { path -> WorkspaceDirectory.Edit? in
                guard versions.current[path] != nil || versions.originals[path] != nil else { return nil }
                return .init(path: path, before: versions.current[path], after: versions.originals[path],
                             checkPermissions: versions.hasExactPermissions)
            }
            record = try transaction.prepare(edits, preservePermissions: false) { _, _ in [.work: work, .baseline: baseline] }
        }
        try transaction.apply(record)
        try copies.remove(round)
    }

    private func writtenVersions(round: URL, baseline: URL) throws
        -> (paths: Set<String>, originals: [String: URL], current: [String: URL], hasExactPermissions: Bool) {
        let written = round.appendingPathComponent("written", isDirectory: true)
        let modern = exists(written)
        let manifest = modern ? written.appendingPathComponent("paths.json") : round.appendingPathComponent("written-paths.json")
        guard exists(manifest) else {
            if modern { throw WorkspaceError.recoveryRequired(written.path) }
            return ([], [:], [:], false)
        }
        let paths = try JSONDecoder().decode([String].self, from: copies.read(manifest))
        for path in paths { try WorkspaceDirectory.pathComponents(path) }
        let originals = modern ? written.appendingPathComponent("originals") : round.appendingPathComponent("baseline")
        let current = modern ? written.appendingPathComponent("current") : baseline
        return (Set(paths), try snapshotFiles(originals), try snapshotFiles(current), modern)
    }

    private func copyVersion(_ source: URL?, into directory: URL, path: String) throws {
        guard let source else { return }
        let file = directory.appendingPathComponent(path)
        try copies.create(file.deletingLastPathComponent())
        try copies.copy(source, to: file)
    }

    private func snapshotFiles(_ folder: URL) throws -> [String: URL] {
        try workspaceIO { try copies.snapshots.files(in: folder) }
    }

    /// Whether a topic with `workFolder` ("" = the personal folder) already works in `folder`, also through a link.
    func isCurrentFolder(_ folder: String, workFolder: String, agent: MemberID) -> Bool {
        if folder == workFolder { return true }
        guard !folder.isEmpty,
              let current = workFolder.isEmpty ? try? personalFolder(agent) : URL(fileURLWithPath: workFolder) else { return false }
        return URL(fileURLWithPath: folder).resolvingSymlinksInPath().path == current.resolvingSymlinksInPath().path
    }

    /// A new original has to exist and stay clear of the copies and snapshots that leaving the current folder clears.
    func checkOriginal(_ folder: String) throws {
        let source = try staging.validatedWriteFolder(URL(fileURLWithPath: folder))
        let rounds = root.resolvingSymlinksInPath().appendingPathComponent("rounds", isDirectory: true)
        guard !copies.overlaps(source.resolvingSymlinksInPath(), rounds) else { throw WorkspaceError.unsafeFile(source.path) }
    }

    enum FolderExit {
        /// The copy holds changes the owner has not applied or discarded. Nothing was touched.
        case unappliedChanges
        case cleared(DiscardResult)
        /// The copy could not be compared and may hold changes, so all of it went to the Trash.
        /// After a failure the snapshots are still in place and the topic has to keep its folder.
        case copyTrashed(URL, DiscardResult, failure: (any Error)?)
    }

    /// Clears the topic's copy and snapshots because it moves to another folder. Unlike `discard`, the owner has
    /// not agreed to lose anything. `changesListed`: the owner has seen unapplied changes, so a copy that can no
    /// longer be compared stays as well.
    func leaveFolder(topic: UUID, changesListed: Bool) throws -> FolderExit {
        try checkJournal(topic)
        let stage = staging.stageDirectory(topic)
        guard exists(stage) else { return .cleared(try discard(topic: topic)) }
        if hasCompleteCopy(topic: topic), let changes = try? changes(topic: topic) {
            return changes.isEmpty ? .cleared(try discard(topic: topic)) : .unappliedChanges
        }
        if changesListed { return .unappliedChanges }
        let retained = try retainedSnapshots(topic)
        let copy = try trashSnapshot(stage)
        // From here on the copy is no longer in its place: the caller needs its location even if the rest fails.
        do {
            return .copyTrashed(copy, try clearSnapshots(topic, retained: retained), failure: nil)
        } catch {
            return .copyTrashed(copy, DiscardResult(trashedSnapshots: [], remainingSnapshots: []), failure: error)
        }
    }

    @discardableResult
    public func discard(topic: UUID) throws -> DiscardResult {
        try checkJournal(topic)
        let retained = try retainedSnapshots(topic)
        try staging.discard(id: topic)
        return try clearSnapshots(topic, retained: retained)
    }

    private func retainedSnapshots(_ topic: UUID) throws -> [URL] {
        let directory = roundDirectory(topic).deletingLastPathComponent()
        let prefix = "retained-\(topic.uuidString)-"
        let entries = exists(directory) ? try copies.snapshots.entries(in: directory) : []
        return entries.filter {
            $0.lastPathComponent.hasPrefix(prefix)
                && UUID(uuidString: String($0.lastPathComponent.dropFirst(prefix.count))) != nil
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func clearSnapshots(_ topic: UUID, retained: [URL]) throws -> DiscardResult {
        let round = roundDirectory(topic)
        if exists(round) { try copies.remove(round) }
        var trashed: [URL] = [], remaining: [URL] = []
        for snapshot in retained {
            do { trashed.append(try trashSnapshot(snapshot)) }
            catch { remaining.append(snapshot) }
        }
        return DiscardResult(trashedSnapshots: trashed, remainingSnapshots: remaining)
    }
}
