import AIROOMFiles
import Foundation
import AIROOMGit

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
    case gitDirectoryTooLong(String)
    case gitFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noCommits(let path): return CommandFailureNote.noCommits.text(path)
        case .outsideWorktree(let path): return CommandFailureNote.outsideWorktree.text(path)
        case .nothingToCommit(let path): return CommandFailureNote.nothingToCommit.text(path)
        case .uncommittedChanges(let paths): return CommandFailureNote.uncommittedChanges.text(paths.joined(separator: "、"))
        case .ignoredFiles(let paths): return CommandRoomReplies.ignoredWorktreeNotice(paths, english: false)
        case .worktreeLinkChanged(let path): return CommandFailureNote.worktreeLinkChanged.text(path)
        case .headMoved(let expected, let actual):
            return CommandFailureNote.headMoved.text(String(expected.prefix(8)), String(actual.prefix(8)))
        case .branchExists(let branch): return CommandFailureNote.branchExists.text(branch)
        case .notRepositoryRoot(let path): return CommandFailureNote.notRepositoryRoot.text(path)
        case .invalidWithheldPath(let path): return CommandFailureNote.invalidWithheldPath.text(path)
        case .withheldPathStaged: return CommandFailureNote.withheldPathStaged.text()
        case .temporaryCodexWorkspace(let path): return CommandFailureNote.temporaryCodexWorkspace.text(path)
        case .gitDirectoryTooLong(let path): return CommandFailureNote.gitDirectoryTooLong.text(path)
        case .gitFailed(let message): return CommandFailureNote.gitFailed.text(message)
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
        // Our own branch names are plain; one from an edited save may not be.
        if PathRules.current == .windows, let name = room.branch.split(separator: "/").last,
           !PathRules.windows.isPlainName(String(name)) { return nil }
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

/// Manages a command room's separate clone and its git data. Members can
/// perform Git operations inside that clone. AI Room treats the clone's state
/// as untrusted: it names the git-dir and work-tree explicitly, disables hooks
/// and fsmonitor, checks HEAD against the recorded commit, and hands back that hash.
///
/// This instance and its `OwnerRepository` share a serial executor. Their Git
/// commands run one at a time to avoid competing for `index.lock`.
public actor CommandWorktree {
    private nonisolated let commands: CommandGit
    private let files: FileManager
    public nonisolated let ownerRepository: OwnerRepository

    public init(git: any GitRunning = GitProcessRunner(), files: FileManager = .default) {
        let commands = CommandGit(git: git)
        self.commands = commands
        self.files = files
        ownerRepository = OwnerRepository(commands: commands, files: files)
    }

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        commands.queue.asUnownedSerialExecutor()
    }

    /// Clones the owner's last commit into the WIP area, on a new branch, with
    /// the git data in `gitDirectory`. The owner's checkout, branch and
    /// uncommitted changes are not touched. Returns the starting commit.
    /// `repository` must be the top of the repository: the WIP area is
    /// ignored by a pattern anchored there.
    @discardableResult
    public func createWorkspace(_ workspace: RoomWorkspace, from repository: URL, branch: String,
                                workerExecutors: Set<Executor>) throws -> String {
        #if os(Windows)
        // Reject before changing the owner's exclude file or creating a clone.
        if let issue = CommandGit.directoryFailure(workspace.work) { throw issue }
        #endif
        if workerExecutors.contains(.codex) {
            try validateCodexWorkerLocations([repository, workspace.work, workspace.gitDirectory])
        }
        // The initializer gives both actors the same CommandGit queue. This
        // keeps validation, exclude and clone together without suspension.
        // assumeIsolated traps if the actors use different executors.
        try ownerRepository.assumeIsolated { try $0.prepareForWorkspace(in: repository) }
        try files.createDirectory(at: workspace.work.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: workspace.gitDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Through git's own transport, not a copy of the object folder: only
        // the current branch's history comes along, never the owner's other
        // branches or loose objects (a secret once staged and then unstaged).
        // Git for Windows parses a bare drive root like U:/ as a remote URL.
        try commands.check(["clone", "--quiet", "--no-local", "--single-branch", "--no-tags",
                   "--separate-git-dir", workspace.gitDirectory.path,
                   PathRules.current.native(repository.path), workspace.work.path], in: workspace.work.deletingLastPathComponent())
        try commands.check(CommandGit.scoped(workspace) + ["checkout", "--quiet", "-b", branch], in: workspace.work)
        return try head(of: workspace)
    }

    private func validateCodexWorkerLocations(_ locations: [URL]) throws {
        // Codex opens `/tmp` to every worker, and on Windows both TEMP and TMP instead.
        let shared = PathRules.current == .posix ? ["/tmp"] : ["TEMP", "TMP"].compactMap { CLIHost.environment[$0] }
        let temp = (shared + [files.temporaryDirectory.path]).compactMap {
            WorktreePath.resolve($0, hops: 0, files: files).map(WorktreePath.lockKey)
        }
        for location in locations {
            guard let path = WorktreePath.resolve(location.path, hops: 0, files: files) else {
                throw CommandWorktreeError.outsideWorktree(location.path)
            }
            let key = WorktreePath.lockKey(path)
            if temp.contains(where: { key == $0 || PathRules.current.relative(key, to: $0) != nil }) {
                throw CommandWorktreeError.temporaryCodexWorkspace(location.path)
            }
        }
    }

    /// The room's current commit, read from its own git data.
    public func head(of workspace: RoomWorkspace) throws -> String {
        try commands.check(CommandGit.scoped(workspace) + ["rev-parse", "HEAD"], in: workspace.work).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every uncommitted change in the WIP area. A rename counts as a deleted
    /// file and an added one. Reading status leaves Git's index cache alone.
    public func changes(in workspace: RoomWorkspace) throws -> [WorktreeChange] {
        try verifyLink(workspace)
        let result = try commands.check(CommandGit.scoped(workspace) + ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all"],
                               in: workspace.work)
        return Self.parseStatus(result.stdout)
    }

    /// Ignored entries are absent from normal status. A nonempty ignored directory counts as one entry.
    public func ignoredFiles(in workspace: RoomWorkspace) throws -> [String] {
        try verifyLink(workspace)
        let result = try commands.check(CommandGit.scoped(workspace) + ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory", "-z"],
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
        let scoped = CommandGit.scoped(workspace)
        let old = try commands.run(scoped + ["cat-file", "blob", "HEAD:\(normalized)"], in: workspace.work)
        guard old.succeeded else { return 0 } // not in HEAD: a new file
        guard files.fileExists(atPath: workspace.work.appendingPathComponent(normalized).path) else { return 1 }
        let stat = try commands.check(scoped + ["diff", "--no-ext-diff", "--no-textconv", "--numstat", "HEAD", "--", normalized],
                             in: workspace.work).output
        let columns = stat.split(separator: "\t")
        guard columns.count >= 2 else { return 0 } // unchanged
        guard let removed = Double(columns[1]) else { return 1 } // binary
        let lines = old.stdout.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } + (old.stdout.last.map { $0 == 0x0A ? 0 : 1 } ?? 0)
        return lines == 0 ? 0 : min(1, removed / Double(lines))
    }

    /// The changed path, as Git spells it. Git can track a changed link itself.
    ///
    /// Git for Windows looks inside junctions, so there it can list one file twice,
    /// and only the place it lands is locked and may be committed. Its index may
    /// also spell that place in another case than the disk.
    private static func selected(_ requested: String, landing: String, among changed: [String]) -> String {
        guard PathRules.current == .windows else { return changed.contains(requested) ? requested : landing }
        let key = WorktreePath.lockKey(landing)
        return changed.contains(landing) ? landing : changed.first { WorktreePath.lockKey($0) == key } ?? landing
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
        let selected = Self.selected(requested, landing: resolved, among: paths)
        guard paths.contains(selected) else { throw CommandWorktreeError.nothingToCommit(selected) }

        let index = workspace.gitDirectory.appendingPathComponent("airoom-index-\(UUID())")
        defer { try? files.removeItem(at: index) }
        let environment = ["GIT_INDEX_FILE": index.path]
        let scoped = CommandGit.scoped(workspace)
        func git(_ arguments: [String]) throws -> GitResult {
            try commands.check(scoped + arguments, in: workspace.work, environment: environment)
        }
        _ = try git(["read-tree", expectedHead])
        _ = try git(["add", "--all", "--", selected])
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
        let scoped = CommandGit.scoped(workspace)
        let identity = try commands.identity(in: workspace.work, scoped: scoped)
        let made = try commands.check(identity + scoped + ["commit-tree", prepared.tree, "-p", prepared.parent, "-F", "-"],
                             in: workspace.work, input: Data(message.utf8)).output.trimmingCharacters(in: .newlines)
        let updated = try commands.run(scoped + ["update-ref", "HEAD", made, prepared.parent], in: workspace.work)
        guard updated.succeeded else {
            let actual = try head(of: workspace)
            guard actual == prepared.parent else { throw CommandWorktreeError.headMoved(expected: prepared.parent, actual: actual) }
            throw CommandWorktreeError.gitFailed(updated.stderr)
        }
        // The ref is already committed. Refresh just its index entry, leaving
        // any other staged changes alone.
        _ = try? commands.run(scoped + ["reset", "--quiet", made, "--", prepared.path], in: workspace.work)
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
        let normalized = Self.selected(requested, landing: resolved, among: changed.map(\.path))
        guard changed.contains(where: { $0.path == normalized }) else {
            throw CommandWorktreeError.nothingToCommit(normalized)
        }
        let scoped = CommandGit.scoped(workspace)
        try commands.check(scoped + ["add", "--all", "--", normalized], in: workspace.work)
        try commands.check(try commands.identity(in: workspace.work, scoped: scoped)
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
        let scoped = CommandGit.scoped(workspace)
        let parents = try commands.check(scoped + ["rev-list", "--parents", "-n", "1", commit], in: workspace.work).output
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard parents == [commit, parent] else { return false }
        let touched = try commands.check(scoped + ["diff-tree", "-r", "-z", "--name-only", "--no-renames", parent, commit],
                                in: workspace.work).stdout
            .split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        guard touched == [path] else { return false }
        let raw = try commands.check(scoped + ["cat-file", "commit", commit], in: workspace.work).output
        guard let body = raw.range(of: "\n\n") else { return false }
        return raw[body.upperBound...].trimmingCharacters(in: .newlines) == message.trimmingCharacters(in: .newlines)
    }

    func deliveredBranch(in owner: URL, branch: String, head: String) throws -> DeliveredBranch {
        try DeliveredBranch(owner: owner, branch: branch, head: head, commands: commands)
    }

    #if os(Windows)
    /// Git has a working-directory limit independent of the recycling policy.
    func checkDeliveryDirectory(_ workspace: RoomWorkspace) throws {
        if let issue = CommandGit.directoryFailure(workspace.work) { throw issue }
    }

    /// No .git pointer is available after the owner moved the worktree.
    /// Require the recorded directory, the exact private tip and a clean index.
    /// All Git reads use the owner's existing folder as their working directory.
    func checkRemainingGitData(_ workspace: RoomWorkspace, receipt: WorktreeMoveReceipt, keptBy: DeliveredBranch) throws {
        guard try receipt.isAbsent(workspace) else { throw CommandDeliveryError.planChanged }
        let owner = keptBy.owner, head = keptBy.head
        let args = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(owner.path)"]
        let ref = "refs/heads/\(keptBy.branch)"
        func read(_ arguments: [String]) throws -> String {
            try commands.check(arguments, in: owner).output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard try read(args + ["symbolic-ref", "HEAD"]) == ref,
              try read(args + ["rev-parse", "--verify", "HEAD"]) == head,
              try commands.run(args + ["diff", "--cached", "--quiet", "--no-ext-diff", "--no-textconv", head, "--"],
                               in: owner).succeeded else { throw CommandDeliveryError.planChanged }
    }

    func retryRetirement(_ workspace: RoomWorkspace, receipt: WorktreeMoveReceipt?, keptBy: DeliveredBranch,
                         moveAside: (@Sendable (URL) throws -> Void)?) throws {
        guard let receipt else {
            return try retireWorkspace(workspace, expectedHead: keptBy.head, moveAside: moveAside) {
                try keptBy.recheck(using: commands)
            }
        }
        try checkRemainingGitData(workspace, receipt: receipt, keptBy: keptBy)
        try keptBy.recheck(using: commands)
        try Task.checkCancellation()
        guard try receipt.isAbsent(workspace) else { throw CommandDeliveryError.planChanged }
        if let moveAside { try moveAside(workspace.gitDirectory) }
        else {
            try WindowsRoomRetirement(workspace).finishGitOnly {
                try checkRemainingGitData(workspace, receipt: receipt, keptBy: keptBy)
                try keptBy.recheck(using: commands)
                guard try receipt.isAbsent(workspace) else { throw CommandDeliveryError.planChanged }
            }
        }
    }
    #endif

    /// Moves the WIP folder and the room's git data to the Trash (or where
    /// `moveAside` puts them), after checking for uncommitted and ignored files.
    /// Deliver the branch first. Never deletes outright.
    public func retireWorkspace(_ workspace: RoomWorkspace, expectedHead: String? = nil,
                                moveAside: ((URL) throws -> Void)? = nil) throws {
        try retireWorkspace(workspace, expectedHead: expectedHead, moveAside: moveAside, beforeMove: {})
    }

    private func retireWorkspace(_ workspace: RoomWorkspace, expectedHead: String?,
                                 moveAside: ((URL) throws -> Void)?, beforeMove: () throws -> Void) throws {
        #if os(Windows)
        try checkDeliveryDirectory(workspace)
        #endif
        let pending = try changes(in: workspace)
        guard pending.isEmpty else { throw CommandWorktreeError.uncommittedChanges(pending.map(\.path)) }
        let ignored = try ignoredFiles(in: workspace)
        guard ignored.isEmpty else { throw CommandWorktreeError.ignoredFiles(ignored) }
        if let expectedHead {
            let actual = try head(of: workspace)
            guard expectedHead == actual else { throw CommandWorktreeError.headMoved(expected: expectedHead, actual: actual) }
        }
        try Task.checkCancellation()
        #if os(Windows)
        guard let move = moveAside else {
            return try WindowsRoomRetirement(workspace).retire(beforeMove: beforeMove)
        }
        #else
        let bin = SystemTrash(manager: files)
        let move = moveAside ?? { _ = try bin.move($0) }
        #endif
        try beforeMove()
        try Task.checkCancellation()
        try move(workspace.work)
        do { try move(workspace.gitDirectory) }
        catch {
            #if os(Windows)
            // The shell cannot move two roots atomically. A refusal after
            // preflight requires restoring the work folder before another review.
            if let refusal = error as? RecycleFailure {
                throw PartialRetirement(work: PathRules.windows.native(workspace.work.path), refusal: refusal)
            }
            #endif
            throw error
        }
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
        let target = PathRules.current.isAbsolute(pointer) ? pointer : workspace.work.appendingPathComponent(pointer).path
        guard let expected = WorktreePath.resolve(workspace.gitDirectory.path, hops: 0),
              [workspace.gitDirectory.path, expected].contains(where: { PathRules.current.haveSameRoot(target, $0) }),
              let resolved = WorktreePath.resolve(target, hops: 0), resolved == expected else {
            throw CommandWorktreeError.worktreeLinkChanged(workspace.work.path)
        }
    }
}
