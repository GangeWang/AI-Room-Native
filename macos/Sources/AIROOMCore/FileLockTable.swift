import Foundation

/// A path inside a command room's worktree, as members and the app name it.
public enum WorktreePath {
    /// Relative, without `.`/`..` steps, outside `.git`; nil when it would leave
    /// the worktree or is not a file path at all. Lexical only: a symlink inside
    /// the worktree can still point outside it, so whoever touches the file
    /// checks `staysInside` as well.
    public static func normalize(_ raw: String) -> String? {
        // Spaces belong to file names; only a stray line break is dropped.
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.trimmingCharacters(in: .whitespaces).isEmpty, !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~"),
              !trimmed.hasSuffix("/"), !trimmed.contains("\0"), !trimmed.contains("\n") else { return nil }
        var parts: [String] = []
        for part in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            // APFS ignores case, so `.GIT` is the same entry as `.git`.
            if part == ".." || part.lowercased() == ".git" { return nil }
            parts.append(String(part))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// Whether a normalized path still lands inside `root` after following
    /// symlinks, including links whose target does not exist yet (writing
    /// through one would create the file wherever it points).
    public static func staysInside(_ normalized: String, root: URL) -> Bool {
        resolveInside(normalized, root: root) != nil
    }

    /// A worktree-relative path to the same file for both locking and committing.
    public static func resolveInside(_ path: String, root: URL, files: FileManager = .default) -> String? {
        guard let normalized = normalize(path), let base = resolve(root.path, hops: 0, files: files) else { return nil }
        let prefix = base == "/" ? base : base + "/"
        guard let target = resolve(prefix + normalized, hops: 0, files: files),
              target.hasPrefix(prefix) else { return nil }
        let relative = String(target.dropFirst(prefix.count))
        return normalize(relative) == relative ? relative : nil
    }

    /// Follows symlinks one component at a time; nil after too many hops (a loop).
    static func resolve(_ path: String, hops: Int, files: FileManager = .default) -> String? {
        guard hops < 32 else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        var resolved = "/"
        for (index, part) in parts.enumerated() {
            if part == "." { continue }
            if part == ".." { resolved = (resolved as NSString).deletingLastPathComponent; continue }
            let next = (resolved as NSString).appendingPathComponent(part)
            if let destination = try? files.destinationOfSymbolicLink(atPath: next) {
                let absolute = destination.hasPrefix("/") ? destination : (resolved as NSString).appendingPathComponent(destination)
                let rest = parts[(index + 1)...].joined(separator: "/")
                return resolve(rest.isEmpty ? absolute : absolute + "/" + rest, hops: hops + 1, files: files)
            }
            resolved = next
        }
        return resolved
    }

    /// Two spellings of one file share a key. APFS, the only Mac file system the
    /// owner uses, ignores case and Unicode normalization by default, so
    /// `Notes.md` and `notes.md` must never be locked by two tasks at once.
    public static func lockKey(_ normalized: String) -> String {
        normalized.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }
}

/// Which task holds which file. Claims are all-or-nothing, so a task never
/// starts with half of what it asked for.
public struct FileLockTable: Equatable, Sendable {
    private struct Hold: Equatable, Sendable {
        var path: String
        var task: UUID
    }

    public enum ClaimResult: Equatable, Sendable {
        /// The normalized paths the task now holds.
        case granted([String])
        /// Paths held by other tasks; nothing was claimed.
        case busy([String: UUID])
        /// Paths that leave the worktree or are not file paths; nothing was claimed.
        case invalid([String])
    }

    private let root: URL
    private var holds: [String: Hold] = [:]

    public init(root: URL) { self.root = root }

    public mutating func claim(_ paths: [String], for task: UUID) -> ClaimResult {
        var wanted: [(key: String, path: String)] = []
        var invalid: [String] = []
        for raw in paths {
            guard let path = WorktreePath.resolveInside(raw, root: root) else { invalid.append(raw); continue }
            let key = WorktreePath.lockKey(path)
            if !wanted.contains(where: { $0.key == key }) { wanted.append((key, path)) }
        }
        if !invalid.isEmpty { return .invalid(invalid) }
        var busy: [String: UUID] = [:]
        for item in wanted {
            if let hold = holds[item.key], hold.task != task { busy[hold.path] = hold.task }
        }
        if !busy.isEmpty { return .busy(busy) }
        for item in wanted where holds[item.key] == nil {
            holds[item.key] = Hold(path: item.path, task: task)
        }
        return .granted(wanted.map { holds[$0.key]?.path ?? $0.path })
    }

    public func holder(of path: String) -> UUID? {
        WorktreePath.resolveInside(path, root: root).flatMap { holds[WorktreePath.lockKey($0)]?.task }
    }

    public func paths(heldBy task: UUID) -> [String] {
        holds.values.filter { $0.task == task }.map(\.path).sorted()
    }

    /// Releases one file; false when this task did not hold it.
    @discardableResult
    public mutating func release(_ path: String, for task: UUID) -> Bool {
        guard let normalized = WorktreePath.resolveInside(path, root: root) else { return false }
        let key = WorktreePath.lockKey(normalized)
        guard holds[key]?.task == task else { return false }
        holds[key] = nil
        return true
    }

    /// Releases everything a task holds (it finished, failed or was stopped).
    @discardableResult
    public mutating func releaseAll(for task: UUID) -> [String] {
        let released = paths(heldBy: task)
        holds = holds.filter { $0.value.task != task }
        return released
    }

    /// Stop All and relaunch: nothing is held any more.
    public mutating func clear() { holds.removeAll() }

    public var isEmpty: Bool { holds.isEmpty }
}
