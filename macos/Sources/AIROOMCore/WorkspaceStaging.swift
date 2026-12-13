import Foundation

public enum WorkspaceError: Error, LocalizedError {
    case unsafeFile(String)
    case exceedsLimit(String)
    case missing(String)
    case conflict([String])
    case recoveryRequired(String)
    case interruptedUndoRequiresReview
    case invalidPhase
    public var errorDescription: String? {
        switch self {
        case .unsafeFile(let name): return "不允許符號連結、特殊檔案或不安全路徑：\(name)"
        case .exceedsLimit(let name): return "專案超出安全複製限制：\(name)"
        case .missing(let name): return "找不到工作區：\(name)"
        case .conflict(let files): return "原資料夾已有異動，未寫入：\(files.joined(separator: ", "))"
        case .recoveryRequired(let journal): return "工作區有未完成的復原紀錄：\(journal)"
        case .interruptedUndoRequiresReview: return "請先選擇要撤銷的檔案。"
        case .invalidPhase: return "目前狀態不允許此操作"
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
    private let fm = FileManager.default

    public init(storage: URL, maximumFiles: Int = 2000, maximumBytes: Int64 = 256 * 1024 * 1024,
                releases: ReleasedFiles = .shared) throws {
        self.storage = storage.standardizedFileURL
        self.releases = releases
        self.maximumFiles = maximumFiles
        self.maximumBytes = maximumBytes
        try fm.createDirectory(at: self.storage, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.storage.path)
    }

    public func stageDirectory(_ id: UUID) -> URL { storage.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func workingDirectory(_ id: UUID) -> URL { stageDirectory(id).appendingPathComponent("work", isDirectory: true) }
    public func baselineDirectory(_ id: UUID) -> URL { stageDirectory(id).appendingPathComponent("baseline", isDirectory: true) }

    /// Folders a build tool regenerates, plus Finder files. A Swift package's .build alone
    /// can hold hundreds of MB, which would trip the copy limits and is no use to a reader.
    /// Matched by exact name at any depth, so only names no project uses for its own sources:
    /// `build`, `dist`, `target`, `obj` and `.swiftpm` (package settings) are left in.
    public static let generatedNames: Set<String> = [
        ".build", "DerivedData", ".gradle", ".next", ".nuxt", ".turbo", ".parcel-cache", ".vs", ".DS_Store"
    ]
    public static func generated(_ name: String) -> Bool { generatedNames.contains(name) }

    /// Rejects links before copying, so copying cannot dereference a link outside the project.
    func inventory(_ directory: URL, ignoreSensitive: Bool = false, checkCancellation: () throws -> Void = {}) throws -> [String: URL] {
        try requireDirectory(directory)
        var withheld: [WithheldFile] = []
        return try Self.walk(directory, ignoreSensitive: ignoreSensitive, releases: releases, maximumFiles: maximumFiles,
                             maximumBytes: maximumBytes, withheld: &withheld, checkCancellation: checkCancellation)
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
                     maximumBytes: maximumBytes, withheld: &withheld)
        return withheld.filter { $0.path != ".git" }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// `ignoreSensitive` (copying in): what must not reach a CLI is left out and recorded in
    /// `withheld`, unless the owner released that exact content. Otherwise (checking a copy
    /// a member worked in): a sensitive name, or a file holding a credential by its format,
    /// is a hard error, never silently dropped from a review or a write-back.
    private static func walk(_ directory: URL, ignoreSensitive: Bool, releases: ReleasedFiles, maximumFiles: Int,
                             maximumBytes: Int64, withheld: inout [WithheldFile], checkCancellation: () throws -> Void = {}) throws -> [String: URL] {
        let fm = FileManager.default
        var files: [String: URL] = [:]
        var total: Int64 = 0
        let root = directory.standardizedFileURL
        var queue: [URL] = [root]
        while !queue.isEmpty {
            try checkCancellation()
            let next = queue.removeFirst()
            let items = try fm.contentsOfDirectory(at: next, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey], options: [])
            for file in items {
                try checkCancellation()
                let path = file.standardizedFileURL.path
                guard path.hasPrefix(root.path + "/") else { throw WorkspaceError.unsafeFile(path) }
                let relative = String(path.dropFirst(root.path.count + 1))
                // Build output and Finder litter: never copied, compared or written back
                // (checked before the link check: build folders often hold links).
                if generated(file.lastPathComponent) { continue }
                // Sensitive names are never copied into a CLI-accessible work directory.
                if PrivacyGuard.blocked(relativePath: relative) {
                    guard ignoreSensitive else { throw PrivacyError.blockedPath(relative) }
                    let isDirectory = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    withheld.append(WithheldFile(path: relative, reason: PrivacyGuard.blockReason(relativePath: relative),
                                                 isDirectory: isDirectory))
                    continue
                }
                let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
                if values.isSymbolicLink == true { throw WorkspaceError.unsafeFile(relative) }
                if values.isDirectory == true { queue.append(file); continue }
                guard values.isRegularFile == true else { throw WorkspaceError.unsafeFile(relative) }
                let size = values.fileSize ?? 0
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
                total += Int64(size)
                files[relative] = file
                if files.count > maximumFiles || total > maximumBytes { throw WorkspaceError.exceedsLimit(relative) }
            }
        }
        return files
    }

    private func requireDirectory(_ directory: URL) throws {
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw WorkspaceError.missing(directory.path)
        }
        if (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw WorkspaceError.unsafeFile(directory.path)
        }
    }

    public func prepare(id: UUID, source: URL, checkCancellation: () throws -> Void = {}) throws -> URL {
        let folder = source.standardizedFileURL
        if folder.path == storage.path || folder.path.hasPrefix(storage.path + "/") || storage.path.hasPrefix(folder.path + "/") {
            throw WorkspaceError.unsafeFile("專案與工作副本存放位置不能互相包含")
        }
        try requireDirectory(folder)
        let approved = try inventory(folder, ignoreSensitive: true, checkCancellation: checkCancellation)
        let stage = stageDirectory(id)
        if fm.fileExists(atPath: stage.path) { throw WorkspaceError.unsafeFile("已有同一工作區，拒絕覆寫") }
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stage.path)
        do {
            let baseline = baselineDirectory(id), work = workingDirectory(id)
            try fm.createDirectory(at: baseline, withIntermediateDirectories: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            // Never call copyItem() on the source root: it would copy .env,
            // credentials, cloud profiles and hidden VCS internals as well.
            for path in approved.keys.sorted() {
                try checkCancellation()
                let sourceFile = approved[path]!
                for destinationRoot in [baseline, work] {
                    let destination = destinationRoot.appendingPathComponent(path)
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: sourceFile, to: destination)
                }
            }
            return work
        } catch {
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    static func compare(_ before: [String: URL], _ after: [String: URL], checkPermissions: Bool = false) throws -> [FileChange] {
        try Set(before.keys).union(after.keys).sorted().compactMap { path in
            guard let old = before[path] else { return FileChange(path: path, kind: .added) }
            guard let new = after[path] else { return FileChange(path: path, kind: .deleted) }
            return try WorkspaceDirectory.equal(old, new, checkPermissions: checkPermissions) ? nil : FileChange(path: path, kind: .modified)
        }
    }

    public func changes(id: UUID) throws -> [FileChange] {
        try Self.compare(inventory(baselineDirectory(id)), inventory(workingDirectory(id)))
    }

    /// Human-readable preview only. Binary files are identified but not emitted.
    public func preview(id: UUID, file path: String, limit: Int = 12_000) throws -> (before: String, after: String) {
        let changes = try changes(id: id)
        guard !PrivacyGuard.blocked(relativePath: path), changes.contains(where: { $0.path == path }) else { throw WorkspaceError.unsafeFile(path) }
        func read(_ root: URL) -> String {
            let url = root.appendingPathComponent(path)
            // A missing side means the file was added (no "before") or deleted (no "after").
            guard FileManager.default.fileExists(atPath: url.path) else { return "（這一側沒有這個檔案：新增或已刪除）" }
            guard let data = try? Data(contentsOf: url), data.count <= limit, !data.contains(0),
                  let text = String(data: data, encoding: .utf8) else { return "（二進位或內容過長，不顯示）" }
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
        let destination = folder.resolvingSymlinksInPath().path
        let stagingPath = storage.resolvingSymlinksInPath().path
        guard destination != stagingPath, !destination.hasPrefix(stagingPath + "/"),
              !stagingPath.hasPrefix(destination + "/") else { throw WorkspaceError.unsafeFile(folder.path) }
        return folder
    }

    func apply(id: UUID, original: URL, rebaseline: Bool, commit: ([FileChange]) throws -> Void) throws -> [FileChange] {
        let folder = try validatedWriteFolder(original)
        let target = try WorkspaceDirectory(folder)
        let work = workingDirectory(id), old = baselineDirectory(id)
        let stage = stageDirectory(id)
        let journal = stage.appendingPathComponent("write-back.json")
        guard !fm.fileExists(atPath: journal.path) else { throw WorkspaceError.recoveryRequired(journal.path) }
        let next = stage.appendingPathComponent("baseline-next")
        let previous = stage.appendingPathComponent("baseline-previous")
        defer {
            if rebaseline, !fm.fileExists(atPath: journal.path) {
                try? fm.removeItem(at: next)
                try? fm.removeItem(at: previous)
            }
        }
        if rebaseline {
            _ = try inventory(work)
            if fm.fileExists(atPath: next.path) { try fm.removeItem(at: next) }
            if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
            try fm.copyItem(at: old, to: previous)
            try fm.copyItem(at: work, to: next)
        }
        let before = try inventory(rebaseline ? previous : old)
        let after = try inventory(rebaseline ? next : work)
        let changes = try Self.compare(before, after)
        guard !changes.isEmpty else { return [] }
        let edits = changes.map { WorkspaceDirectory.Edit(path: $0.path, before: before[$0.path], after: after[$0.path]) }
        try target.transact(edits, journal: journal) {
            if rebaseline {
                try Self.replaceSnapshots([(old, next)]) { try commit(changes) }
            } else {
                try commit(changes)
            }
        }
        return changes
    }

    /// Replace private snapshots with prepared copies. Preserve the existing folders
    /// until all replacements and the accompanying metadata write succeed.
    static func replaceSnapshots(_ pairs: [(destination: URL, snapshot: URL)], commit: () throws -> Void = {}) throws {
        let fm = FileManager.default
        let replacements = pairs.map { pair -> (URL, URL, URL) in
            let parent = pair.destination.deletingLastPathComponent()
            let fresh = parent.appendingPathComponent("snapshot-next-\(UUID().uuidString)")
            let backup = parent.appendingPathComponent("snapshot-previous-\(UUID().uuidString)")
            return (pair.destination, fresh, backup)
        }
        defer { for (_, fresh, _) in replacements { try? fm.removeItem(at: fresh) } }
        for (pair, (_, fresh, _)) in zip(pairs, replacements) { try fm.copyItem(at: pair.snapshot, to: fresh) }
        var marked: [(URL, URL)] = []
        do {
            for (destination, fresh, backup) in replacements {
                if fm.fileExists(atPath: destination.path) { try fm.moveItem(at: destination, to: backup) }
                marked.append((destination, backup))
                try fm.moveItem(at: fresh, to: destination)
            }
            try commit()
        } catch {
            var unresolved: URL?
            for (destination, backup) in marked.reversed() {
                do {
                    if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                    if fm.fileExists(atPath: backup.path) { try fm.moveItem(at: backup, to: destination) }
                } catch { unresolved = backup }
            }
            if let unresolved { throw WorkspaceError.recoveryRequired(unresolved.path) }
            throw error
        }
        for (_, backup) in marked { try? fm.removeItem(at: backup) }
    }

    public func discard(id: UUID) throws {
        let directory = stageDirectory(id)
        let journal = directory.appendingPathComponent("write-back.json")
        guard !fm.fileExists(atPath: journal.path) else { throw WorkspaceError.recoveryRequired(journal.path) }
        guard directory.deletingLastPathComponent().standardizedFileURL == storage else { throw WorkspaceError.unsafeFile(directory.path) }
        if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }
    }
}
