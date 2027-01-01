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
        guard let base = resolve(root.path, hops: 0, files: files), let normalized = normalize(path),
              let target = resolve(PathRules.current.join(base, normalized), hops: 0, files: files) else { return nil }
        return inside(target, base: base)
    }

    /// Where a landing is below `base`, which is where the root lands.
    static func inside(_ target: String, base: String) -> String? {
        guard let relative = PathRules.current.relative(target, to: base) else { return nil }
        return normalize(relative) == relative ? relative : nil
    }

    /// Where a path lands after following links; nil after too many hops (a loop).
    /// On POSIX a link that cannot be read counts as a plain name here. Whoever
    /// must not miss one asks `landing`.
    ///
    /// nil on Windows also means that Windows cannot tell, as with a dangling link.
    static func resolve(_ path: String, hops: Int, files: FileManager = .default) -> String? {
        #if os(Windows)
        return WindowsLandingPath.of(path)
        #else
        let read = reader(files)
        let landing = landing(of: path, hops: hops) { question in
            let answer = PathReadings.ask(question, read: read)
            return answer == .unknown ? .present : answer
        }
        guard case .at(let place) = landing else { return nil }
        return place
        #endif
    }

    /// Asks the disk. Windows does so itself, without `files`: the text of a link
    /// can name a volume or a device, and one file can have a long and a short name.
    static func reader(_ files: FileManager) -> PathReadings.Read {
        #if os(Windows)
        return WindowsLandingPath.answer
        #else
        return { PathAnswer(entry: $0.path, files: files) }
        #endif
    }

    /// Where a path leads, from what `asking` says about the entries on the way.
    static func landing(of path: String, asking: PathReadings.Read) -> PathLanding {
        #if os(Windows)
        return WindowsLandingPath.landing(of: path, asking: asking)
        #else
        return landing(of: path, hops: 0, asking: asking)
        #endif
    }

    #if !os(Windows)
    private static func landing(of path: String, hops: Int, asking: PathReadings.Read) -> PathLanding {
        guard hops < 32 else { return .nowhere }
        let parts = path.split(separator: "/").map(String.init)
        var resolved = "/"
        for (index, part) in parts.enumerated() {
            if part == "." { continue }
            if part == ".." { resolved = (resolved as NSString).deletingLastPathComponent; continue }
            let next = (resolved as NSString).appendingPathComponent(part)
            switch asking(PathQuestion(.entry, next)) {
            case .leads(let destination):
                let absolute = destination.hasPrefix("/") ? destination : (resolved as NSString).appendingPathComponent(destination)
                let rest = parts[(index + 1)...].joined(separator: "/")
                return landing(of: rest.isEmpty ? absolute : absolute + "/" + rest, hops: hops + 1, asking: asking)
            case .nowhere: return .nowhere
            case .unknown: return .unknown
            case .present, .absent: resolved = next
            }
        }
        return .at(resolved)
    }
    #endif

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
///
/// A file is granted only when the disk answered for it and for everything the
/// other tasks hold, and gave the same answers a second time. So at one moment
/// during the claim nobody else held the file. A link made after that moment, or
/// changed and changed back in between, is not seen by this claim: then two tasks
/// can hold one file, `ownership` names both and neither can commit it.
// Unchecked only for `read` and `land`: FileManager's link lookups and the Win32
// calls are thread-safe, and the table itself is a value type.
public struct FileLockTable: Equatable, @unchecked Sendable {
    typealias Land = (_ path: String, _ asking: PathReadings.Read) -> PathLanding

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
        /// Nothing was claimed, because nobody can say now where these lead: paths
        /// asked for, or held by other tasks. The same claim can succeed later.
        case undetermined([String])
    }

    public struct Ownership: Equatable, Sendable {
        /// The tasks known to hold the file.
        public var holders: Set<UUID>
        /// Whether that is everyone. False when the disk did not say where the
        /// file, or one that another task holds, leads now.
        public var isCertain: Bool
    }

    /// How often a question starts over because links changed while it was asked.
    private static let attempts = 3

    private let root: URL
    private let read: PathReadings.Read
    private let land: Land
    private var holds: [String: Hold] = [:]

    public init(root: URL, files: FileManager = .default) {
        self.init(root: root, read: WorktreePath.reader(files))
    }

    /// `read` asks the disk, and `land` says where an absolute path leads from the answers.
    init(root: URL, read: @escaping PathReadings.Read, land: @escaping Land = WorktreePath.landing) {
        self.root = root
        self.read = read
        self.land = land
    }

    public static func == (lhs: FileLockTable, rhs: FileLockTable) -> Bool {
        lhs.root == rhs.root && lhs.holds == rhs.holds
    }

    public mutating func claim(_ paths: [String], for task: UUID) -> ClaimResult {
        for _ in 0..<Self.attempts {
            let look = Look(root: root, read: read, land: land)
            var wanted: [(key: String, path: String, requested: String)] = []
            var invalid: [String] = [], unclear: Set<String> = []
            for raw in paths {
                guard let requested = WorktreePath.normalize(raw) else { invalid.append(raw); continue }
                switch look.place(requested) {
                case .inside(let path):
                    let key = WorktreePath.lockKey(path)
                    if !wanted.contains(where: { $0.key == key }) { wanted.append((key, path, requested)) }
                case .elsewhere: invalid.append(raw)
                case .unknown: unclear.insert(requested)
                }
            }
            if !invalid.isEmpty {
                guard look.readings.stillHold() else { continue }
                return .invalid(invalid)
            }
            // Where each hold lands is looked up once, not again for every wanted path.
            let covered = holds.values.map { (hold: $0, cover: cover(of: $0, look)) }
            var busy: [String: UUID] = [:]
            for item in wanted {
                for (hold, cover) in covered where hold.task != task && cover.keys.contains(item.key) { busy[hold.path] = hold.task }
            }
            if !busy.isEmpty { return .busy(busy) }
            for (hold, cover) in covered where hold.task != task && !cover.isComplete { unclear.insert(hold.path) }
            if !unclear.isEmpty { return .undetermined(unclear.sorted()) }
            // Without another holder a link that moves meanwhile takes nothing from anyone.
            if covered.contains(where: { $0.hold.task != task }), !look.readings.stillHold() { continue }
            var granted: [String] = []
            for item in wanted {
                if let own = holds[item.key] ?? covered.filter({ $0.cover.keys.contains(item.key) }).map(\.hold).min(by: { $0.path < $1.path }) {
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
        return .undetermined(Set(paths.compactMap { WorktreePath.normalize($0) }).sorted())
    }

    /// Takes back the claim of a commit that still waits for the owner. When nobody
    /// can say where the path leads, it is held as it is spelled: losing the claim
    /// would leave the file free, and later claims look at it again anyway.
    public mutating func restore(_ path: String, for task: UUID) {
        guard case .undetermined = claim([path], for: task), let spelled = WorktreePath.normalize(path) else { return }
        let key = WorktreePath.lockKey(spelled)
        if holds[key] == nil { holds[key] = Hold(path: spelled, requested: spelled, task: task) }
    }

    /// The exclusive owner, if exactly one task is certain to hold this file. Use
    /// ownership(of:) when a free file must be distinguished from a conflict.
    public func holder(of path: String) -> UUID? {
        let ownership = ownership(of: path)
        return ownership.isCertain && ownership.holders.count == 1 ? ownership.holders.first : nil
    }

    /// The tasks known to hold this file. Before acting on who is missing, ask ownership(of:).
    public func holders(of path: String) -> Set<UUID> { ownership(of: path).holders }

    public func ownership(of path: String) -> Ownership {
        guard let requested = WorktreePath.normalize(path) else { return Ownership(holders: [], isCertain: true) }
        let (ownership, isSteady) = steadily { look in
            let key: String, isKnown: Bool
            switch look.place(requested) {
            case .inside(let path): (key, isKnown) = (WorktreePath.lockKey(path), true)
            case .elsewhere: return Ownership(holders: [], isCertain: true)
            // Whoever holds it under this very name still counts.
            case .unknown: (key, isKnown) = (WorktreePath.lockKey(requested), false)
            }
            var holders: Set<UUID> = [], unclear: Set<UUID> = []
            for hold in holds.values {
                let cover = cover(of: hold, look)
                if cover.keys.contains(key) { holders.insert(hold.task) } else if !cover.isComplete { unclear.insert(hold.task) }
            }
            return Ownership(holders: holders, isCertain: isKnown && unclear.isSubset(of: holders))
        }
        return Ownership(holders: ownership.holders, isCertain: ownership.isCertain && isSteady)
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
        let matches: [String]
        if !exact.isEmpty {
            matches = Array(exact.keys)
        } else {
            let found = steadily { look -> [String] in
                guard case .inside(let path) = look.place(requested) else { return [] }
                let key = WorktreePath.lockKey(path)
                // A claim that cannot be followed now stays, and keeps what it covers.
                return mine.filter { cover(of: $0.value, look).keys.contains(key) }.map(\.key)
            }
            // The last answer of a worktree that kept changing was already found wrong.
            guard found.isSteady else { return false }
            matches = found.answer
        }
        guard matches.count == 1, let key = matches.first else { return false }
        holds.removeValue(forKey: key)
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

    // MARK: Asking the disk

    /// One look at the worktree: where its root is and what was read on the way.
    private struct Look {
        enum Place {
            case inside(String)
            /// Outside the worktree, or nowhere at all.
            case elsewhere
            case unknown
        }
        let readings: PathReadings
        private let base: PathLanding
        private let land: Land

        init(root: URL, read: @escaping PathReadings.Read, land: @escaping Land) {
            readings = PathReadings(read: read)
            self.land = land
            base = land(root.path, readings.answer)
        }

        /// Where a normalized path lands.
        func place(_ path: String) -> Place {
            guard case .at(let base) = base else { return base == .unknown ? .unknown : .elsewhere }
            // In a worktree that is there, nothing is below an entry that is not. So a path
            // with thousands of new folders costs one reading. Windows finds them by halves.
            var rootIsThere = false, gone: String?
            let landing = land(PathRules.current.join(base, path)) { question in
                if let gone, question.path.utf8.starts(with: gone.utf8) { return .absent }
                let answer = readings.answer(question)
                if question.path.utf8.elementsEqual(base.utf8) { rootIsThere = answer == .present }
                if answer == .absent, rootIsThere { gone = question.path + "/" }
                return answer
            }
            switch landing {
            case .at(let target): return WorktreePath.inside(target, base: base).map(Place.inside) ?? .elsewhere
            case .nowhere: return .elsewhere
            case .unknown: return .unknown
            }
        }
    }

    /// The files a hold covers, by where it landed then and lands now. Incomplete when
    /// the disk did not say where that is, so it may cover any other file too.
    private func cover(of hold: Hold, _ look: Look) -> (keys: Set<String>, isComplete: Bool) {
        var keys: Set<String> = [WorktreePath.lockKey(hold.path)], isComplete = true
        // Without a link on the way both are one spelling, and one lookup answers for
        // it. The bytes decide: for Swift, names that differ only in how an accent is
        // composed are equal, but on NTFS and ext4 one can be a link to the other.
        let isOneSpelling = hold.path.utf8.elementsEqual(hold.requested.utf8)
        for path in isOneSpelling ? [hold.path] : [hold.path, hold.requested] {
            switch look.place(path) {
            case .inside(let now): keys.insert(WorktreePath.lockKey(now))
            case .elsewhere: break
            case .unknown: isComplete = false
            }
        }
        return (keys, isComplete)
    }

    /// An answer from a worktree that held still meanwhile, or the last one of several attempts.
    private func steadily<Answer>(_ answer: (Look) -> Answer) -> (answer: Answer, isSteady: Bool) {
        var last: Answer
        var attempt = 1
        repeat {
            let look = Look(root: root, read: read, land: land)
            last = answer(look)
            if look.readings.stillHold() { return (last, true) }
            attempt += 1
        } while attempt <= Self.attempts
        return (last, false)
    }
}
