import AIROOMFiles
import Foundation

public enum WorkspaceError: Error, LocalizedError {
    case unsafeFile(String)
    case exceedsLimit(String)
    case missing(String)
    case conflict([String])
    case unreported([String])
    case recoveryRequired(String)
    case interruptedUndoRequiresReview
    case invalidPhase
    public var errorDescription: String? {
        switch self {
        case .unsafeFile(let name): return FailureNote.copyUnsafeFile.text(name)
        case .exceedsLimit(let name): return FailureNote.copyTooLarge.text(name)
        case .missing(let name): return FailureNote.copyMissing.text(name)
        case .conflict(let files): return FailureNote.originalChanged.text(files.joined(separator: ", "))
        case .unreported(let files): return FailureNote.copyUnreported.text(files.joined(separator: ", "))
        case .recoveryRequired(let journal): return FailureNote.recoveryPending.text(journal)
        case .interruptedUndoRequiresReview: return FailureNote.undoNeedsSelection.text()
        case .invalidPhase: return FailureNote.wrongPhase.text()
        }
    }
}

public enum ChangeKind: String, Codable, Sendable { case added, modified, deleted }
public struct FileChange: Identifiable, Codable, Equatable, Sendable {
    public var path: String
    public var kind: ChangeKind
    public var id: String { path }
    public init(path: String, kind: ChangeKind) { self.path = path; self.kind = kind }
}

/// A copy-on-write *workflow* layer, not an OS sandbox. Vendor CLIs can access other paths
/// with their user's privileges. Never use it as a security boundary for untrusted prompts.
public final class WorkspaceStaging {
    public let storage: URL
    public let maximumFiles: Int
    public let maximumBytes: Int64
    /// Content the owner released into copies despite the content check.
    public let releases: ReleasedFiles
    let copies: WorkspaceCopies
    private let shortNames: Bool

    public convenience init(storage: URL, maximumFiles: Int = 2000, maximumBytes: Int64 = 256 * 1024 * 1024,
                            releases: ReleasedFiles = .shared) throws {
        try self.init(storage: storage, maximumFiles: maximumFiles, maximumBytes: maximumBytes,
                      releases: releases, copies: WorkspaceCopies())
    }

    convenience init(storage: URL, maximumFiles: Int = 2000, maximumBytes: Int64 = 256 * 1024 * 1024,
                     releases: ReleasedFiles = .shared, copies: WorkspaceCopies, shortNames: Bool = false) throws {
        self.init(reading: storage, copies: copies, maximumFiles: maximumFiles, maximumBytes: maximumBytes,
                  releases: releases, shortNames: shortNames)
        try copies.create(self.storage, privateRoot: true)
    }

    /// Inspecting an interrupted round must not create its storage or change permissions.
    init(reading storage: URL, copies: WorkspaceCopies, maximumFiles: Int = 2000,
         maximumBytes: Int64 = 256 * 1024 * 1024, releases: ReleasedFiles = .shared, shortNames: Bool = false) {
        self.shortNames = shortNames
        self.copies = copies
        self.storage = storage.standardizedFileURL
        self.releases = releases
        self.maximumFiles = maximumFiles
        self.maximumBytes = maximumBytes
    }

    public func stageDirectory(_ id: UUID) -> URL {
        shortNames ? WorkspacePaths.folder(storage, id) : storage.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func checkedDirectory(_ id: UUID) throws -> URL { try checkedDirectory(id, reserve: false) }

    private func checkedDirectory(_ id: UUID, reserve: Bool) throws -> URL {
        #if os(Windows)
        if shortNames { return try WorkspacePaths.resolve(storage, id, reserve: reserve) }
        #endif
        return stageDirectory(id)
    }
    public func workingDirectory(_ id: UUID) -> URL { stageDirectory(id).appendingPathComponent("work", isDirectory: true) }
    public func baselineDirectory(_ id: UUID) -> URL { stageDirectory(id).appendingPathComponent("baseline", isDirectory: true) }
    /// Copies on their way out. Only `discard` puts anything here, under a new UUID.
    private var discardedDirectory: URL { storage.appendingPathComponent("discarded", isDirectory: true) }

    /// There while `prepare` fills a copy. In one that still has it, a missing file was never copied: nobody deleted it.
    private func unfinishedMark(_ id: UUID) -> URL { stageDirectory(id).appendingPathComponent("preparing") }
    private func reopeningMark(_ id: UUID) -> URL { stageDirectory(id).appendingPathComponent("reopening") }
    private func unfinished(_ id: UUID) -> Bool { copies.exists(unfinishedMark(id)) || copies.exists(reopeningMark(id)) }

    /// Whether the copy can be worked in and written back: all of it is there, and it was finished.
    public func isComplete(_ id: UUID) -> Bool {
        guard (try? checkedDirectory(id)) != nil else { return false }
        return !unfinished(id) && [stageDirectory(id), baselineDirectory(id), workingDirectory(id)]
            .allSatisfy { (try? copies.snapshots.isPlainDirectory($0)) == true }
    }

    func requireNoWriteBack(_ id: UUID) throws {
        let journal = try checkedDirectory(id).appendingPathComponent("write-back.json")
        if try TransactionFiles().entry(at: journal) != nil { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    func requireFinished(_ id: UUID) throws {
        _ = try checkedDirectory(id)
        guard !unfinished(id) else { throw WorkspaceError.missing(workingDirectory(id).path) }
    }

    /// Folders a build tool regenerates, plus Finder files. A Swift package's .build alone
    /// can hold hundreds of MB, which would trip the copy limits and is no use to a reader.
    /// Matched by exact name at any depth, so only names no project uses for its own sources:
    /// `build`, `dist`, `target`, `obj` and `.swiftpm` (package settings) are left in.
    public static let generatedNames: Set<String> = [
        ".build", "DerivedData", ".gradle", ".next", ".nuxt", ".turbo", ".parcel-cache", ".vs", ".DS_Store"
    ]
    public static func generated(_ name: String) -> Bool { generatedNames.contains(name) || isUnfinishedWrite(name) }

    /// A file `WorkspaceRoot.replace` was preparing when the app stopped. It is nobody's work.
    private static func isUnfinishedWrite(_ name: String) -> Bool {
        name.hasPrefix(".airoom-") && UUID(uuidString: String(name.dropFirst(".airoom-".count))) != nil
    }

    /// Rejects links before copying, so copying cannot dereference a link outside the project.
    func inventory(_ directory: URL, onFolder: (String) -> Void = { _ in }, ignoreSensitive: Bool = false,
                   checkCancellation: () throws -> Void = {}) throws -> [String: URL] {
        try requireDirectory(directory)
        var withheld: [WithheldFile] = []
        return try Self.walk(directory, onFolder: onFolder, ignoreSensitive: ignoreSensitive, releases: releases, maximumFiles: maximumFiles,
                             maximumBytes: maximumBytes, withheld: &withheld, copies: copies, checkCancellation: checkCancellation)
    }

    /// Report sizes for recovery only. No over-budget inventory is returned to a copier.
    func measure(_ directory: URL, file: @escaping (String, URL, Int64) throws -> Void) throws {
        try requireDirectory(directory)
        var withheld: [WithheldFile] = []
        _ = try Self.walk(directory, ignoreSensitive: false, releases: releases, maximumFiles: maximumFiles,
                          maximumBytes: maximumBytes, withheld: &withheld, copies: copies, measure: file)
    }

    /// Appends what a copy of `original` leaves out, so members don't take a missing file
    /// for a clean one (or "add" a file over it).
    public static func promptWithWithheldFiles(_ prompt: String, folder original: String) async -> String {
        let note = await withheldNote(folder: original)
        guard !note.isEmpty else { return prompt }
        return String(prompt.prefix(max(0, CLIRunOptions.promptLimit - note.count - 2))) + "\n\n" + note
    }

    /// The note for members: what their copy of `folder` really lacks (releases applied).
    static func withheldNote(folder: String) async -> String {
        guard !folder.isEmpty else { return "" }
        let files = await Task.detached(priority: .utility) {
            (try? WorkspaceStaging.survey(URL(fileURLWithPath: (folder as NSString).expandingTildeInPath))) ?? []
        }.value
        return WithheldFile.note(files)
    }

    /// What a copy of `folder` would leave out, without copying anything. `.git` isn't
    /// listed (no copy ever has it, and members are told so).
    public static func survey(_ folder: URL, releases: ReleasedFiles = .shared,
                              maximumFiles: Int = 2000, maximumBytes: Int64 = 256 * 1024 * 1024) throws -> [WithheldFile] {
        var withheld: [WithheldFile] = []
        _ = try walk(folder, ignoreSensitive: true, releases: releases, maximumFiles: maximumFiles,
                     maximumBytes: maximumBytes, withheld: &withheld, copies: WorkspaceCopies())
        return withheld.filter { $0.path != ".git" }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// `ignoreSensitive` (copying in): what must not reach a CLI is left out and recorded in
    /// `withheld`, unless the owner released that exact content. Otherwise (checking a copy
    /// a member worked in): a sensitive name, or a file holding a credential by its format,
    /// is a hard error, never silently dropped from a review or a write-back.
    private static func walk(_ directory: URL, onFolder: (String) -> Void = { _ in }, ignoreSensitive: Bool, releases: ReleasedFiles, maximumFiles: Int,
                             maximumBytes: Int64, withheld: inout [WithheldFile], copies: WorkspaceCopies,
                             checkCancellation: () throws -> Void = {}, measure: ((String, URL, Int64) throws -> Void)? = nil) throws -> [String: URL] {
        var files: [String: URL] = [:]
        var total: Int64 = 0
        let root = directory.standardizedFileURL
        var queue: [URL] = [root]
        while !queue.isEmpty {
            try checkCancellation()
            let next = queue.removeFirst()
            let items = try copies.children(of: next)
            for file in items {
                try checkCancellation()
                let path = file.standardizedFileURL.path
                let relative: String
                if PathRules.current == .windows, let below = PathRules.windows.relative(path, to: root.path) { relative = below }
                else if path.hasPrefix(root.path + "/") { relative = String(path.dropFirst(root.path.count + 1)) }
                else { throw WorkspaceError.unsafeFile(path) }
                // Build output and Finder litter: never copied, compared or written back
                // (checked before the link check: build folders often hold links).
                if generated(file.lastPathComponent) { continue }
                // Sensitive names are never copied into a CLI-accessible work directory.
                if PrivacyGuard.blocked(relativePath: relative) {
                    guard ignoreSensitive else { throw PrivacyError.blockedPath(relative) }
                    let isDirectory = copies.isDirectoryHint(file)
                    withheld.append(WithheldFile(path: relative, reason: PrivacyGuard.blockReason(relativePath: relative),
                                                 isDirectory: isDirectory))
                    continue
                }
                switch try copies.kind(of: file) {
                case .directory: onFolder(relative); queue.append(file); continue
                case .regular: break
                case .other: throw WorkspaceError.unsafeFile(relative)
                }
                let size = try copies.size(of: file)
                if ignoreSensitive {
                    if let reason = PrivacyGuard.contentVerdict(of: file, size: size) {
                        let digest = PrivacyGuard.digest(of: file)
                        if !(digest.map(releases.contains) ?? false) {
                            withheld.append(WithheldFile(path: relative, reason: reason, digest: digest))
                            continue
                        }
                    }
                } else if PrivacyGuard.containsCredential(of: file, size: size),
                          !(PrivacyGuard.digest(of: file).map(releases.contains) ?? false) {
                    throw PrivacyError.blockedPath(relative)
                }
                if measure == nil { total += Int64(size) }
                // Swift takes two names that differ only in how an accent is composed
                // for one key. NTFS and ext4 keep both files, so the owner would be
                // shown one and write back the other.
                guard files[relative] == nil else {
                    guard ignoreSensitive else { throw WorkspaceError.unsafeFile(relative) }
                    withheld.append(WithheldFile(path: relative, reason: .sensitivePath, isDirectory: false))
                    continue
                }
                files[relative] = file
                if let measure { try measure(relative, file, Int64(size)); continue }
                if files.count > maximumFiles || total > maximumBytes { throw WorkspaceError.exceedsLimit(relative) }
            }
        }
        return measure == nil ? files : [:]
    }

    private func requireDirectory(_ directory: URL) throws {
        try workspaceIO { try copies.requireDirectory(directory) }
    }

    public func prepare(id: UUID, source: URL, checkCancellation: () throws -> Void = {}) throws -> URL {
        try prepareChecked(id: id, source: source, checkCancellation: checkCancellation)
    }

    /// Retire a previous attempt only after the replacement has passed its
    /// inventory and path checks. Never copy a second unfiltered inventory.
    func prepareChecked(id: UUID, source: URL, checkCancellation: () throws -> Void = {},
                        replacingAttempt: Bool = false, checkChildPaths: Bool = true,
                        beforeReplacing: () throws -> Void = {}) throws -> URL {
        try prepareCopy(id: id, source: source, checkCancellation: checkCancellation, replacingAttempt: replacingAttempt,
                        checkChildPaths: checkChildPaths, beforeReplacing: beforeReplacing) { _ in
            try copies.remove(unfinishedMark(id))
        }
    }

    /// 0.7.0 could stop while removing a written round in place. A missing
    /// half is recoverable. An unreadable entry or a link is not a missing half.
    func requireIncompleteRound(_ id: UUID) throws {
        let stage = try checkedDirectory(id)
        let files = TransactionFiles()
        guard let entry = try files.entry(at: stage) else { return }
        guard entry.kind == .directory else { throw WorkspaceError.unsafeFile(stage.path) }
        try requireNoWriteBack(id)
        var missing = 0
        for folder in [baselineDirectory(id), workingDirectory(id)] {
            guard let child = try files.entry(at: folder) else { missing += 1; continue }
            guard child.kind == .directory else { throw WorkspaceError.unsafeFile(folder.path) }
        }
        // Without either directory or a preparation mark, a remaining stage
        // can contain just write recovery material. Keep the read error.
        if unfinished(id) { return }
        guard missing < 2 else { throw WorkspaceError.missing(stage.path) }
        guard missing == 1 else { throw WorkspaceError.unsafeFile(FailureNote.copyExists.text()) }
    }

    /// Mark the fully copied folder separately from an interrupted transfer. A
    /// crash or failed save can leave it here even if discard also fails.
    func prepareForReopening(id: UUID, source: URL, commit: (URL) throws -> Void) throws {
        // Recheck after inventory. Never replace a whole copy restored in the meantime.
        _ = try prepareCopy(id: id, source: source, replacingAttempt: true, beforeReplacing: {
            try self.requireIncompleteRound(id)
        }) { work in
            try copies.move(unfinishedMark(id), to: reopeningMark(id))
            try commit(work)
        }
    }

    /// Called only once the saved project can start the approved round.
    func finishReopening(id: UUID) throws {
        _ = try checkedDirectory(id)
        let marker = reopeningMark(id)
        guard copies.exists(marker) else { return }
        try requireDirectory(stageDirectory(id))
        try requireNoWriteBack(id)
        guard try TransactionFiles().entry(at: marker)?.kind == .regular else { throw WorkspaceError.unsafeFile(marker.path) }
        try copies.remove(marker)
    }

    private func prepareCopy(id: UUID, source: URL, checkCancellation: () throws -> Void = {},
                             replacingAttempt: Bool = false, checkChildPaths: Bool = true,
                             beforeReplacing: () throws -> Void = {}, finish: (URL) throws -> Void) throws -> URL {
        let folder = source.standardizedFileURL
        if copies.overlaps(folder, storage) {
            throw WorkspaceError.unsafeFile(FailureNote.copyInsideProject.text())
        }
        try requireDirectory(folder)
        let approved = try inventory(folder, ignoreSensitive: true, checkCancellation: checkCancellation)
        let stage = try checkedDirectory(id, reserve: true)
        #if os(Windows)
        if shortNames && checkChildPaths { try WindowsCopyBudget.check(stage: stage, paths: approved.keys) }
        #endif
        let replacing = copies.exists(stage)
        if replacing {
            // The app stopped while it made this one.
            guard replacingAttempt || unfinished(id)
                    || !(copies.exists(baselineDirectory(id)) || copies.exists(workingDirectory(id))) else {
                throw WorkspaceError.unsafeFile(FailureNote.copyExists.text())
            }
            try requireNoWriteBack(id)
        }
        try beforeReplacing()
        if replacing { try discard(id: id) }
        try copies.create(stage, privateRoot: true)
        do {
            try copies.snapshots.write(Data(), to: unfinishedMark(id), atomic: false)
            let baseline = baselineDirectory(id), work = workingDirectory(id)
            try copies.create(baseline)
            try copies.create(work)
            // Never call copyItem() on the source root: it would copy .env,
            // credentials, cloud profiles and hidden VCS internals as well.
            for path in approved.keys.sorted() {
                try checkCancellation()
                let sourceFile = approved[path]!
                for destinationRoot in [baseline, work] {
                    let destination = destinationRoot.appendingPathComponent(path)
                    try copies.create(destination.deletingLastPathComponent())
                    try copies.copy(sourceFile, to: destination)
                }
            }
            try finish(work)
            return work
        } catch {
            try? discard(id: id)
            throw error
        }
    }

    static func compare(_ before: [String: URL], _ after: [String: URL], checkPermissions: Bool = false) throws -> [FileChange] {
        #if os(Windows)
        try WorkspaceWriteInputs.requireMatchingSpellings(before, after)
        #endif
        return try Set(before.keys).union(after.keys).sorted().compactMap { path in
            guard let old = before[path] else { return FileChange(path: path, kind: .added) }
            guard let new = after[path] else { return FileChange(path: path, kind: .deleted) }
            return try WorkspaceDirectory.equal(old, new, checkPermissions: checkPermissions) ? nil : FileChange(path: path, kind: .modified)
        }
    }

    public func changes(id: UUID) throws -> [FileChange] {
        try requireFinished(id)
        return try Self.compare(inventory(baselineDirectory(id)), inventory(workingDirectory(id)))
    }

    /// Human-readable preview only. Binary files are identified but not emitted.
    public func preview(id: UUID, file path: String, limit: Int = 12_000) throws -> (before: String, after: String) {
        let changes = try changes(id: id)
        guard !PrivacyGuard.blocked(relativePath: path), changes.contains(where: { $0.path == path }) else { throw WorkspaceError.unsafeFile(path) }
        func read(_ root: URL) -> String {
            let url = root.appendingPathComponent(path)
            // A missing side means the file was added (no "before") or deleted (no "after").
            guard copies.exists(url) else { return FailureNote.previewMissing.text() }
            guard let data = try? copies.read(url), data.count <= limit, !data.contains(0),
                  let text = String(data: data, encoding: .utf8) else { return FailureNote.previewHidden.text() }
            return PrivacyGuard.redact(text)
        }
        return (read(baselineDirectory(id)), read(workingDirectory(id)))
    }

    /// Refuses the entire write-back if even one path differs from its baseline.
    public func apply(id: UUID, original: URL) throws -> [FileChange] {
        try apply(id: id, original: original, rebaseline: false) { _ in }
    }

    func validatedWriteFolder(_ original: URL) throws -> URL {
        let folder = original.standardizedFileURL
        try requireDirectory(folder)
        guard !copies.overlaps(folder.resolvingSymlinksInPath(), storage.resolvingSymlinksInPath()) else {
            throw WorkspaceError.unsafeFile(folder.path)
        }
        return folder
    }

    /// A task may have started before its siblings finished. Project only
    /// changed paths on the current round, counting replacements just once
    /// and crediting all deletions before checking either limit.
    func checkMerge(in folder: URL, edits: [WorkspaceDirectory.Edit]) throws {
        var combined = try inventory(folder)
        for edit in edits { combined[edit.path] = edit.after }
        var remaining = maximumBytes
        for (index, path) in combined.keys.sorted().enumerated() {
            guard index < maximumFiles, let file = combined[path] else { throw WorkspaceError.exceedsLimit(path) }
            let size = Int64(try copies.size(of: file))
            guard size >= 0, size <= remaining else { throw WorkspaceError.exceedsLimit(path) }
            remaining -= size
        }
    }

    /// Normal and interrupted task merges both target another bounded copy.
    /// Writes into the owner's original folder keep their existing rules.
    private func install(_ edits: [WorkspaceDirectory.Edit], in folder: URL, target: WorkspaceDirectory,
                         journal: URL, round: WorkspaceStaging?, commit: () throws -> Void) throws {
        try round?.checkMerge(in: folder, edits: edits)
        guard !edits.isEmpty else { return try commit() }
        try target.transact(edits, journal: journal) {
            // Contents can change after preflight. Fail inside the transaction
            // to roll back only this task, before recording its receipt.
            if let round { _ = try round.inventory(folder) }
            try commit()
        }
    }

    func apply(id: UUID, original: URL, rebaseline: Bool, mergingInto round: WorkspaceStaging? = nil,
               commit: ([FileChange]) throws -> Void) throws -> [FileChange] {
        try requireFinished(id)
        let folder = try validatedWriteFolder(original)
        let target = try WorkspaceDirectory(folder, copies: copies)
        let work = workingDirectory(id), old = baselineDirectory(id), stage = stageDirectory(id)
        let journal = stage.appendingPathComponent("write-back.json")
        guard !copies.exists(journal) else { throw WorkspaceError.recoveryRequired(journal.path) }
        let next = stage.appendingPathComponent("baseline-next")
        let previous = stage.appendingPathComponent("baseline-previous")
        defer {
            if rebaseline, !copies.exists(journal) {
                try? copies.remove(next)
                try? copies.remove(previous)
            }
        }
        if rebaseline {
            _ = try inventory(work)
            if copies.exists(next) { try copies.remove(next) }
            if copies.exists(previous) { try copies.remove(previous) }
            try copies.copy(old, to: previous)
            try copies.copy(work, to: next)
        }
        let (before, after) = try WorkspaceWriteInputs.read(self, from: rebaseline ? previous : old,
                                                             to: rebaseline ? next : work, destination: target)
        let changes = try Self.compare(before, after)
        guard !changes.isEmpty else {
            if let round { _ = try round.inventory(folder) }
            return []
        }
        let edits = changes.map { WorkspaceDirectory.Edit(path: $0.path, before: before[$0.path], after: after[$0.path]) }
        try install(edits, in: folder, target: target, journal: journal, round: round) {
            if rebaseline {
                try Self.replaceSnapshots([(old, next)], copies: copies) { try commit(changes) }
            } else {
                try commit(changes)
            }
        }
        return changes
    }

    /// Replace private snapshots with prepared copies. Preserve the existing folders
    /// until all replacements and the accompanying metadata write succeed.
    static func replaceSnapshots(_ pairs: [(destination: URL, snapshot: URL)],
                                 copies: WorkspaceCopies = WorkspaceCopies(), commit: () throws -> Void = {}) throws {
        let replacements = pairs.map { pair -> (URL, URL, URL) in
            let parent = pair.destination.deletingLastPathComponent()
            let fresh = parent.appendingPathComponent("snapshot-next-\(UUID().uuidString)")
            let backup = parent.appendingPathComponent("snapshot-previous-\(UUID().uuidString)")
            return (pair.destination, fresh, backup)
        }
        defer { for (_, fresh, _) in replacements { try? copies.remove(fresh) } }
        for (pair, (_, fresh, _)) in zip(pairs, replacements) { try copies.copy(pair.snapshot, to: fresh) }
        var marked: [(URL, URL)] = []
        do {
            for (destination, fresh, backup) in replacements {
                if copies.exists(destination) { try copies.move(destination, to: backup) }
                marked.append((destination, backup))
                try copies.move(fresh, to: destination)
            }
            try commit()
        } catch {
            var unresolved: URL?
            for (destination, backup) in marked.reversed() {
                do {
                    if copies.exists(destination) { try copies.remove(destination) }
                    if copies.exists(backup) { try copies.move(backup, to: destination) }
                } catch { unresolved = backup }
            }
            if let unresolved { throw WorkspaceError.recoveryRequired(unresolved.path) }
            throw error
        }
        for (_, backup) in marked { try? copies.remove(backup) }
    }

    private func prepareDiscardFolder() throws {
        // An existing folder keeps its permissions. Setting them would reach
        // through a link to a folder that is not ours.
        if !copies.exists(discardedDirectory) {
            try workspaceIO { try copies.snapshots.createPrivateTransaction(discardedDirectory) }
        }
        try requireDirectory(discardedDirectory)
    }

    public func discard(id: UUID) throws {
        let directory = stageDirectory(id)
        try requireNoWriteBack(id)
        guard directory.deletingLastPathComponent().standardizedFileURL == storage else { throw WorkspaceError.unsafeFile(directory.path) }
        guard copies.exists(directory) else { return }
        // Renamed first: when a removal stops half-way, what is left must not pass for a copy in which
        // the missing files were deleted on purpose. Writing that back would delete the originals.
        try prepareDiscardFolder()
        try copies.move(directory, to: discardedDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true))
        // Also what an earlier discard could not remove. Anything else in the storage is not this method's to delete.
        for copy in (try? copies.children(of: discardedDirectory)) ?? [] where UUID(uuidString: copy.lastPathComponent) != nil {
            guard (try? copies.snapshots.isPlainDirectory(copy)) == true else { continue }
            try? copies.remove(copy)
        }
    }

    // MARK: Folders that may already hold some of the copy

    /// A version of a file that the folder has from this copy; no `file` when it was deleted there. `accepted` when the app
    /// wrote it. Otherwise it was only found there, and could be the owner's own.
    private struct WrittenFile: Codable { var path: String; var file: String?; var accepted: Bool }
    private func writtenDirectory(_ id: UUID) -> URL { stageDirectory(id).appendingPathComponent("written", isDirectory: true) }

    private func written(_ id: UUID) throws -> [String: WrittenFile] {
        let directory = writtenDirectory(id)
        if let entry = try TransactionFiles().entry(at: directory), entry.kind != .directory {
            throw WorkspaceError.unsafeFile(directory.path)
        }
        let list = directory.appendingPathComponent("files.json")
        guard copies.exists(list) else { return [:] }
        return try Self.readReceipt(in: directory)
    }

    private static func readReceipt(in directory: URL) throws -> [String: WrittenFile] {
        let list = directory.appendingPathComponent("files.json")
        let rows = try JSONDecoder().decode([WrittenFile].self, from: WorkspaceDirectory.readRegularFile(list).data)
        var known: [String: WrittenFile] = [:]
        for row in rows {
            try WorkspaceDirectory.pathComponents(row.path)
            guard known[row.path] == nil else { throw WorkspaceError.unsafeFile(list.path) }
            if let file = row.file, UUID(uuidString: file)?.uuidString != file { throw WorkspaceError.unsafeFile(list.path) }
            known[row.path] = row
        }
        return known
    }

    /// Confirm only the journaled replacements. A path outside that list must
    /// keep the same version and ownership, even if its private file was renamed.
    static func matchesReceiptUpdate(_ edits: [WorkspaceDirectory.Edit], prior: URL, next: URL) throws -> Bool {
        let old = try readReceipt(in: prior), updated = try readReceipt(in: next)
        var written: [String: WorkspaceDirectory.Edit] = [:]
        for edit in edits {
            guard written.updateValue(edit, forKey: edit.path) == nil else { return false }
        }
        guard !old.isEmpty, Set(updated.keys) == Set(old.keys).union(written.keys) else { return false }
        for (path, row) in updated {
            let expected: URL?
            if let edit = written[path] {
                guard row.accepted else { return false }
                expected = edit.after
            } else {
                guard let previous = old[path], previous.accepted == row.accepted else { return false }
                expected = previous.file.map { prior.appendingPathComponent($0) }
            }
            if let name = row.file {
                guard let expected, try WorkspaceDirectory.equal(expected, next.appendingPathComponent(name),
                                                                 checkPermissions: true) else { return false }
            } else if expected != nil { return false }
        }
        return true
    }

    private func saveWritten(_ files: [String: WrittenFile], in directory: URL) throws {
        try copies.create(directory)
        try copies.snapshots.write(JSONEncoder().encode(Array(files.values)), to: directory.appendingPathComponent("files.json"), atomic: true)
    }

    /// Keeps a version for `saveWritten`. Nothing refers to it before that.
    private func keep(_ file: URL?, _ path: String, in directory: URL, accepted: Bool) throws -> WrittenFile {
        guard let file else { return WrittenFile(path: path, file: nil, accepted: accepted) }
        let name = UUID().uuidString
        try copies.create(directory)
        try copies.copy(file, to: directory.appendingPathComponent(name))
        return WrittenFile(path: path, file: name, accepted: accepted)
    }

    /// Compares the copy with the folder it is written to, one file at a time.
    private struct Comparison {
        let target: WorkspaceDirectory
        let before: [String: URL], after: [String: URL]
        let written: [String: WrittenFile]
        private let deleted: [String: [String]]

        init(target: WorkspaceDirectory, before: [String: URL], after: [String: URL], written: [String: WrittenFile]) {
            self.target = target; self.before = before; self.after = after
            self.written = written
            deleted = Dictionary(grouping: Set(before.keys).union(written.keys).filter { after[$0] == nil }, by: Self.folded)
        }

        private static func folded(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

        func holds(_ file: URL?, _ path: String) throws -> Bool {
            do { return try target.holds(file, at: path) }
            catch WorkspaceError.unsafeFile { return false } // Something other than a file is there.
        }

        /// Whether the folder has the copy's version. On a volume that ignores case, a file that only changed the case of its
        /// name is found under the new name too. It is the old file, which is about to be deleted.
        func isThere(_ path: String) throws -> Bool {
            if before[path] == nil, let old = deleted[Self.folded(path)], try !old.allSatisfy({ try holds(nil, $0) }) { return false }
            return try holds(after[path], path)
        }

        static func same(_ a: URL?, _ b: URL?) throws -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return try WorkspaceDirectory.equal(a, b)
        }
    }

    private func comparison(_ id: UUID, with original: URL, writing: Bool = false) throws -> Comparison {
        try requireFinished(id)
        let target = try WorkspaceDirectory(validatedWriteFolder(original), copies: copies)
        // Only a file actually delivered by us can be deleted on the strength
        // of a receipt alone. Use the same receipt for preflight and planning.
        let known = try written(id)
        let delivered = known.values.compactMap { $0.accepted && $0.file != nil ? $0.path : nil }
        let (before, after) = try WorkspaceWriteInputs.read(self, from: baselineDirectory(id), to: workingDirectory(id),
                                                             destination: target, writing: writing, delivered: delivered)
        #if os(Windows)
        try WorkspaceWriteInputs.requireMatchingSpellings(before, after)
        #endif
        return Comparison(target: target, before: before, after: after, written: known)
    }

    /// Remembers the copy's changes as found in `original`, for a round written by a version that did not note it.
    func rememberFound(id: UUID, original: URL) throws {
        let compared = try comparison(id, with: original)
        var known = compared.written
        for change in try Self.compare(compared.before, compared.after) where try known[change.path] == nil && compared.isThere(change.path) {
            known[change.path] = try keep(compared.after[change.path], change.path, in: writtenDirectory(id), accepted: false)
        }
        if !known.isEmpty { try saveWritten(known, in: writtenDirectory(id)) }
    }

    /// `apply` for a folder that may already hold some of the copy, or an earlier version of it. What is there is left alone,
    /// and what the app wrote before is replaced like the file the copy started from. A file that only somebody else can have
    /// changed is a conflict, unless the copy has nothing newer for it than what was written before that edit.
    /// With `remembers`, what is written is noted as part of the same transaction: the saved state may never say so, and the
    /// copy goes on changing. The baseline stays, for the owner can take the files back.
    func writeBack(id: UUID, original: URL, remembers: Bool = false, review: DeletionReview? = nil,
                   mergingInto round: WorkspaceStaging? = nil,
                   commit: () throws -> Void = {}) throws {
        try requireNoWriteBack(id)
        let journal = stageDirectory(id).appendingPathComponent("write-back.json")
        let compared = try comparison(id, with: original, writing: true)
        let known = compared.written
        var edits: [WorkspaceDirectory.Edit] = [], delivered = Set<String>()
        for path in Set(compared.before.keys).union(compared.after.keys).union(known.keys).sorted() {
            let old = compared.before[path], new = compared.after[path], sent = known[path]
            let unchanged = try Comparison.same(old, new)
            // The copy has nothing for this file, and nobody can say that the one in the folder is not the owner's.
            if unchanged, sent?.accepted != true { continue }
            if remembers { delivered.insert(path) }
            if try compared.isThere(path) { continue }
            if let sent, try !compared.holds(old, path) {
                let version = sent.file.map(writtenDirectory(id).appendingPathComponent)
                if try compared.holds(version, path) {
                    edits.append(.init(path: path, before: version, after: new))
                    continue
                }
                if try Comparison.same(version, new) { continue }
            }
            edits.append(.init(path: path, before: old, after: new))
        }
        #if os(Windows)
        if remembers {
            let plan = try DeletionPlan(edits, for: id, work: workingDirectory(id), destination: original.standardizedFileURL,
                                        review: review, copies: copies)
            edits = plan.writes
            // A retained original must not become a receipt for a deletion.
            delivered.subtract(plan.kept)
        }
        #endif
        guard remembers, !delivered.isEmpty else {
            // Task merges and legacy projects keep their own commit and resume protocols.
            try install(edits, in: original, target: compared.target, journal: journal, round: round, commit: commit)
            return
        }

        // An acceptance can be retried after the files reached disk but saving the archive failed.
        // Freeze the previous receipt along with the files. Never build the next receipt in place.
        let written = writtenDirectory(id)
        let transaction = DeskRecovery(folder: original, journal: journal, targets: [.written: written], copies: copies)
        let identity = try ProjectWriteIdentity(original, round: id)
        let record = try transaction.prepare(edits, preservePermissions: true, project: identity) { frozen, folder in
            let installed = Dictionary(uniqueKeysWithValues: frozen.map { ($0.path, $0) })
            let next = folder.appendingPathComponent("next", isDirectory: true)
            var noted: [String: WrittenFile] = [:]
            for path in delivered {
                let file = installed[path] != nil ? installed[path]?.after : compared.after[path]
                noted[path] = try keep(file, path, in: next, accepted: true)
            }
            for (path, old) in known where !delivered.contains(path) {
                let file = old.file.map { written.appendingPathComponent($0) }
                noted[path] = try keep(file, path, in: next, accepted: old.accepted)
            }
            try saveWritten(noted, in: next)
            return [.written: next]
        }
        try transaction.apply(record, commit: commit)
    }

    /// Whether the app was stopped, or ran out of space, in the middle of a write-back into a folder of its own.
    func wasInterrupted(_ id: UUID) -> Bool {
        ["write-back.json", "interrupted.json"].contains { copies.exists(stageDirectory(id).appendingPathComponent($0)) }
    }

    /// Goes on with it: every file there is either as it was or already replaced. The mark stays until it worked. A folder of
    /// the owner's needs their decision instead.
    func finishWriteBack(id: UUID, original: URL, mergingInto round: WorkspaceStaging, commit: () throws -> Void) throws {
        try requireFinished(id)
        try InterruptedTaskMerge.prepareRetry(in: checkedDirectory(id), destination: original, copies: copies)
        try writeBack(id: id, original: original, mergingInto: round, commit: commit)
    }

    /// The task fits on its own but an older merge may already have installed
    /// some of it. Leave its work and the journal available for a retry.
    func unwindInterruptedMerge(_ id: UUID, round: WorkspaceStaging, roundID: UUID) throws -> InterruptedTaskMerge {
        try round.requireNoWriteBack(roundID)
        try round.requireFinished(roundID)
        try requireNoWriteBack(id)
        let marker = try checkedDirectory(id).appendingPathComponent("interrupted.json")
        let folder = round.workingDirectory(roundID)
        try requireFinished(id)
        let merge = try InterruptedTaskMerge.unwind(task: id, marker: marker, destination: folder) {
            let current = try comparison(id, with: folder)
            let edits = try Self.compare(current.before, current.after).map {
                WorkspaceDirectory.Edit(path: $0.path, before: current.before[$0.path], after: current.after[$0.path])
            }
            return (current.target, edits)
        }
        _ = try round.inventory(folder)
        return merge
    }

    /// A first receipt has no predecessor to restore. Only allow comparison on
    /// reopen when the entire reviewed version is already in both locations.
    func matchesFirstWrite(id: UUID, original: URL, reported: [FileChange], files: any ProjectWriteFiles,
                           verify: (WorkspaceDirectory, [String: URL]) throws -> Bool) throws -> Bool {
        guard !reported.isEmpty,
              try files.entry(at: stageDirectory(id).appendingPathComponent(Self.unverifiedWrite)) == nil,
              try files.entry(at: writtenDirectory(id)) == nil else { return false }
        let compared = try comparison(id, with: original)
        guard try Self.compare(compared.before, compared.after) == reported.sorted(by: { $0.path < $1.path }),
              try reported.allSatisfy({ try compared.isThere($0.path) }) else { return false }
        return try verify(compared.target, compared.after)
    }

    // Once the owner archives an unverified write, matching files alone are
    // no longer evidence of an old app writing them. This flag belongs to
    // the round's private stage and expires when the stage is discarded.
    private static let unverifiedWrite = "unverified-write"

    static func noteUnverifiedWrite(in stage: URL, files: any ProjectWriteFiles) throws {
        let flag = stage.appendingPathComponent(unverifiedWrite)
        if let entry = try files.entry(at: flag) {
            guard entry.kind == .regular else { throw WorkspaceError.unsafeFile(flag.path) }
            return // Retry of an interrupted archive.
        }
        try WorkspaceDirectory.writeJournal(Data("manual".utf8), to: flag)
    }

    /// Whether everything `reported` seems to have reached `original`, also when the copy has lost some of it since.
    func looksWritten(id: UUID, original: URL, reported: [FileChange]) throws -> Bool {
        let flag = stageDirectory(id).appendingPathComponent(Self.unverifiedWrite)
        guard try TransactionFiles().entry(at: flag) == nil else { return false }
        let compared = try comparison(id, with: original)
        return try !reported.isEmpty && reported.allSatisfy { change in
            if change.kind == .deleted || compared.after[change.path] != nil { return try compared.isThere(change.path) }
            return try !compared.holds(compared.before[change.path], change.path)
        }
    }

    /// Puts back files that are missing from the work although `known` does not list them as deleted.
    func restoreMissing(id: UUID, except known: [FileChange]) throws {
        for change in try changes(id: id) where change.kind == .deleted && !known.contains(change) {
            let file = workingDirectory(id).appendingPathComponent(change.path)
            try copies.create(file.deletingLastPathComponent())
            try copies.copy(baselineDirectory(id).appendingPathComponent(change.path), to: file)
        }
    }
}
