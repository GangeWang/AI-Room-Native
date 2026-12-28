import Foundation
import AIROOMGit

/// One of the room's commits, as the owner reviews it before delivery.
public struct CommandDeliveryCommit: Equatable, Sendable {
    public var hash: String
    public var subject: String
    /// The `AIROOM-Member` trailer: who made it.
    public var member: String

    public init(hash: String, subject: String, member: String) {
        self.hash = hash
        self.subject = subject
        self.member = member
    }
}

/// What delivering a room would hand back, for the owner to look over first.
public struct CommandDeliveryPlan: Equatable, Sendable {
    public var branch: String
    public var head: String
    /// The commit the room started from (the newest one not made by the room).
    public var base: String
    /// The room's commits, newest first.
    public var commits: [CommandDeliveryCommit]
    /// Files the branch changes against `base`.
    public var files: [String]
    /// Changes still uncommitted in the WIP area. They are not delivered, and
    /// the WIP area is kept while they are there.
    public var uncommitted: [String]
    /// All ignored entries, with nonempty ignored directories grouped. Used to recheck the approved preview.
    public var ignored: [String]
    /// The destinations Git will use when pushing to `origin`.
    public var pushDestinations: [String]
    public var remote: String? { pushDestinations.first }
    /// The current commit of the same-named branch in the owner's repository, if it exists.
    public var localBranchHead: String?
    public var branchExists: Bool { localBranchHead != nil }
    /// `gh` was found and `origin` is on GitHub.
    public var canOpenPullRequest: Bool
    /// No remote steps are offered when only local recycling is pending.
    package var cleanupOnly = false
    var movedWorktree: WorktreeMoveReceipt?
    package var gitDataOnly: Bool { movedWorktree != nil }
}

/// Recorded once the branch is in the owner's repository. Includes the result of any remote steps.
public struct CommandDeliveryOutcome: Codable, Equatable, Sendable {
    public var branch: String
    public var head: String
    public var pushed: Bool
    /// The owner's choices, absent on deliveries saved before they were recorded.
    public var pushRequested: Bool?
    public var pullRequestRequested: Bool?
    public var pullRequestURL: String?
    /// GitHub's page to open a pull request by hand, when one was not opened.
    public var compareURL: String?
    /// The room's local cleanup finished. The owner may have moved the worktree separately.
    public var retired: Bool
    /// Absent in older saves. A cleanup retry needs a completed hand-back.
    package var recyclePending: Bool?
    var worktreeMove: WorktreeMoveReceipt?
    /// Steps that did not happen, in the owner's words.
    public var problems: [String]
    public var at: Date

    public init(branch: String, head: String, pushed: Bool = false, pullRequestURL: String? = nil, compareURL: String? = nil,
                retired: Bool = false, problems: [String] = [], at: Date = .now,
                pushRequested: Bool? = nil, pullRequestRequested: Bool? = nil) {
        self.branch = branch
        self.head = head
        self.pushed = pushed
        self.pushRequested = pushRequested
        self.pullRequestRequested = pullRequestRequested
        self.pullRequestURL = pullRequestURL
        self.compareURL = compareURL
        self.retired = retired
        self.problems = problems
        self.at = at
    }
}

public enum CommandDeliveryError: Error, LocalizedError, Equatable {
    case nothingToDeliver
    case notStarted
    case planChanged
    case busy

    public var errorDescription: String? {
        switch self {
        case .nothingToDeliver: return CommandFailureNote.nothingToDeliver.text()
        case .notStarted: return CommandFailureNote.notStarted.text()
        case .planChanged: return CommandFailureNote.planChanged.text()
        case .busy: return CommandFailureNote.busy.text()
        }
    }
}

/// Opens a pull request. The real one is GitHub's `gh`; tests use a stand-in.
public protocol PullRequestOpening: Sendable {
    var isAvailable: Bool { get }
    /// Opens a pull request for `branch` from the repository at `directory` and returns its URL.
    func open(branch: String, title: String, body: String, repository: String?, in directory: URL) throws -> String
}

/// GitHub's own CLI, run with its prompts off. AI Room never sees the token: `gh` reads its own login.
public struct GitHubCLI: PullRequestOpening {
    public static let searchPaths = GitHubProcess.searchPaths
    private let executable: URL?

    public init() { self.init(executable: GitHubProcess.find()) }

    public init(executable: URL?) {
        self.executable = executable
    }

    public var isAvailable: Bool { executable != nil }

    public func open(branch: String, title: String, body: String, repository: String?, in directory: URL) throws -> String {
        guard let executable else { throw CommandWorktreeError.gitFailed("gh was not found") }
        guard let repository else { throw CommandDeliveryError.planChanged }
        let runner = GitHubProcess.runner(executable)
        let result = try runner.run(["pr", "create", "--repo", "github.com/\(repository)", "--head", branch,
                                     "--title", title, "--body-file", "-"],
                                    in: directory, input: Data(body.utf8))
        guard result.succeeded else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandWorktreeError.gitFailed(detail.isEmpty ? "gh pr create (\(result.status))" : detail)
        }
        let url = result.output.split(separator: "\n").last { $0.hasPrefix("https://") }
        return url.map(String.init) ?? result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The end of a command room: hand its branch back to the owner's
/// repository, push it, open a pull request, and move the WIP area to the
/// Trash. Every step runs only when the owner asks for it; nothing here
/// touches the owner's other branches or merges anything.
public actor CommandRoomDelivery {
    private let worktree: CommandWorktree
    private let git: any GitRunning
    private let pullRequests: any PullRequestOpening

    public init(worktree: CommandWorktree = CommandWorktree(),
                git: any GitRunning = GitProcessRunner(passing: GitProcessRunner.passedEnvironment + ["SSH_AUTH_SOCK"]),
                pullRequests: any PullRequestOpening = GitHubCLI()) {
        self.worktree = worktree
        self.git = git
        self.pullRequests = pullRequests
    }

    public func plan(for room: CommandRoom, workspace: RoomWorkspace) async throws -> CommandDeliveryPlan {
        try await makePlan(for: room, workspace: workspace, confirmHead: true)
    }

    /// A running room may make a new commit while this is on screen.
    /// Use the room's last recorded commit here and verify the current HEAD on confirmation.
    public func preview(for room: CommandRoom, workspace: RoomWorkspace) async throws -> CommandDeliveryPlan {
        try await makePlan(for: room, workspace: workspace, confirmHead: false)
    }

    private func makePlan(for room: CommandRoom, workspace: RoomWorkspace, confirmHead: Bool) async throws -> CommandDeliveryPlan {
        guard !room.branch.isEmpty, let head = room.head else { throw CommandDeliveryError.notStarted }
        let repository = URL(fileURLWithPath: room.folder, isDirectory: true)
        let cleanup = room.isRetryingRecycle
        var moved: WorktreeMoveReceipt?
        #if os(Windows)
        if cleanup, let receipt = room.delivery?.worktreeMove, try receipt.isAbsent(workspace) {
            try await worktree.checkRemainingGitData(workspace, receipt: receipt, owner: repository, branch: room.branch, head: head)
            moved = receipt
        } else {
            try await worktree.checkDeliveryDirectory(workspace)
        }
        #endif
        if moved == nil {
            try await worktree.verifyLink(workspace)
            if confirmHead {
                let actual = try await worktree.head(of: workspace)
                guard actual == head else { throw CommandWorktreeError.headMoved(expected: head, actual: actual) }
            }
        }
        // For a manually moved tree, show the exact commits handed back to
        // the owner. Never try to locate a new working folder by name.
        let folder = moved == nil ? workspace.work : repository
        let scoped = moved == nil ? CommandGit.scoped(workspace) : []
        let (commits, base) = try roomCommits(room.id, head: head, in: folder, scoped: scoped)
        let files = base.isEmpty ? [] : try check(scoped
            + ["diff", "--no-ext-diff", "--no-textconv", "--name-only", base, head], in: folder)
            .output.split(separator: "\n").map(String.init)
        let uncommitted = moved == nil ? try await worktree.changes(in: workspace).map(\.path) : []
        let ignored = moved == nil ? try await worktree.ignoredFiles(in: workspace) : []
        let local = try run(["rev-parse", "--verify", "--quiet", "refs/heads/\(room.branch)"], in: repository)
        let localHead = local.succeeded ? local.output.trimmingCharacters(in: .newlines) : nil
        // The owner's ref may have moved or disappeared since the push. A
        // cleanup cannot recreate it, and a missing ref is not a name clash.
        if cleanup, localHead != head { throw CommandDeliveryError.planChanged }
        let destinations = cleanup ? [] : try pushDestinations(in: repository)
        return CommandDeliveryPlan(branch: room.branch, head: head, base: base, commits: commits, files: files,
                                   uncommitted: uncommitted, ignored: ignored, pushDestinations: destinations, localBranchHead: localHead,
                                   canOpenPullRequest: !cleanup && pullRequests.isAvailable && destinations.first.flatMap(Self.gitHubRepository) != nil,
                                   cleanupOnly: cleanup, movedWorktree: moved)
    }

    /// Hands the branch back, then pushes, opens the pull request and retires
    /// the WIP area as asked. A step that fails is recorded and the rest that
    /// do not depend on it still run. Throws only when the branch itself
    /// cannot be handed back.
    public func deliver(_ room: CommandRoom, workspace: RoomWorkspace, approved: CommandDeliveryPlan, push: Bool, openPullRequest: Bool,
                        title: String, body: String, retire: Bool = true,
                        english: Bool = false, moveAside: (@Sendable (URL) throws -> Void)? = nil,
                        now: Date = .now) async throws -> CommandDeliveryOutcome {
        try Task.checkCancellation()
        let plan = try await plan(for: room, workspace: workspace)
        try Task.checkCancellation()
        guard plan == approved else { throw CommandDeliveryError.planChanged }
        guard !plan.commits.isEmpty else { throw CommandDeliveryError.nothingToDeliver }
        #if os(Windows)
        if plan.cleanupOnly {
            guard !push, !openPullRequest, retire, plan.localBranchHead == plan.head,
                  var previous = room.delivery else { throw CommandDeliveryError.planChanged }
            // A new preview and the same local branch are required. Do not repeat
            // the push, create a PR, or overwrite the original delivery record.
            if let receipt = plan.movedWorktree {
                try await worktree.retireRemainingGitData(workspace, receipt: receipt,
                    owner: URL(fileURLWithPath: room.folder, isDirectory: true), branch: plan.branch, head: plan.head,
                    moveAside: moveAside)
            } else {
                try await worktree.retireWorkspace(workspace, expectedHead: plan.head, moveAside: moveAside)
            }
            previous.retired = true
            previous.recyclePending = nil
            previous.worktreeMove = nil
            while let last = previous.problems.last, CommandLogText.isRecycleNotice(last) {
                previous.problems.removeLast()
            }
            return previous
        }
        if room.delivery?.pushed == true { throw CommandDeliveryError.notStarted }
        #endif
        let repository = URL(fileURLWithPath: room.folder, isDirectory: true)
        var outcome = CommandDeliveryOutcome(branch: plan.branch, head: plan.head, at: now,
                                             pushRequested: push, pullRequestRequested: push && openPullRequest)
        func stopped() -> CommandDeliveryOutcome {
            outcome.problems.append(CommandLogText.deliveryStopped.text(english: english))
            return outcome
        }
        if push, try pushDestinations(in: repository) != plan.pushDestinations { throw CommandDeliveryError.planChanged }
        try Task.checkCancellation()
        if let existing = plan.localBranchHead {
            // A previous local delivery can be retried only at the same commit.
            guard existing == plan.head else { throw CommandWorktreeError.branchExists(plan.branch) }
            let current = try run(["rev-parse", "--verify", "--quiet", "refs/heads/\(plan.branch)"], in: repository)
            guard current.succeeded, current.output.trimmingCharacters(in: .newlines) == existing else {
                throw CommandDeliveryError.planChanged
            }
        } else {
            do {
                try await worktree.ownerRepository.deliver(workspace, head: plan.head, as: plan.branch, to: repository)
            } catch CommandWorktreeError.branchExists {
                throw CommandDeliveryError.planChanged
            }
        }
        if Task.isCancelled { return stopped() }
        if push {
            if plan.remote == nil {
                outcome.problems.append(CommandLogText.noOrigin.text(english: english))
            } else {
                do {
                    // A configuration change after the local hand-back must not be reported as a push.
                    guard try pushDestinations(in: repository) == plan.pushDestinations else { throw CommandDeliveryError.planChanged }
                    if Task.isCancelled { return stopped() }
                    try check(["push", "origin", "\(plan.head):refs/heads/\(plan.branch)"], in: repository)
                    outcome.pushed = true
                    if let remote = plan.remote { outcome.compareURL = Self.compareURL(remote: remote, branch: plan.branch) }
                    if Task.isCancelled { return stopped() }
                    do {
                        try check(["branch", "--set-upstream-to=origin/\(plan.branch)", plan.branch], in: repository)
                    } catch {
                        outcome.problems.append(CommandLogText.upstreamFailed.text(error.localizedDescription, english: english))
                    }
                } catch {
                    outcome.problems.append(CommandLogText.pushFailed.text(error.localizedDescription, english: english))
                }
            }
        }
        if Task.isCancelled { return stopped() }
        if outcome.pushed, let remote = plan.remote {
            if openPullRequest {
                if pullRequests.isAvailable {
                    do {
                        outcome.pullRequestURL = try pullRequests.open(branch: plan.branch, title: title, body: body,
                                                                      repository: Self.gitHubRepository(remote), in: repository)
                    } catch {
                        outcome.problems.append(CommandLogText.pullRequestFailed.text(error.localizedDescription, english: english))
                    }
                } else {
                    outcome.problems.append(CommandLogText.noGitHubTool.text(english: english))
                }
            }
        }
        if Task.isCancelled { return stopped() }
        if retire {
            if !plan.uncommitted.isEmpty {
                let paths = plan.uncommitted.joined(separator: english ? ", " : "、")
                outcome.problems.append(CommandLogText.keptWithChanges.text(paths, english: english))
            }
            if !plan.ignored.isEmpty {
                outcome.problems.append(CommandRoomReplies.ignoredWorktreeNotice(plan.ignored, english: english))
            }
            if push && !outcome.pushed {
                outcome.problems.append(CommandLogText.keptForRetry.text(english: english))
            } else if plan.uncommitted.isEmpty, plan.ignored.isEmpty {
                do {
                    try await worktree.retireWorkspace(workspace, expectedHead: plan.head, moveAside: moveAside)
                    outcome.retired = true
                } catch is CancellationError {
                    return stopped()
                } catch CommandWorktreeError.ignoredFiles(let paths) {
                    outcome.problems.append(CommandRoomReplies.ignoredWorktreeNotice(paths, english: english))
                } catch {
                    #if os(Windows)
                    if outcome.recordRefusal(error, workspace: workspace, english: english) != nil { return outcome }
                    #endif
                    outcome.problems.append(CommandLogText.retireFailed.text(error.localizedDescription, english: english))
                }
            }
        }
        return outcome
    }

    /// A starting point for the pull request's description; the owner edits it before anything is sent.
    public static func pullRequestBody(goal: String, commits: [CommandDeliveryCommit], english: Bool) -> String {
        let list = commits.reversed().map { "- \($0.subject)" + ($0.member.isEmpty ? "" : " (\($0.member))") }
        return (english ? "## Goal\n\n" : "## 目標\n\n") + goal.trimmingCharacters(in: .whitespacesAndNewlines)
            + (english ? "\n\n## Commits\n\n" : "\n\n## Commit\n\n") + list.joined(separator: "\n")
            + (english ? "\n\nMade in an AI Room command room." : "\n\n由 AI Room 指揮室完成。")
    }

    // MARK: Reading the room's history

    /// The room's own commits (they carry its `AIROOM-Room` trailer), newest
    /// first, and the first commit that is not one of them.
    private func roomCommits(_ room: UUID, head: String, in directory: URL, scoped: [String]) throws -> ([CommandDeliveryCommit], String) {
        let pageSize = 64
        var commits: [CommandDeliveryCommit] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page = try check(scoped + ["log", "--max-count=\(pageSize)", "--skip=\(offset)", "--format=%H%x1f%s%x1f%B%x1e", head],
                                 in: directory).output.trimmingCharacters(in: .newlines)
            let records = page.split(separator: "\u{1e}")
            for record in records {
                let fields = record.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\u{1f}", maxSplits: 2,
                                                                                        omittingEmptySubsequences: false)
                guard fields.count == 3 else { continue }
                let trailers = Self.trailers(String(fields[2]))
                guard trailers["AIROOM-Room"]?.lowercased() == room.uuidString.lowercased() else {
                    return (commits, String(fields[0]))
                }
                commits.append(CommandDeliveryCommit(hash: String(fields[0]), subject: String(fields[1]), member: trailers["AIROOM-Member"] ?? ""))
            }
            if records.count < pageSize { return (commits, "") }
            offset += pageSize
        }
    }

    static func trailers(_ message: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in message.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":"), line.hasPrefix("AIROOM-") else { continue }
            found[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return found
    }

    // MARK: GitHub

    /// `owner/name` for a GitHub remote in any of its usual spellings.
    static func gitHubRepository(_ remote: String) -> String? {
        var path: Substring
        if remote.hasPrefix("git@github.com:") {
            path = remote.dropFirst("git@github.com:".count)
        } else if let url = URL(string: remote), url.host?.lowercased() == "github.com" {
            path = Substring(url.path.drop { $0 == "/" })
        } else {
            return nil
        }
        if path.hasSuffix(".git") { path = path.dropLast(4) }
        if path.hasSuffix("/") { path = path.dropLast() }
        let parts = path.split(separator: "/")
        return parts.count == 2 ? parts.joined(separator: "/") : nil
    }

    static func compareURL(remote: String, branch: String) -> String? {
        guard let repository = gitHubRepository(remote),
              let escaped = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return "https://github.com/\(repository)/compare/\(escaped)?expand=1"
    }

    // MARK: Git

    private func pushDestinations(in repository: URL) throws -> [String] {
        let result = try run(["remote", "get-url", "--push", "--all", "origin"], in: repository)
        return result.succeeded ? result.output.split(separator: "\n").map(String.init) : []
    }

    private func run(_ arguments: [String], in directory: URL) throws -> GitResult {
        try git.run(CommandGit.checkedArguments(arguments, in: directory), in: directory, input: nil)
    }

    @discardableResult
    private func check(_ arguments: [String], in directory: URL) throws -> GitResult {
        let result = try run(arguments, in: directory)
        guard result.succeeded else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandWorktreeError.gitFailed(detail.isEmpty ? "git \(arguments.joined(separator: " ")) (\(result.status))" : detail)
        }
        return result
    }
}
