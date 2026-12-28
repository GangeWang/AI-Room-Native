import AIROOMFiles
import Foundation

/// Manages the owner's repository. AI Room initializes a folder when needed,
/// adds exclusions to `info/exclude`, and creates one branch at hand-back.
/// The existing branches are preserved, and the new branch uses the recorded commit.
///
/// This actor shares its `CommandWorktree` instance's serial executor. Their Git
/// commands run one at a time to avoid competing for `index.lock`.
public actor OwnerRepository {
    private nonisolated let commands: CommandGit
    private let files: FileManager

    /// Only `CommandWorktree` creates this actor, passing the same `CommandGit`
    /// it uses itself. Its workspace preparation calls into this actor through
    /// `assumeIsolated`, which requires the shared serial executor.
    init(commands: CommandGit, files: FileManager) {
        self.commands = commands
        self.files = files
    }

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        commands.queue.asUnownedSerialExecutor()
    }

    public static let initialCommitMessage = "AI Room: initial commit"
    static let deliverRef = "refs/airoom/deliver"
    static let incomingRef = "refs/airoom/incoming"

    /// The repository that holds `folder`, or nil when it is not in one.
    public func repositoryRoot(of folder: URL) throws -> URL? {
        let result = try commands.run(["rev-parse", "--show-toplevel"], in: folder)
        guard result.succeeded else { return nil }
        let path = result.output.trimmingCharacters(in: .newlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    public func hasCommits(_ repository: URL) throws -> Bool {
        try commands.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: repository).succeeded
    }

    /// Creates an initial commit from eligible files. The explicit staging
    /// selection enforces withholding independently of the owner's ignore rules.
    public func initializeRepository(at folder: URL, excluding withheld: [String]) throws {
        let paths = try withheld.map { raw in
            let path = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
            guard let normalized = WorktreePath.normalize(path), normalized == path else {
                throw CommandWorktreeError.invalidWithheldPath(raw)
            }
            return normalized
        }
        let withheldKeys = Set(paths.map(WorktreePath.lockKey))
        func isWithheld(_ path: Data.SubSequence) -> Bool {
            let key = WorktreePath.lockKey(String(decoding: path, as: UTF8.self))
            return withheldKeys.contains { key == $0 || key.hasPrefix($0 + "/") }
        }

        try commands.check(["init", "--quiet"], in: folder)
        try appendExclude(["# Withheld by AI Room"] + paths.map(Self.excludePattern),
                          in: folder, skipIfEmpty: paths.isEmpty)
        let candidates = try commands.check(["ls-files", "--others", "--exclude-standard", "-z"], in: folder).stdout
        var selection = Data()
        for path in candidates.split(separator: 0) where !isWithheld(path) {
            selection.append(contentsOf: path)
            selection.append(0)
        }
        if !selection.isEmpty {
            try commands.check(["add", "--pathspec-from-file=-", "--pathspec-file-nul"], in: folder, input: selection)
        }
        let tree = try commands.check(["write-tree"], in: folder).output.trimmingCharacters(in: .newlines)
        let staged = try commands.check(["ls-tree", "-rz", "--name-only", tree], in: folder).stdout
        guard !staged.split(separator: 0).contains(where: isWithheld) else {
            throw CommandWorktreeError.withheldPathStaged
        }
        let commit = try commands.check(try commands.identity(in: folder) + ["commit-tree", tree, "-m", Self.initialCommitMessage], in: folder)
            .output.trimmingCharacters(in: .newlines)
        try commands.check(["update-ref", "HEAD", commit, ""], in: folder)
    }

    /// A gitignore pattern that matches exactly this path from the root.
    static func excludePattern(_ path: String) -> String {
        let special: Set<Character> = ["\\", "*", "?", "[", "]", "!", "#"]
        var escaped = path.reduce(into: "") { out, character in
            if special.contains(character) { out.append("\\") }
            out.append(character)
        }
        if escaped.hasSuffix(" ") { escaped = String(escaped.dropLast()) + "\\ " }
        return "/" + escaped
    }

    /// `command-room/<yyyyMMdd>-<name>`, with `-2`, `-3`… when that branch or
    /// its WIP folder already exists.
    public func uniqueBranch(title: String, date: Date = .now, in repository: URL) throws -> String {
        let base = Self.branchName(title: title, date: date)
        var candidate = base
        var number = 2
        while try commands.run(["show-ref", "--verify", "--quiet", "refs/heads/\(candidate)"], in: repository).succeeded
                || files.fileExists(atPath: RoomWorkspace.workFolder(in: repository, branch: candidate).path) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }

    static func branchName(title: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        var slug = ""
        for scalar in title.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) { slug.unicodeScalars.append(scalar) }
            else if !slug.isEmpty, !slug.hasSuffix("-") { slug.append("-") }
        }
        slug = String(slug.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(40))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "command-room/\(formatter.string(from: date))-\(slug.isEmpty ? "room" : slug)"
    }

    func prepareForWorkspace(in repository: URL) throws {
        guard let root = try repositoryRoot(of: repository), let top = WorktreePath.resolve(root.path, hops: 0),
              top == WorktreePath.resolve(repository.path, hops: 0) else {
            throw CommandWorktreeError.notRepositoryRoot(repository.path)
        }
        guard try hasCommits(repository) else { throw CommandWorktreeError.noCommits(repository.path) }
        try appendExclude(["# AI Room command rooms work here", "/\(RoomWorkspace.areaName)/"], in: repository, skipIfEmpty: false)
    }

    /// Adds `branch` to the owner's repository at `head`, the room's last
    /// commit as AI Room recorded it. Refuses when the branch already exists,
    /// even one created a moment before; the owner's FETCH_HEAD is left alone.
    public func deliver(_ workspace: RoomWorkspace, head: String, as branch: String, to repository: URL) throws {
        try Task.checkCancellation()
        let target = "refs/heads/\(branch)"
        if try commands.run(["show-ref", "--verify", "--quiet", target], in: repository).succeeded {
            throw CommandWorktreeError.branchExists(branch)
        }
        try commands.check(CommandGit.scoped(workspace) + ["update-ref", Self.deliverRef, head], in: workspace.work)
        // Fetch into a ref of AI Room's own, then create the branch only if it
        // does not exist (an empty old value), so nothing of the owner's moves.
        let incoming = "\(Self.incomingRef)/\(UUID().uuidString)"
        try commands.check(["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", workspace.gitDirectory.path,
                   "+\(Self.deliverRef):\(incoming)"], in: repository)
        defer { _ = try? commands.run(["update-ref", "-d", incoming], in: repository) }
        let fetched = try commands.check(["rev-parse", incoming], in: repository).output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fetched == head else { throw CommandWorktreeError.headMoved(expected: head, actual: fetched) }
        try Task.checkCancellation()
        guard try commands.run(["update-ref", target, head, ""], in: repository).succeeded else {
            throw CommandWorktreeError.branchExists(branch)
        }
    }

    /// Appends lines to the repository's `info/exclude` unless they are there already.
    private func appendExclude(_ lines: [String], in repository: URL, skipIfEmpty: Bool) throws {
        guard !(skipIfEmpty && lines.count <= 1) else { return }
        let relative = try commands.check(["rev-parse", "--git-path", "info/exclude"], in: repository).output
            .trimmingCharacters(in: .newlines)
        let exclude = PathRules.current.isAbsolute(relative) ? URL(fileURLWithPath: relative) : repository.appendingPathComponent(relative)
        try files.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
        let missing = lines.filter { !existing.components(separatedBy: "\n").contains($0) }
        guard missing.contains(where: { !$0.hasPrefix("#") }) else { return }
        let text = (existing.isEmpty || existing.hasSuffix("\n") ? existing : existing + "\n") + missing.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: exclude, options: .atomic)
    }
}
