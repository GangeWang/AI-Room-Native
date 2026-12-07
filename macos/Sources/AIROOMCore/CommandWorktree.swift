import Foundation

public enum CommandWorktreeError: Error, LocalizedError, Equatable {
    /// The repository has no commit yet, so there is nothing to branch from.
    case noCommits(String)
    case outsideWorktree(String)
    case nothingToCommit(String)
    /// The work area still has uncommitted changes; it is left in place.
    case uncommittedChanges([String])
    case ignoredFiles([String])
    /// The work area's `.git` file no longer points at the room's own git data.
    case worktreeLinkChanged(String)
    /// Someone moved HEAD in the room's repository (a commit or checkout AI Room did not make).
    case headMoved(expected: String, actual: String)
    case branchExists(String)
    /// A command room works from the top of a repository, where its WIP area can be ignored.
    case notRepositoryRoot(String)
    case invalidWithheldPath(String)
    case withheldPathStaged
    case temporaryCodexWorkspace(String)
    case gitFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noCommits(let path): return "「\(path)」是 git repo，但還沒有任何 commit，無法開分支。請先提交一次。"
        case .outsideWorktree(let path): return "「\(path)」不在這間指揮室的 WIP 區裡。"
        case .nothingToCommit(let path): return "「\(path)」沒有可以提交的改動。"
        case .uncommittedChanges(let paths): return "WIP 區還有沒提交的改動：\(paths.joined(separator: "、"))"
        case .ignoredFiles(let paths): return CommandRoomReplies.ignoredWorktreeNotice(paths, english: false)
        case .worktreeLinkChanged(let path): return "「\(path)」的 .git 指標被改過，已停止在這裡執行 git。"
        case .headMoved(let expected, let actual):
            return "房間分支被 AI Room 以外的操作移動了（應為 \(expected.prefix(8))，實際是 \(actual.prefix(8))），已停止提交。"
        case .branchExists(let branch): return "你的 repo 已經有「\(branch)」這個分支，沒有覆蓋。"
        case .notRepositoryRoot(let path): return "「\(path)」不是 repo 的最上層資料夾，指揮室要從 repo 的最上層開。"
        case .invalidWithheldPath(let path): return "無法排除無效的敏感檔路徑「\(path)」，已停止建立初始提交。"
        case .withheldPathStaged: return "Git 暫存區內有應排除的敏感檔，已停止建立初始提交。"
        case .temporaryCodexWorkspace(let path): return "Codex 工作者不能使用暫存資料夾內的指揮室路徑「\(path)」。"
        case .gitFailed(let message): return "git 失敗：\(message)"
        }
    }
}

public struct WorktreeChange: Equatable, Sendable {
    public var path: String
    public var kind: ChangeKind
    public init(path: String, kind: ChangeKind) {
        self.path = path
        self.kind = kind
    }
}

struct PreparedCommandCommit: Sendable {
    let path: String
    let parent: String
    let tree: String
    let snapshot: CommandApprovalSnapshot
    let action: CommandAction
}

/// Where a command room works: a full checkout in a WIP area inside the
/// owner's project (`.airoom-wip/<name>`, which the owner's git ignores), and
/// the room's own git data outside it, where members cannot write.
public struct RoomWorkspace: Equatable, Sendable {
    public static let areaName = ".airoom-wip"

    public var work: URL
    public var gitDirectory: URL

    public init(work: URL, gitDirectory: URL) {
        self.work = work
        self.gitDirectory = gitDirectory
    }

    public init?(room: CommandRoom, dataFolder: URL) {
        guard !room.branch.isEmpty else { return nil }
        let repository = URL(fileURLWithPath: room.folder, isDirectory: true)
        self.init(work: Self.workFolder(in: repository, branch: room.branch),
                  gitDirectory: dataFolder.appendingPathComponent("\(room.id.uuidString).git", isDirectory: true))
    }

    /// `<repository>/.airoom-wip/<last part of the branch name>`.
    public static func workFolder(in repository: URL, branch: String) -> URL {
        let name = branch.split(separator: "/").last.map(String.init) ?? branch
        return repository.appendingPathComponent(areaName, isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }
}

/// The git side of a command room. An actor, so git commands never run at
/// the same time (no `index.lock` races between members).
///
/// Members may do anything git allows inside the room's own repository: it is
/// a separate clone. AI Room never trusts what they leave there. Its own
/// commands name the git data and work tree explicitly (an edited `.git`
/// pointer cannot redirect them), run no hooks or fsmonitor, check that HEAD
/// is where AI Room last left it, and hand the branch back by the commit hash
/// it recorded. In the owner's repository it only runs `git init` for a
/// folder that is not one yet, adds the WIP area to `.git/info/exclude`, and
/// adds one new branch at the end. It never deletes or overwrites a branch.
public actor CommandWorktree {
    private let git: any GitRunning
    private let files: FileManager

    public init(git: any GitRunning = GitProcessRunner(), files: FileManager = .default) {
        self.git = git
        self.files = files
    }

    /// Prefixed to every git command: config a member might have written must
    /// not make AI Room run a program outside the sandbox, and a path is only
    /// ever that one path (`*.txt` or `:/` must not match other files).
    static let guarded = ["--literal-pathspecs", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                          "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"]
    static let fallbackIdentity = ["-c", "user.name=AI Room", "-c", "user.email=airoom@localhost"]
    public static let initialCommitMessage = "AI Room: initial commit"
    static let deliverRef = "refs/airoom/deliver"
    static let incomingRef = "refs/airoom/incoming"

    // MARK: The owner's repository

    /// The repository that holds `folder`, or nil when it is not in one.
    public func repositoryRoot(of folder: URL) throws -> URL? {
        let result = try run(["rev-parse", "--show-toplevel"], in: folder)
        guard result.succeeded else { return nil }
        let path = result.output.trimmingCharacters(in: .newlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    public func hasCommits(_ repository: URL) throws -> Bool {
        try run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: repository).succeeded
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

        try check(["init", "--quiet"], in: folder)
        try appendExclude(["# Withheld by AI Room"] + paths.map(Self.excludePattern),
                          in: folder, skipIfEmpty: paths.isEmpty)
        let candidates = try check(["ls-files", "--others", "--exclude-standard", "-z"], in: folder).stdout
        var selection = Data()
        for path in candidates.split(separator: 0) where !isWithheld(path) {
            selection.append(contentsOf: path)
            selection.append(0)
        }
        if !selection.isEmpty {
            try check(["add", "--pathspec-from-file=-", "--pathspec-file-nul"], in: folder, input: selection)
        }
        let tree = try check(["write-tree"], in: folder).output.trimmingCharacters(in: .newlines)
        let staged = try check(["ls-tree", "-rz", "--name-only", tree], in: folder).stdout
        guard !staged.split(separator: 0).contains(where: isWithheld) else {
            throw CommandWorktreeError.withheldPathStaged
        }
        let commit = try check(try identity(in: folder) + ["commit-tree", tree, "-m", Self.initialCommitMessage], in: folder)
            .output.trimmingCharacters(in: .newlines)
        try check(["update-ref", "HEAD", commit, ""], in: folder)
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
        while try run(["show-ref", "--verify", "--quiet", "refs/heads/\(candidate)"], in: repository).succeeded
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

    // MARK: The room's workspace

    /// Clones the owner's last commit into the WIP area, on a new branch, with
    /// the git data in `gitDirectory`. The owner's checkout, branch and
    /// uncommitted changes are not touched. Returns the starting commit.
    /// `repository` must be the top of the repository: the WIP area is
    /// ignored by a pattern anchored there.
    @discardableResult
    public func createWorkspace(_ workspace: RoomWorkspace, from repository: URL, branch: String,
                                workerExecutors: Set<Executor>) throws -> String {
        if workerExecutors.contains(.codex) {
            try validateCodexWorkerLocations([repository, workspace.work, workspace.gitDirectory])
        }
        guard let root = try repositoryRoot(of: repository),
              WorktreePath.resolve(root.path, hops: 0) == WorktreePath.resolve(repository.path, hops: 0) else {
            throw CommandWorktreeError.notRepositoryRoot(repository.path)
        }
        guard try hasCommits(repository) else { throw CommandWorktreeError.noCommits(repository.path) }
        try appendExclude(["# AI Room command rooms work here", "/\(RoomWorkspace.areaName)/"], in: repository, skipIfEmpty: false)
        try files.createDirectory(at: workspace.work.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: workspace.gitDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Through git's own transport, not a copy of the object folder: only
        // the current branch's history comes along, never the owner's other
        // branches or loose objects (a secret once staged and then unstaged).
        try check(["clone", "--quiet", "--no-local", "--single-branch", "--no-tags",
                   "--separate-git-dir", workspace.gitDirectory.path,
                   repository.path, workspace.work.path], in: workspace.work.deletingLastPathComponent())
        try check(Self.scoped(workspace) + ["checkout", "--quiet", "-b", branch], in: workspace.work)
        return try head(of: workspace)
    }

    private func validateCodexWorkerLocations(_ locations: [URL]) throws {
        let temp = ["/tmp", files.temporaryDirectory.path].compactMap {
            WorktreePath.resolve($0, hops: 0, files: files).map(WorktreePath.lockKey)
        }
        for location in locations {
            guard let path = WorktreePath.resolve(location.path, hops: 0, files: files) else {
                throw CommandWorktreeError.outsideWorktree(location.path)
            }
            let key = WorktreePath.lockKey(path)
            if temp.contains(where: { key == $0 || key.hasPrefix($0 == "/" ? "/" : $0 + "/") }) {
                throw CommandWorktreeError.temporaryCodexWorkspace(location.path)
            }
        }
    }

    /// The room's current commit, read from its own git data.
    public func head(of workspace: RoomWorkspace) throws -> String {
        try check(Self.scoped(workspace) + ["rev-parse", "HEAD"], in: workspace.work).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every uncommitted change in the WIP area. A rename counts as a deleted
    /// file and an added one. Reading status leaves Git's index cache alone.
    public func changes(in workspace: RoomWorkspace) throws -> [WorktreeChange] {
        try verifyLink(workspace)
        let result = try check(Self.scoped(workspace) + ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all"],
                               in: workspace.work)
        return Self.parseStatus(result.stdout)
    }

    /// Ignored entries are absent from normal status. A nonempty ignored directory counts as one entry.
    public func ignoredFiles(in workspace: RoomWorkspace) throws -> [String] {
        try verifyLink(workspace)
        let result = try check(Self.scoped(workspace) + ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory", "-z"],
                               in: workspace.work)
        return result.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.sorted()
    }

    static func parseStatus(_ data: Data) -> [WorktreeChange] {
        let fields = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        var changes: [WorktreeChange] = []
        var index = 0
        while index < fields.count {
            let entry = fields[index]
            index += 1
            guard entry.count > 3 else { continue }
            let code = Array(entry.prefix(2)), path = String(entry.dropFirst(3))
            if code.contains("R") || code.contains("C") {
                // The source path follows as its own field.
                let source = index < fields.count ? fields[index] : ""
                index += 1
                changes.append(WorktreeChange(path: path, kind: .added))
                if code.contains("R"), !source.isEmpty { changes.append(WorktreeChange(path: source, kind: .deleted)) }
            } else if code.contains("D") {
                changes.append(WorktreeChange(path: path, kind: .deleted))
            } else if code == ["?", "?"] || code.contains("A") {
                changes.append(WorktreeChange(path: path, kind: .added))
            } else {
                changes.append(WorktreeChange(path: path, kind: .modified))
            }
        }
        return changes
    }

    /// The share of the committed file's lines this change removes: 0 for a
    /// new file, 1 for a deleted one, and 1 for a changed binary file (its
    /// lines cannot be counted, so the owner is asked).
    public func removedFraction(of path: String, in workspace: RoomWorkspace) throws -> Double {
        guard let normalized = WorktreePath.normalize(path) else { throw CommandWorktreeError.outsideWorktree(path) }
        try verifyLink(workspace)
        let scoped = Self.scoped(workspace)
        let old = try run(scoped + ["cat-file", "blob", "HEAD:\(normalized)"], in: workspace.work)
        guard old.succeeded else { return 0 } // not in HEAD: a new file
        guard files.fileExists(atPath: workspace.work.appendingPathComponent(normalized).path) else { return 1 }
        let stat = try check(scoped + ["diff", "--no-ext-diff", "--no-textconv", "--numstat", "HEAD", "--", normalized],
                             in: workspace.work).output
        let columns = stat.split(separator: "\t")
        guard columns.count >= 2 else { return 0 } // unchanged
        guard let removed = Double(columns[1]) else { return 1 } // binary
        let lines = old.stdout.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } + (old.stdout.last.map { $0 == 0x0A ? 0 : 1 } ?? 0)
        return lines == 0 ? 0 : min(1, removed / Double(lines))
    }

    /// Prepare a single immutable tree without disturbing the shared index.
    func prepareCommit(path: String, in workspace: RoomWorkspace, expectedHead: String) throws -> PreparedCommandCommit {
        try verifyLink(workspace)
        guard let requested = WorktreePath.normalize(path),
              let resolved = WorktreePath.resolveInside(requested, root: workspace.work, files: files) else {
            throw CommandWorktreeError.outsideWorktree(path)
        }
        let actual = try head(of: workspace)
        guard actual == expectedHead else { throw CommandWorktreeError.headMoved(expected: expectedHead, actual: actual) }
        let paths = try changes(in: workspace).map(\.path)
        let selected = paths.contains(requested) ? requested : resolved
        guard paths.contains(selected) else { throw CommandWorktreeError.nothingToCommit(selected) }

        let index = workspace.gitDirectory.appendingPathComponent("airoom-index-\(UUID())")
        defer { try? files.removeItem(at: index) }
        let environment = ["GIT_INDEX_FILE": index.path]
        let scoped = Self.scoped(workspace)
        func git(_ arguments: [String]) throws -> GitResult {
            try check(scoped + arguments, in: workspace.work, environment: environment)
        }
        try git(["read-tree", expectedHead])
        try git(["add", "--all", "--", selected])
        let tree = try git(["write-tree"]).output.trimmingCharacters(in: .newlines)
        let diff = ["diff-tree", "--no-commit-id", "-r", "--no-renames", "--no-ext-diff", "--no-textconv"]
        let touched = try git(diff + ["--name-only", "-z", expectedHead, tree]).stdout
            .split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard touched == [selected] else { throw CommandWorktreeError.nothingToCommit(selected) }

        let before = try git(["ls-tree", "-z", expectedHead, "--", selected]).output
        let after = try git(["ls-tree", "-z", tree, "--", selected]).output
        let change: ChangeKind = before.isEmpty ? .added : after.isEmpty ? .deleted : .modified
        let removed: Double
        switch change {
        case .added: removed = 0
        case .deleted: removed = 1
        case .modified:
            let stat = try git(diff + ["--numstat", expectedHead, tree, "--", selected]).output
            let columns = stat.split(separator: "\t")
            if columns.count >= 2, let deleted = Double(columns[1]) {
                let old = try git(["cat-file", "blob", "\(expectedHead):\(selected)"]).stdout
                let lines = old.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } + (old.last.map { $0 == 0x0A ? 0 : 1 } ?? 0)
                removed = lines == 0 ? 0 : min(1, deleted / Double(lines))
            } else {
                removed = 1
            }
        }
        return PreparedCommandCommit(path: selected, parent: expectedHead, tree: tree,
                                     snapshot: CommandApprovalSnapshot(before: before, after: after),
                                     action: .commit(path: selected, change: change, removedFraction: removed))
    }

    /// Commit the tree that was checked, without reading worktree bytes again.
    func commit(_ prepared: PreparedCommandCommit, message: String, in workspace: RoomWorkspace) throws -> String {
        try verifyLink(workspace)
        let scoped = Self.scoped(workspace)
        let identity = try identity(in: workspace.work, scoped: scoped)
        let made = try check(identity + scoped + ["commit-tree", prepared.tree, "-p", prepared.parent, "-F", "-"],
                             in: workspace.work, input: Data(message.utf8)).output.trimmingCharacters(in: .newlines)
        let updated = try run(scoped + ["update-ref", "HEAD", made, prepared.parent], in: workspace.work)
        guard updated.succeeded else {
            let actual = try head(of: workspace)
            guard actual == prepared.parent else { throw CommandWorktreeError.headMoved(expected: prepared.parent, actual: actual) }
            throw CommandWorktreeError.gitFailed(updated.stderr)
        }
        // The ref is already committed. Refresh just its index entry, leaving
        // any other staged changes alone.
        _ = try? run(scoped + ["reset", "--quiet", made, "--", prepared.path], in: workspace.work)
        return made
    }

    /// Commits one file, alone, on top of `expectedHead` (where AI Room last
    /// left the room), with the message exactly as given. Returns the new commit,
    /// after checking it is exactly that: a member committing at the same
    /// moment cannot slip a commit of its own into what AI Room records.
    @discardableResult
    public func commit(path: String, message: String, in workspace: RoomWorkspace, expectedHead: String) throws -> String {
        guard let requested = WorktreePath.normalize(path),
              let resolved = WorktreePath.resolveInside(requested, root: workspace.work, files: files) else {
            throw CommandWorktreeError.outsideWorktree(path)
        }
        let actual = try head(of: workspace)
        guard actual == expectedHead else { throw CommandWorktreeError.headMoved(expected: expectedHead, actual: actual) }
        let changed = try changes(in: workspace)
        // Git can track a changed symlink itself. Otherwise an alias refers to
        // the changed file at the path that the lock table also uses.
        let normalized = changed.contains { $0.path == requested } ? requested : resolved
        guard changed.contains(where: { $0.path == normalized }) else {
            throw CommandWorktreeError.nothingToCommit(normalized)
        }
        let scoped = Self.scoped(workspace)
        try check(scoped + ["add", "--all", "--", normalized], in: workspace.work)
        try check(try identity(in: workspace.work, scoped: scoped)
                  + scoped + ["commit", "--quiet", "--cleanup=verbatim", "-F", "-", "--", normalized],
                  in: workspace.work, input: Data(message.utf8))
        let made = try head(of: workspace)
        guard try isOwnCommit(made, parent: expectedHead, path: normalized, message: message, in: workspace) else {
            throw CommandWorktreeError.headMoved(expected: expectedHead, actual: made)
        }
        return made
    }

    /// Whether `commit` has `parent` as its only parent, changes only `path`,
    /// and carries `message`.
    private func isOwnCommit(_ commit: String, parent: String, path: String, message: String,
                             in workspace: RoomWorkspace) throws -> Bool {
        let scoped = Self.scoped(workspace)
        let parents = try check(scoped + ["rev-list", "--parents", "-n", "1", commit], in: workspace.work).output
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard parents == [commit, parent] else { return false }
        let touched = try check(scoped + ["diff-tree", "-r", "-z", "--name-only", "--no-renames", parent, commit],
                                in: workspace.work).stdout
            .split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        guard touched == [path] else { return false }
        let raw = try check(scoped + ["cat-file", "commit", commit], in: workspace.work).output
        guard let body = raw.range(of: "\n\n") else { return false }
        return raw[body.upperBound...].trimmingCharacters(in: .newlines) == message.trimmingCharacters(in: .newlines)
    }

    /// Adds `branch` to the owner's repository at `head`, the room's last
    /// commit as AI Room recorded it. Refuses when the branch already exists,
    /// even one created a moment before; the owner's FETCH_HEAD is left alone.
    public func deliver(_ workspace: RoomWorkspace, head: String, as branch: String, to repository: URL) throws {
        try Task.checkCancellation()
        let target = "refs/heads/\(branch)"
        if try run(["show-ref", "--verify", "--quiet", target], in: repository).succeeded {
            throw CommandWorktreeError.branchExists(branch)
        }
        try check(Self.scoped(workspace) + ["update-ref", Self.deliverRef, head], in: workspace.work)
        // Fetch into a ref of AI Room's own, then create the branch only if it
        // does not exist (an empty old value), so nothing of the owner's moves.
        let incoming = "\(Self.incomingRef)/\(UUID().uuidString)"
        try check(["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", workspace.gitDirectory.path,
                   "+\(Self.deliverRef):\(incoming)"], in: repository)
        defer { _ = try? run(["update-ref", "-d", incoming], in: repository) }
        let fetched = try check(["rev-parse", incoming], in: repository).output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fetched == head else { throw CommandWorktreeError.headMoved(expected: head, actual: fetched) }
        try Task.checkCancellation()
        guard try run(["update-ref", target, head, ""], in: repository).succeeded else {
            throw CommandWorktreeError.branchExists(branch)
        }
    }

    /// Moves the WIP folder and the room's git data to the Trash (or where
    /// `moveAside` puts them), after checking for uncommitted and ignored files.
    /// Deliver the branch first. Never deletes outright.
    public func retireWorkspace(_ workspace: RoomWorkspace, expectedHead: String? = nil,
                                moveAside: ((URL) throws -> Void)? = nil) throws {
        let pending = try changes(in: workspace)
        guard pending.isEmpty else { throw CommandWorktreeError.uncommittedChanges(pending.map(\.path)) }
        let ignored = try ignoredFiles(in: workspace)
        guard ignored.isEmpty else { throw CommandWorktreeError.ignoredFiles(ignored) }
        if let expectedHead {
            let actual = try head(of: workspace)
            guard expectedHead == actual else { throw CommandWorktreeError.headMoved(expected: expectedHead, actual: actual) }
        }
        let files = self.files
        let move = moveAside ?? { try files.trashItem(at: $0, resultingItemURL: nil) }
        try Task.checkCancellation()
        try move(workspace.work)
        try move(workspace.gitDirectory)
    }

    // MARK: The work area's link

    /// The WIP area's `.git` is a plain file members can edit. AI Room's own
    /// commands do not follow it, but an edited pointer means someone is
    /// tampering, so git stops here and the room shows it.
    public func verifyLink(_ workspace: RoomWorkspace) throws {
        let dotGit = workspace.work.appendingPathComponent(".git")
        let attributes = try? files.attributesOfItem(atPath: dotGit.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
              let text = try? String(contentsOf: dotGit, encoding: .utf8), text.hasPrefix("gitdir: ") else {
            throw CommandWorktreeError.worktreeLinkChanged(workspace.work.path)
        }
        let pointer = text.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
        let target = pointer.hasPrefix("/") ? pointer : workspace.work.appendingPathComponent(pointer).path
        guard let resolved = WorktreePath.resolve(target, hops: 0),
              let expected = WorktreePath.resolve(workspace.gitDirectory.path, hops: 0), resolved == expected else {
            throw CommandWorktreeError.worktreeLinkChanged(workspace.work.path)
        }
    }

    // MARK: Helpers

    /// Names the room's git data and work tree, so a `.git` pointer is never followed.
    static func scoped(_ workspace: RoomWorkspace) -> [String] {
        ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
    }

    /// The owner's own identity when git has one; otherwise a neutral one, so
    /// a commit never fails for lack of `user.email`.
    private func identity(in directory: URL, scoped: [String] = []) throws -> [String] {
        let email = try run(scoped + ["config", "user.email"], in: directory)
        return email.succeeded && !email.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : Self.fallbackIdentity
    }

    /// Appends lines to the repository's `info/exclude` unless they are there already.
    private func appendExclude(_ lines: [String], in repository: URL, skipIfEmpty: Bool) throws {
        guard !(skipIfEmpty && lines.count <= 1) else { return }
        let relative = try check(["rev-parse", "--git-path", "info/exclude"], in: repository).output
            .trimmingCharacters(in: .newlines)
        let exclude = relative.hasPrefix("/") ? URL(fileURLWithPath: relative) : repository.appendingPathComponent(relative)
        try files.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
        let missing = lines.filter { !existing.components(separatedBy: "\n").contains($0) }
        guard missing.contains(where: { !$0.hasPrefix("#") }) else { return }
        let text = (existing.isEmpty || existing.hasSuffix("\n") ? existing : existing + "\n") + missing.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: exclude, options: .atomic)
    }

    private func run(_ arguments: [String], in directory: URL, input: Data? = nil,
                     environment: [String: String] = [:]) throws -> GitResult {
        try git.run(Self.guarded + arguments, in: directory, input: input, environment: environment)
    }

    @discardableResult
    private func check(_ arguments: [String], in directory: URL, input: Data? = nil,
                       environment: [String: String] = [:]) throws -> GitResult {
        let result = try run(arguments, in: directory, input: input, environment: environment)
        guard result.succeeded else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandWorktreeError.gitFailed(detail.isEmpty ? "git \(arguments.joined(separator: " ")) (\(result.status))" : detail)
        }
        return result
    }
}
