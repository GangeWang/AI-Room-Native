import Foundation

/// Personal folders are edited in place. Other folders are edited in a per-topic
/// copy and written back only on request.
public final class DeskWorkspace {
    public let root: URL
    public let staging: WorkspaceStaging
    private let fm = FileManager.default
    private let trashSnapshot: (URL) throws -> URL

    public struct DiscardResult {
        public let trashedSnapshots: [URL]
        public let remainingSnapshots: [URL]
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

    public func workingFolder(topic: UUID, agent: MemberID, original: String) throws -> URL {
        guard !original.isEmpty else { return try personalFolder(agent) }
        if hasCopy(topic: topic) { return staging.workingDirectory(topic) }
        return try staging.prepare(id: topic, source: URL(fileURLWithPath: original))
    }

    public func changes(topic: UUID) throws -> [FileChange] {
        hasCopy(topic: topic) ? try staging.changes(id: topic) : []
    }

    private func roundDirectory(_ topic: UUID) -> URL {
        root.appendingPathComponent("rounds/\(topic.uuidString)", isDirectory: true)
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func checkJournal(_ topic: UUID) throws {
        let journals = [roundDirectory(topic).appendingPathComponent("undo.json"),
                        staging.stageDirectory(topic).appendingPathComponent("write-back.json")]
        if let journal = journals.first(where: exists) { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    public func canUndo(topic: UUID) -> Bool {
        let round = roundDirectory(topic)
        guard (try? checkJournal(topic)) != nil,
              !exists(round.appendingPathComponent("applied.json")) else { return false }
        return (exists(round.appendingPathComponent("baseline")) && exists(round.appendingPathComponent("work")))
            || exists(round.appendingPathComponent("personal-after"))
    }

    /// Keep the previous snapshot if preparation fails. Retain legacy snapshots
    /// with ambiguous write-back information for manual recovery.
    public func beginRound(topic: UUID, agent: MemberID, original: String) throws {
        try checkJournal(topic)
        let round = roundDirectory(topic)
        let parent = round.deletingLastPathComponent()
        let pending = parent.appendingPathComponent("pending-\(UUID().uuidString)")
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: pending) }
        let work = try workingFolder(topic: topic, agent: agent, original: original)
        try fm.copyItem(at: work, to: pending.appendingPathComponent("work"))
        if !original.isEmpty {
            try fm.copyItem(at: staging.baselineDirectory(topic), to: pending.appendingPathComponent("baseline"))
        }
        if exists(round), !canUndo(topic: topic) {
            try fm.moveItem(at: round, to: parent.appendingPathComponent("retained-\(topic)-\(UUID())"))
        }
        try WorkspaceStaging.replaceSnapshots([(round, pending)])
    }

    /// The completed turn is the reference for a later conflict check on the shared home.
    public func finishRound(topic: UUID, agent: MemberID, original: String) throws {
        guard original.isEmpty else { return }
        let round = roundDirectory(topic)
        guard exists(round.appendingPathComponent("work")) else { throw WorkspaceError.invalidPhase }
        try WorkspaceStaging.replaceSnapshots([(round.appendingPathComponent("personal-after"), try personalFolder(agent))])
    }

    @discardableResult
    public func apply(topic: UUID, original: String) throws -> [FileChange] {
        try checkJournal(topic)
        let round = roundDirectory(topic)
        let manifest = round.appendingPathComponent("written-paths.json")
        if exists(round.appendingPathComponent("applied.json")) {
            throw WorkspaceError.recoveryRequired(round.path)
        }
        let hasSnapshot = canUndo(topic: topic)
        let prior = try exists(manifest) ? JSONDecoder().decode([String].self, from: Data(contentsOf: manifest)) : []
        return try staging.apply(id: topic, original: URL(fileURLWithPath: original), rebaseline: true) { applied in
            guard hasSnapshot else { return }
            let paths = Set(prior).union(applied.map(\.path)).sorted()
            try JSONEncoder().encode(paths).write(to: manifest, options: .atomic)
        }
    }

    public func undoRound(topic: UUID, agent: MemberID, original: String) throws {
        try checkJournal(topic)
        guard canUndo(topic: topic) else { throw WorkspaceError.invalidPhase }
        let round = roundDirectory(topic)
        let work = round.appendingPathComponent("work")
        let journal = round.appendingPathComponent("undo.json")
        if original.isEmpty {
            let before = try snapshotFiles(work)
            let after = try snapshotFiles(round.appendingPathComponent("personal-after"))
            let edits = try WorkspaceStaging.compare(before, after).map {
                WorkspaceDirectory.Edit(path: $0.path, before: after[$0.path], after: before[$0.path])
            }
            try WorkspaceDirectory(personalFolder(agent)).transact(edits, journal: journal)
        } else {
            let baseline = round.appendingPathComponent("baseline")
            let current = staging.baselineDirectory(topic)
            let manifest = round.appendingPathComponent("written-paths.json")
            let paths = try exists(manifest) ? JSONDecoder().decode([String].self, from: Data(contentsOf: manifest)) : []
            // Keep the reference for the files on disk stable while replacing the private copy.
            let savedCurrent = round.appendingPathComponent("undo-expected")
            if exists(savedCurrent) { try fm.removeItem(at: savedCurrent) }
            try fm.copyItem(at: current, to: savedCurrent)
            defer { if !exists(journal) { try? fm.removeItem(at: savedCurrent) } }
            let expected = try snapshotFiles(savedCurrent), restored = try snapshotFiles(baseline)
            let edits = paths.compactMap { path -> WorkspaceDirectory.Edit? in
                guard expected[path] != nil || restored[path] != nil else { return nil }
                return .init(path: path, before: expected[path], after: restored[path])
            }
            try WorkspaceDirectory(URL(fileURLWithPath: original)).transact(edits, journal: journal) {
                try WorkspaceStaging.replaceSnapshots([(staging.workingDirectory(topic), work), (current, baseline)])
            }
        }
        try fm.removeItem(at: round)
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
