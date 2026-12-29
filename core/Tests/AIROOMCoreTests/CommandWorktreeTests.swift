import Foundation
import XCTest
@testable import AIROOMCore

/// Scripted git: answers by the first matching rule, records every call.
final class FakeGitRunner: GitRunning, @unchecked Sendable {
    struct Call: Equatable { var arguments: [String]; var input: String? }
    private let lock = NSLock()
    private var rules: [(match: ([String]) -> Bool, result: GitResult)] = []
    private(set) var calls: [Call] = []

    func on(_ match: @escaping ([String]) -> Bool, _ result: GitResult) { rules.append((match, result)) }

    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
        lock.lock(); defer { lock.unlock() }
        calls.append(Call(arguments: arguments, input: input.map { String(decoding: $0, as: UTF8.self) }))
        return rules.first { $0.match(arguments) }?.result ?? GitResult(status: 0)
    }
}

final class CommandWorktreeTests: XCTestCase {
    private var made: [URL] = []

    override func tearDown() {
        made.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// A WIP folder whose `.git` pointer names the room's git data, as a clone leaves it.
    private func workspace() throws -> RoomWorkspace {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("airoom-wip-\(UUID().uuidString)")
        made.append(base)
        let room = RoomWorkspace(work: base.appendingPathComponent("project/.airoom-wip/x"),
                                 gitDirectory: base.appendingPathComponent("support/rooms/x/git"))
        try fm.createDirectory(at: room.work, withIntermediateDirectories: true)
        try fm.createDirectory(at: room.gitDirectory, withIntermediateDirectories: true)
        try Data("gitdir: \(room.gitDirectory.path)\n".utf8).write(to: room.work.appendingPathComponent(".git"))
        return room
    }

    private func isHead(_ arguments: [String]) -> Bool { arguments.suffix(2) == ["rev-parse", "HEAD"] }
    private func isStatus(_ arguments: [String]) -> Bool { arguments.contains("status") }

    /// Answers for the check after a commit: `made` on top of `parent`, touching `path`, with `message`.
    private func scriptOwnCommit(_ git: FakeGitRunner, made: String, parent: String, path: String, message: String) {
        git.on({ $0.contains("rev-list") }, GitResult(status: 0, stdout: Data("\(made) \(parent)\n".utf8)))
        git.on({ $0.contains("diff-tree") }, GitResult(status: 0, stdout: Data("\(path)\0".utf8)))
        git.on({ $0.contains("cat-file") }, GitResult(status: 0, stdout: Data("tree t\nparent \(parent)\n\n\(message)\n".utf8)))
    }

    func testStatusParsingHandlesSpacesRenamesAndUntrackedFiles() {
        let raw = " M notes.md\0?? new file.txt\0 D gone.txt\0R  moved.txt\0old.txt\0A  staged.txt\0UU both.txt\0"
        XCTAssertEqual(CommandWorktree.parseStatus(Data(raw.utf8)), [
            WorktreeChange(path: "notes.md", kind: .modified),
            WorktreeChange(path: "new file.txt", kind: .added),
            WorktreeChange(path: "gone.txt", kind: .deleted),
            WorktreeChange(path: "moved.txt", kind: .added),
            WorktreeChange(path: "old.txt", kind: .deleted),
            WorktreeChange(path: "staged.txt", kind: .added),
            WorktreeChange(path: "both.txt", kind: .modified),
        ])
        XCTAssertEqual(CommandWorktree.parseStatus(Data()), [])
    }

    func testBranchNamesAndWorkFoldersAreSafe() {
        let date = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 4, hour: 12).date!
        XCTAssertEqual(OwnerRepository.branchName(title: "Write notes.md!", date: date), "command-room/20261204-write-notes-md")
        XCTAssertEqual(OwnerRepository.branchName(title: "重構驗收", date: date), "command-room/20261204-room")
        XCTAssertEqual(OwnerRepository.branchName(title: "  --Fix   the  bug--  ", date: date), "command-room/20261204-fix-the-bug")
        let long = OwnerRepository.branchName(title: String(repeating: "abc ", count: 30), date: date)
        XCTAssertLessThanOrEqual(long.count, "command-room/20261204-".count + 40)
        XCTAssertFalse(long.hasSuffix("-"))
        XCTAssertEqual(RoomWorkspace.workFolder(in: URL(fileURLWithPath: "/p"), branch: "command-room/20261204-notes").path,
                       "/p/.airoom-wip/20261204-notes")
    }

    func testExcludePatternsMatchExactlyOnePath() {
        XCTAssertEqual(OwnerRepository.excludePattern(".env"), "/.env")
        XCTAssertEqual(OwnerRepository.excludePattern("keys/id [1]*.pem"), "/keys/id \\[1\\]\\*.pem")
        XCTAssertEqual(OwnerRepository.excludePattern("#notes!"), "/\\#notes\\!")
        XCTAssertEqual(OwnerRepository.excludePattern("trailing "), "/trailing\\ ")
    }

    func testEveryGitCommandIsGuardedAndCommitsNameTheRoomsOwnGitData() async throws {
        let git = FakeGitRunner()
        git.on({ $0.suffix(2) == ["config", "user.email"] }, GitResult(status: 1))
        git.on(isHead, GitResult(status: 0, stdout: Data("abc\n".utf8)))
        git.on(isStatus, GitResult(status: 0, stdout: Data("?? a.txt\0".utf8)))
        scriptOwnCommit(git, made: "abc", parent: "abc", path: "a.txt", message: "# kept\nAdd a")
        let room = try workspace()
        _ = try await CommandWorktree(git: git).commit(path: "a.txt", message: "# kept\nAdd a", in: room, expectedHead: "abc")
        XCTAssertFalse(git.calls.isEmpty)
        for call in git.calls {
            XCTAssertEqual(Array(call.arguments.prefix(CommandGit.guarded.count)), CommandGit.guarded, "\(call.arguments)")
        }
        let commit = try XCTUnwrap(git.calls.first { $0.arguments.contains("commit") })
        XCTAssertTrue(commit.arguments.contains("--git-dir=\(room.gitDirectory.path)"), "A .git pointer is never followed.")
        XCTAssertTrue(commit.arguments.contains("--work-tree=\(room.work.path)"))
        XCTAssertTrue(commit.arguments.contains("user.email=airoom@localhost"))
        XCTAssertTrue(commit.arguments.contains("--cleanup=verbatim"))
        XCTAssertEqual(Array(commit.arguments.suffix(2)), ["--", "a.txt"], "Only that one file is committed.")
        XCTAssertEqual(commit.input, "# kept\nAdd a")

        let configured = FakeGitRunner()
        configured.on({ $0.suffix(2) == ["config", "user.email"] }, GitResult(status: 0, stdout: Data("me@example.com\n".utf8)))
        configured.on(isHead, GitResult(status: 0, stdout: Data("abc\n".utf8)))
        configured.on(isStatus, GitResult(status: 0, stdout: Data("?? a.txt\0".utf8)))
        scriptOwnCommit(configured, made: "abc", parent: "abc", path: "a.txt", message: "m")
        _ = try await CommandWorktree(git: configured).commit(path: "a.txt", message: "m", in: room, expectedHead: "abc")
        let own = try XCTUnwrap(configured.calls.first { $0.arguments.contains("commit") })
        XCTAssertFalse(own.arguments.contains { $0.hasPrefix("user.") }, "The owner's own identity is used.")
    }

    func testOwnerAndRoomCommandsKeepTheGuardedArgumentsAndOrder() async throws {
        let room = try workspace()
        let repository = room.work.deletingLastPathComponent().deletingLastPathComponent()
        let git = FakeGitRunner()
        git.on({ $0.contains("--show-toplevel") }, GitResult(status: 0, stdout: Data("\(repository.path)\n".utf8)))
        git.on({ $0.contains("--git-path") }, GitResult(status: 0, stdout: Data("info/exclude\n".utf8)))
        git.on({ $0.contains("ls-files") }, GitResult(status: 0, stdout: Data("readme.md\0".utf8)))
        git.on({ $0.contains("write-tree") }, GitResult(status: 0, stdout: Data("tree\n".utf8)))
        git.on({ $0.contains("config") }, GitResult(status: 1))
        git.on({ $0.contains("commit-tree") }, GitResult(status: 0, stdout: Data("abc\n".utf8)))
        git.on(isHead, GitResult(status: 0, stdout: Data("abc\n".utf8)))
        let worktree = CommandWorktree(git: git)

        try await worktree.ownerRepository.initializeRepository(at: repository, excluding: [])
        let branch = "command-room/x"
        _ = try await worktree.createWorkspace(room, from: repository, branch: branch, workerExecutors: [.claude])

        #if os(Windows)
        let cloneSource = repository.path.replacingOccurrences(of: "/", with: "\\")
        let guarded = ["--literal-pathspecs", "-c", "core.hooksPath=|", "-c", "core.fsmonitor=false",
                       "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", "-c", "core.longpaths=true", "-c", "core.protectNTFS=true"]
        #else
        let cloneSource = repository.path
        let guarded = ["--literal-pathspecs", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                       "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"]
        #endif
        let scoped = ["--git-dir=\(room.gitDirectory.path)", "--work-tree=\(room.work.path)"]
        let expected = [
            ["init", "--quiet"],
            ["ls-files", "--others", "--exclude-standard", "-z"],
            ["add", "--pathspec-from-file=-", "--pathspec-file-nul"],
            ["write-tree"],
            ["ls-tree", "-rz", "--name-only", "tree"],
            ["config", "user.email"],
            ["-c", "user.name=AI Room", "-c", "user.email=airoom@localhost", "commit-tree", "tree", "-m", "AI Room: initial commit"],
            ["update-ref", "HEAD", "abc", ""],
            ["rev-parse", "--show-toplevel"],
            ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"],
            ["rev-parse", "--git-path", "info/exclude"],
            ["clone", "--quiet", "--no-local", "--single-branch", "--no-tags",
             "--separate-git-dir", room.gitDirectory.path, cloneSource, room.work.path],
            scoped + ["checkout", "--quiet", "-b", branch],
            scoped + ["rev-parse", "HEAD"],
        ]
        XCTAssertEqual(git.calls.map(\.arguments), expected.map { guarded + $0 })
        XCTAssertEqual(git.calls.compactMap(\.input), ["readme.md\0"])
    }

    func testCommitRefusesOutsidePathsUnchangedFilesAndAMovedHead() async throws {
        let git = FakeGitRunner()
        git.on(isHead, GitResult(status: 0, stdout: Data("abc\n".utf8)))
        git.on(isStatus, GitResult(status: 0, stdout: Data(" M other.txt\0".utf8)))
        let worktree = CommandWorktree(git: git)
        let room = try workspace()
        for path in ["../x", ".GIT/config", "/etc/hosts"] {
            do { _ = try await worktree.commit(path: path, message: "m", in: room, expectedHead: "abc"); XCTFail(path) }
            catch { XCTAssertEqual(error as? CommandWorktreeError, .outsideWorktree(path)) }
        }
        do { _ = try await worktree.commit(path: "a.txt", message: "m", in: room, expectedHead: "abc"); XCTFail("unchanged") }
        catch { XCTAssertEqual(error as? CommandWorktreeError, .nothingToCommit("a.txt")) }
        do { _ = try await worktree.commit(path: "other.txt", message: "m", in: room, expectedHead: "old"); XCTFail("moved") }
        catch { XCTAssertEqual(error as? CommandWorktreeError, .headMoved(expected: "old", actual: "abc")) }
        XCTAssertFalse(git.calls.contains { $0.arguments.contains("commit") })
    }

    /// A member commits between AI Room's HEAD check and its own commit (or
    /// amends right after): what AI Room finds is not its commit, so it is not recorded.
    func testACommitSlippedInAtTheSameMomentIsNotRecorded() async throws {
        let room = try workspace()
        for (parents, touched, message) in [("new rogue", "a.txt", "m"), ("new abc", "a.txt\0b.txt", "m"), ("new abc", "a.txt", "forged")] {
            let git = FakeGitRunner()
            var heads = 0
            git.on({ [self] arguments in
                guard isHead(arguments) else { return false }
                heads += 1
                return heads == 1
            }, GitResult(status: 0, stdout: Data("abc\n".utf8)))
            git.on(isHead, GitResult(status: 0, stdout: Data("new\n".utf8)))
            git.on(isStatus, GitResult(status: 0, stdout: Data(" M a.txt\0".utf8)))
            git.on({ $0.contains("rev-list") }, GitResult(status: 0, stdout: Data("\(parents)\n".utf8)))
            git.on({ $0.contains("diff-tree") }, GitResult(status: 0, stdout: Data("\(touched)\0".utf8)))
            git.on({ $0.contains("cat-file") }, GitResult(status: 0, stdout: Data("tree t\n\n\(message)\n".utf8)))
            do {
                _ = try await CommandWorktree(git: git).commit(path: "a.txt", message: "m", in: room, expectedHead: "abc")
                XCTFail(parents + touched + message)
            } catch {
                XCTAssertEqual(error as? CommandWorktreeError, .headMoved(expected: "abc", actual: "new"))
            }
        }
    }

    func testDeliveryNeverMovesABranchCreatedAMomentBefore() async throws {
        let git = FakeGitRunner()
        git.on({ $0.contains("show-ref") }, GitResult(status: 1))
        git.on({ $0.contains("rev-parse") }, GitResult(status: 0, stdout: Data("abc\n".utf8)))
        git.on({ $0.contains("update-ref") && $0.contains("refs/heads/command-room/x") },
               GitResult(status: 128, stderr: "reference already exists"))
        let repository = URL(fileURLWithPath: "/p")
        do {
            try await CommandWorktree(git: git).ownerRepository.deliver(try workspace(), head: "abc", as: "command-room/x", to: repository)
            XCTFail("should refuse")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .branchExists("command-room/x"))
        }
        let create = try XCTUnwrap(git.calls.first { $0.arguments.contains("refs/heads/command-room/x") && $0.arguments.contains("update-ref") })
        XCTAssertEqual(Array(create.arguments.suffix(3)), ["refs/heads/command-room/x", "abc", ""], "Only created, never moved.")
        let fetch = try XCTUnwrap(git.calls.first { $0.arguments.contains("fetch") })
        XCTAssertTrue(fetch.arguments.contains("--no-write-fetch-head"))
        XCTAssertFalse(fetch.arguments.contains { $0.hasSuffix(":refs/heads/command-room/x") })
        XCTAssertTrue(git.calls.contains { $0.arguments.contains("-d") && $0.arguments.contains { $0.hasPrefix(OwnerRepository.incomingRef + "/") } },
                      "AI Room's own incoming ref is removed.")
    }

    func testGitFailuresCarryGitsOwnMessage() async throws {
        let git = FakeGitRunner()
        git.on(isStatus, GitResult(status: 128, stderr: "fatal: not a git repository\n"))
        do { _ = try await CommandWorktree(git: git).changes(in: try workspace()); XCTFail("should fail") }
        catch { XCTAssertEqual(error as? CommandWorktreeError, .gitFailed("fatal: not a git repository")) }
    }

    func testNoWorkspaceWithoutAFirstCommit() async throws {
        let git = FakeGitRunner()
        git.on({ $0.contains("--verify") }, GitResult(status: 1))
        let room = try workspace()
        let repository = room.work.deletingLastPathComponent().deletingLastPathComponent()
        git.on({ $0.contains("--show-toplevel") }, GitResult(status: 0, stdout: Data("\(repository.path)\n".utf8)))
        do {
            try await CommandWorktree(git: git).createWorkspace(room, from: repository, branch: "command-room/x", workerExecutors: [.claude])
            XCTFail("should fail")
        } catch { XCTAssertEqual(error as? CommandWorktreeError, .noCommits(repository.path)) }
        XCTAssertFalse(git.calls.contains { $0.arguments.contains("clone") })
    }

    func testAnEditedPointerStopsGit() async throws {
        let git = FakeGitRunner()
        let worktree = CommandWorktree(git: git)
        let room = try workspace()
        let dotGit = room.work.appendingPathComponent(".git")
        let owners = room.work.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".git")
        for tamper in ["gitdir: \(owners.path)\n", "gitdir: ../../.git\n", "nonsense"] {
            try Data(tamper.utf8).write(to: dotGit)
            do { _ = try await worktree.changes(in: room); XCTFail(tamper) }
            catch { XCTAssertEqual(error as? CommandWorktreeError, .worktreeLinkChanged(room.work.path), tamper) }
        }
        try FileManager.default.removeItem(at: dotGit)
        #if os(Windows)
        try WindowsFileFixture.junction(at: dotGit, to: room.gitDirectory)
        #else
        try FileManager.default.createSymbolicLink(atPath: dotGit.path, withDestinationPath: room.gitDirectory.path)
        #endif
        do { _ = try await worktree.changes(in: room); XCTFail("symlink") }
        catch { XCTAssertEqual(error as? CommandWorktreeError, .worktreeLinkChanged(room.work.path)) }
        XCTAssertTrue(git.calls.isEmpty, "No git command ran in a work area with an edited pointer.")
    }
}
