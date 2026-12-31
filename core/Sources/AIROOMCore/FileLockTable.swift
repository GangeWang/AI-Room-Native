import AIROOMFiles
import Foundation

/// A path inside a command room's worktree, as members and the app name it.
public enum WorktreePath {
    /// Relative with `/` between names, without `.`/`..` steps, outside `.git`;
    /// nil when it would leave the worktree or is not a file path at all. On
    /// Windows that includes drives, streams, devices and names Windows would
    /// rewrite. Lexical only: a link inside the worktree can still point outside
    /// it, so whoever touches the file checks `staysInside` as well.
    public static func normalize(_ raw: String, rules: PathRules = .current) -> String? {
        // Spaces belong to file names; only a stray line break is dropped.
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.trimmingCharacters(in: .whitespaces).isEmpty, !rules.startsWithSeparator(trimmed), !trimmed.hasPrefix("~"),
              !rules.endsWithSeparator(trimmed), !trimmed.contains("\0"), !trimmed.contains("\n") else { return nil }
        var parts: [String] = []
        for part in rules.names(in: trimmed) where part != "." {
            guard rules.isPlainName(part), !rules.isGitFolder(part) else { return nil }
            parts.append(part)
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
        func landing(_ path: String) -> String? { resolve(path, hops: 0, files: files) }
        return landing(root.path).flatMap { resolveInside(path, base: $0, landing: landing) }
    }

    /// `base` is where the root lands, so that many paths can share one lookup.
    static func resolveInside(_ path: String, base: String, landing: (String) -> String?) -> String? {
        guard let normalized = normalize(path) else { return nil }
        guard let target = landing(PathRules.current.join(base, normalized)),
              let relative = PathRules.current.relative(target, to: base) else { return nil }
        return normalize(relative) == relative ? relative : nil
    }

    /// Where a path lands after following links; nil after too many hops (a loop).
    ///
    /// Windows follows the links itself, without `files`: the text of a link can
    /// name a volume or a device, and one file can have a long and a short name.
    /// nil there also means that Windows cannot tell, as with a dangling link.
    static func resolve(_ path: String, hops: Int, files: FileManager = .default) -> String? {
        #if os(Windows)
        return WindowsLandingPath.of(path)
        #else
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
        #endif
    }

    /// Normalize Unicode and fold case conservatively across APFS volumes.
    /// `Notes.md` and `notes.md` share a lock even on case-sensitive volumes,
    /// including the owner's Mac, where they can be separate files.
    public static func lockKey(_ normalized: String) -> String {
        normalized.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }
}

/// Which task holds which file. Claims are all-or-nothing, so a task never
/// starts with half of what it asked for.
///
/// Paths are resolved through symlinks, so two spellings of one file share a
/// lock. A link made after a claim can change where a path lands, so every
/// check compares against where each held path lands now as well as where it
/// landed when it was claimed.
// Unchecked only for `landing`: FileManager's link lookups and the Win32 calls
// are thread-safe, and the table itself is a value type.
public struct FileLockTable: Equatable, @unchecked Sendable {
    private struct Hold: Equatable, Sendable {
        /// Where the claim landed when it was made.
        var path: String
        /// What the task asked for, normalized.
        var requested: String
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
    private let landing: (String) -> String?
    private var holds: [String: Hold] = [:]

    public init(root: URL, files: FileManager = .default) {
        self.init(root: root) { WorktreePath.resolve($0, hops: 0, files: files) }
    }

    /// `landing` says where an absolute path leads, which means asking the disk.
    init(root: URL, landing: @escaping (String) -> String?) {
        self.root = root
        self.landing = landing
    }

    public static func == (lhs: FileLockTable, rhs: FileLockTable) -> Bool {
        lhs.root == rhs.root && lhs.holds == rhs.holds
    }

    public mutating func claim(_ paths: [String], for task: UUID) -> ClaimResult {
        let base = landing(root.path)
        var wanted: [(key: String, path: String, requested: String)] = []
        var invalid: [String] = []
        for raw in paths {
            guard let base, let requested = WorktreePath.normalize(raw),
                  let path = WorktreePath.resolveInside(requested, base: base, landing: landing) else { invalid.append(raw); continue }
            let key = WorktreePath.lockKey(path)
            if !wanted.contains(where: { $0.key == key }) { wanted.append((key, path, requested)) }
        }
        if !invalid.isEmpty { return .invalid(invalid) }
        // Where each hold lands is looked up once, not again for every wanted path.
        let covered = holds.values.map { (hold: $0, keys: landings(of: $0, base: base)) }
        var busy: [String: UUID] = [:]
        for item in wanted {
            for (hold, keys) in covered where hold.task != task && keys.contains(item.key) { busy[hold.path] = hold.task }
        }
        if !busy.isEmpty { return .busy(busy) }
        var granted: [String] = []
        for item in wanted {
            if let own = holds[item.key] ?? covered.filter({ $0.keys.contains(item.key) }).map(\.hold).min(by: { $0.path < $1.path }) {
                granted.append(own.path)
            } else {
                // No two wanted paths land on one file, so a new hold covers none
                // of the others and is not looked up again.
                holds[item.key] = Hold(path: item.path, requested: item.requested, task: task)
                granted.append(item.path)
            }
        }
        return .granted(granted)
    }

    /// The exclusive owner, if exactly one task holds this file. Use
    /// holders(of:) when a free file must be distinguished from a conflict.
    public func holder(of path: String) -> UUID? {
        let tasks = holders(of: path)
        return tasks.count == 1 ? tasks.first : nil
    }

    public func holders(of path: String) -> Set<UUID> {
        guard let base = landing(root.path),
              let resolved = WorktreePath.resolveInside(path, base: base, landing: landing) else { return [] }
        return Set(holding(WorktreePath.lockKey(resolved), base: base).map(\.task))
    }

    public func paths(heldBy task: UUID) -> [String] {
        holds.values.filter { $0.task == task }.map(\.path).sorted()
    }

    /// Releases one claim. Prefer its original canonical path, then its
    /// original requested path. A current alias must identify a single claim.
    @discardableResult
    public mutating func release(_ path: String, for task: UUID) -> Bool {
        guard let requested = WorktreePath.normalize(path) else { return false }
        let requestedKey = WorktreePath.lockKey(requested)
        if holds[requestedKey]?.task == task {
            holds.removeValue(forKey: requestedKey)
            return true
        }

        let mine = holds.filter { $0.value.task == task }
        let exact = mine.filter { WorktreePath.lockKey($0.value.requested) == requestedKey }
        let matches: [String: Hold]
        if !exact.isEmpty {
            matches = exact
        } else {
            guard let base = landing(root.path),
                  let resolved = WorktreePath.resolveInside(requested, base: base, landing: landing) else { return false }
            let key = WorktreePath.lockKey(resolved)
            matches = mine.filter { landings(of: $0.value, base: base).contains(key) }
        }
        guard matches.count == 1, let key = matches.keys.first else { return false }
        holds.removeValue(forKey: key)
        return true
    }

    /// The holds that cover the file with this key, by where they landed then or land now.
    private func holding(_ key: String, base: String) -> [Hold] {
        holds.values.filter { landings(of: $0, base: base).contains(key) }
    }

    private func landings(of hold: Hold, base: String?) -> Set<String> {
        var keys: Set<String> = [WorktreePath.lockKey(hold.path)]
        // Without a link on the way both are one spelling, and one lookup answers for
        // it. The bytes decide: for Swift, names that differ only in how an accent is
        // composed are equal, but on NTFS and ext4 one can be a link to the other.
        let isOneSpelling = hold.path.utf8.elementsEqual(hold.requested.utf8)
        for path in isOneSpelling ? [hold.path] : [hold.path, hold.requested] {
            if let base, let now = WorktreePath.resolveInside(path, base: base, landing: landing) { keys.insert(WorktreePath.lockKey(now)) }
        }
        return keys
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
