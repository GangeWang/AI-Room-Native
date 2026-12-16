import Foundation

/// Personal folders are edited in place. Other folders are edited in a per-topic
/// copy and written back only on request.
public final class DeskWorkspace {
    public let root: URL
    public let staging: WorkspaceStaging
    private let fm = FileManager.default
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
        try self.init(root: root, trashSnapshot: Self.moveToTrash)
    }

    init(root: URL, trashSnapshot: @escaping (URL) throws -> URL) throws {
        self.root = root.standardizedFileURL
        self.trashSnapshot = trashSnapshot
        try fm.createDirectory(at: self.root, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.root.path)
        staging = try WorkspaceStaging(storage: self.root.appendingPathComponent("copies", isDirectory: true))
    }

    public func personalFolder(_ agent: MemberID) throws -> URL {
        let folder = root.appendingPathComponent("members/\(agent.handle)/home", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    public func hasCopy(topic: UUID) -> Bool { fm.fileExists(atPath: staging.workingDirectory(topic).path) }

    public func hasCompleteCopy(topic: UUID) -> Bool {
        [staging.stageDirectory(topic), staging.workingDirectory(topic), staging.baselineDirectory(topic)].allSatisfy(isRegularDirectory)
    }

    public func workingFolder(topic: UUID, agent: MemberID, original: String) throws -> URL {
        guard !original.isEmpty else { return try personalFolder(agent) }
        if hasCompleteCopy(topic: topic) { return staging.workingDirectory(topic) }
        return try staging.prepare(id: topic, source: URL(fileURLWithPath: original))
    }

    public func changes(topic: UUID) throws -> [FileChange] {
        guard hasCopy(topic: topic) else { return [] }
        return try WorkspaceStaging.compare(staging.inventory(staging.baselineDirectory(topic)),
                                            staging.inventory(staging.workingDirectory(topic)), checkPermissions: true)
    }

    private func roundDirectory(_ topic: UUID) -> URL {
        root.appendingPathComponent("rounds/\(topic.uuidString)", isDirectory: true)
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    public func recoveryJournal(topic: UUID) -> URL? {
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
        if let journal = recoveryJournal(topic: topic) { throw WorkspaceError.recoveryRequired(journal.path) }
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
            let source = URL(fileURLWithPath: original).resolvingSymlinksInPath().path
            for folder in [directory, incompleteStage].compactMap({ $0 }) {
                let path = folder.resolvingSymlinksInPath().path
                guard source != path, !source.hasPrefix(path + "/"), !path.hasPrefix(source + "/") else {
                    throw WorkspaceError.unsafeFile(source)
                }
            }
        }
        return try DeskRecovery.archiveManualRecovery(journal: current.journal, revision: revision, incompleteStage: incompleteStage,
                                                      trash: trashSnapshot)
    }

    private func requirePrivateRecoveryDirectory(_ directory: URL, under parent: String, topic: UUID) throws {
        let expected = root.resolvingSymlinksInPath().appendingPathComponent(parent).appendingPathComponent(topic.uuidString)
        guard isRegularDirectory(directory), directory.resolvingSymlinksInPath().path == expected.path else {
            throw WorkspaceError.unsafeFile(directory.path)
        }
    }

    private func isRegularDirectory(_ directory: URL) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private func recovery(for journal: URL, topic: UUID, agent: MemberID?, original: String) throws -> DeskRecovery {
        if original.isEmpty {
            guard let agent, journal.lastPathComponent == "undo.json" else { throw WorkspaceError.unsafeFile(journal.path) }
            return DeskRecovery(folder: try personalFolder(agent), journal: journal, targets: [:])
        }
        let folder = try staging.validatedWriteFolder(URL(fileURLWithPath: original))
        var targets: [DeskRecovery.Target: URL] = [.baseline: staging.baselineDirectory(topic)]
        if journal.lastPathComponent == "write-back.json" {
            targets[.written] = roundDirectory(topic).appendingPathComponent("written", isDirectory: true)
        } else {
            targets[.work] = staging.workingDirectory(topic)
        }
        return DeskRecovery(folder: folder, journal: journal, targets: targets)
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
        try checkJournal(topic)
        try recoverInterruptedRound(topic: topic, agent: agent, original: original)
        let round = roundDirectory(topic)
        let parent = round.deletingLastPathComponent()
        // A rebuilt copy must never make snapshots from an older copy eligible again.
        if exists(round), !canUndo(topic: topic) {
            try fm.moveItem(at: round, to: parent.appendingPathComponent("retained-\(topic)-\(UUID())"))
        }
        let pending = parent.appendingPathComponent("pending-\(UUID().uuidString)")
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: pending) }
        let work = try workingFolder(topic: topic, agent: agent, original: original)
        try fm.copyItem(at: work, to: pending.appendingPathComponent("work"))
        if !original.isEmpty {
            try fm.copyItem(at: staging.baselineDirectory(topic), to: pending.appendingPathComponent("baseline"))
        }
        try WorkspaceStaging.replaceSnapshots([(round, pending)])
        if original.isEmpty { runningPersonalRounds.insert(topic) }
    }

    /// The completed turn is the reference for a later conflict check on the shared home.
    public func finishRound(topic: UUID, agent: MemberID, original: String) throws {
        guard original.isEmpty else { return }
        defer { runningPersonalRounds.remove(topic) }
        let round = roundDirectory(topic)
        guard exists(round.appendingPathComponent("work")) else { throw WorkspaceError.invalidPhase }
        try WorkspaceStaging.replaceSnapshots([(round.appendingPathComponent("personal-after"), try personalFolder(agent))])
    }

    /// A fresh DeskWorkspace can complete the snapshot left by a previous process.
    public func recoverInterruptedRound(topic: UUID, agent: MemberID, original: String) throws {
        guard original.isEmpty, !runningPersonalRounds.contains(topic), recoveryJournal(topic: topic) == nil else { return }
        let round = roundDirectory(topic)
        guard exists(round.appendingPathComponent("work")), !exists(round.appendingPathComponent("personal-after")),
              !exists(round.appendingPathComponent("baseline")) else { return }
        // The after snapshot may include edits made while AI Room was closed.
        try Data().write(to: round.appendingPathComponent("interrupted-personal"), options: .atomic)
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
            for directory in [originals, current] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
            let updated = Dictionary(uniqueKeysWithValues: installed.map { ($0.path, $0) })
            let paths = Set(versions.paths).union(updated.keys).sorted()
            for path in paths {
                let edit = updated[path]
                let firstOriginal = versions.paths.contains(path) ? versions.originals[path] : edit?.before
                let latest = edit != nil ? edit?.after : versions.current[path]
                try copyVersion(firstOriginal, into: originals, path: path)
                try copyVersion(latest, into: current, path: path)
            }
            try JSONEncoder().encode(paths).write(to: written.appendingPathComponent("paths.json"))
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
        try fm.removeItem(at: round)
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
        let paths = try JSONDecoder().decode([String].self, from: Data(contentsOf: manifest))
        for path in paths { try WorkspaceDirectory.pathComponents(path) }
        let originals = modern ? written.appendingPathComponent("originals") : round.appendingPathComponent("baseline")
        let current = modern ? written.appendingPathComponent("current") : baseline
        return (Set(paths), try snapshotFiles(originals), try snapshotFiles(current), modern)
    }

    private func copyVersion(_ source: URL?, into directory: URL, path: String) throws {
        guard let source else { return }
        let file = directory.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: file)
    }

    /// Undo manages regular files only. A link or special file at a target
    /// is refused by WorkspaceDirectory when the edit is checked.
    private func snapshotFiles(_ folder: URL) throws -> [String: URL] {
        let directory = folder.resolvingSymlinksInPath()
        var failure: Error?
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let entries = fm.enumerator(at: directory, includingPropertiesForKeys: keys, errorHandler: { _, error in
            failure = error
            return false
        }) else { throw WorkspaceError.missing(folder.path) }
        var files: [String: URL] = [:]
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { entries.skipDescendants() }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let path = url.resolvingSymlinksInPath().path
            let prefix = directory.path + "/"
            guard path.hasPrefix(prefix) else { throw WorkspaceError.unsafeFile(path) }
            files[String(path.dropFirst(prefix.count))] = url
        }
        if let failure { throw failure }
        return files
    }

    @discardableResult
    public func discard(topic: UUID) throws -> DiscardResult {
        try checkJournal(topic)
        let round = roundDirectory(topic)
        let directory = round.deletingLastPathComponent()
        let prefix = "retained-\(topic.uuidString)-"
        let entries = exists(directory) ? try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) : []
        let retained = entries.filter {
            $0.lastPathComponent.hasPrefix(prefix)
                && UUID(uuidString: String($0.lastPathComponent.dropFirst(prefix.count))) != nil
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        try staging.discard(id: topic)
        if exists(round) { try fm.removeItem(at: round) }
        var trashed: [URL] = [], remaining: [URL] = []
        for snapshot in retained {
            do { trashed.append(try trashSnapshot(snapshot)) }
            catch { remaining.append(snapshot) }
        }
        return DiscardResult(trashedSnapshots: trashed, remainingSnapshots: remaining)
    }

    private static func moveToTrash(_ snapshot: URL) throws -> URL {
        #if os(macOS)
        var destination: NSURL?
        try FileManager.default.trashItem(at: snapshot, resultingItemURL: &destination)
        return destination.map { $0 as URL } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }
}
