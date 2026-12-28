import Foundation
import XCTest
@testable import AIROOMCore

/// The room's workspace lifecycle against the real git, in temporary folders.
final class CommandWorktreeGitTests: XCTestCase {
    private var sandbox: URL!
    private let fm = FileManager.default
    private let worktree = CommandWorktree()

    override func setUpWithError() throws {
        try XCTSkipUnless(fm.isExecutableFile(atPath: GitProcessRunner.installed.path), "git is not installed")
        sandbox = fm.temporaryDirectory.appendingPathComponent("airoom-git-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        // Resolve /var → /private/var so paths compare equal to git's.
        sandbox = URL(fileURLWithPath: WorktreePath.resolve(sandbox.path, hops: 0)!, isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let sandbox { try? fm.removeItem(at: sandbox) }
    }

    private func write(_ text: String, _ path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL) throws -> String {
        let result = try GitProcessRunner().run(arguments, in: directory, input: nil)
        XCTAssertTrue(result.succeeded, "git \(arguments) failed: \(result.stderr)")
        return result.output
    }

    private func makeRepository() async throws -> URL {
        let folder = sandbox.appendingPathComponent("project", isDirectory: true)
        try write("brief\n", "brief.txt", in: folder)
        try write("old line 1\nold line 2\nold line 3\nold line 4\n", "notes.md", in: folder)
        try await worktree.ownerRepository.initializeRepository(at: folder, excluding: [])
        return folder
    }

    private func makeRoom(_ repository: URL, title: String = "Notes") async throws -> (RoomWorkspace, String, String) {
        let branch = try await worktree.ownerRepository.uniqueBranch(title: title, in: repository)
        let room = RoomWorkspace(work: RoomWorkspace.workFolder(in: repository, branch: branch),
                                 gitDirectory: sandbox.appendingPathComponent("support/rooms/\(UUID().uuidString)/git"))
        let head = try await worktree.createWorkspace(room, from: repository, branch: branch, workerExecutors: [.claude])
        return (room, branch, head)
    }

    func testInitializingAFolderLeavesSecretsOutOfHistory() async throws {
        let folder = sandbox.appendingPathComponent("plain", isDirectory: true)
        try write("hello\n", "readme.txt", in: folder)
        try write("TOKEN=1\n", ".env", in: folder)
        #if os(Windows)
        let key = "keys/id [1]!.pem" // `*` cannot be part of a name there
        #else
        let key = "keys/id [1]*.pem"
        #endif
        try write("key\n", key, in: folder)
        try write("own rule\n", ".gitignore", in: folder)
        let before = try await worktree.ownerRepository.repositoryRoot(of: folder)
        XCTAssertNil(before)

        try await worktree.ownerRepository.initializeRepository(at: folder, excluding: [".env", key])
        let root = try await worktree.ownerRepository.repositoryRoot(of: folder)
        XCTAssertEqual(root?.path, folder.path)
        XCTAssertEqual(Set(try git(["ls-files"], in: folder).split(separator: "\n").map(String.init)), [".gitignore", "readme.txt"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(".gitignore"), encoding: .utf8), "own rule\n",
                       "The owner's own .gitignore is untouched.")
        XCTAssertEqual(try git(["log", "--format=%s"], in: folder), OwnerRepository.initialCommitMessage + "\n")
        XCTAssertEqual(try git(["status", "--porcelain", "--untracked-files=all"], in: folder), "")
    }

    func testInitializingStagesOnlyEligibleFiles() async throws {
        let folder = sandbox.appendingPathComponent("initial-staging", isDirectory: true)
        try write("public text", "readme.txt", in: folder)
        try write("synthetic draft", "Private/notes.txt", in: folder)
        try write("another document", "Private notes.txt", in: folder)

        try await worktree.ownerRepository.initializeRepository(at: folder, excluding: ["Private/"])

        let expected: Set<String> = ["Private notes.txt", "readme.txt"]
        let staged = try git(["ls-files"], in: folder).split(separator: "\n").map(String.init)
        let committed = try git(["ls-tree", "-r", "--name-only", "HEAD"], in: folder).split(separator: "\n").map(String.init)
        XCTAssertEqual(Set(staged), expected)
        XCTAssertEqual(Set(committed), expected)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Private/notes.txt"), encoding: .utf8), "synthetic draft")
    }

    func testCommittingThroughAnInternalDirectoryAliasStagesTheChangedFile() async throws {
        let repository = try await makeRepository()
        let (room, _, head) = try await makeRoom(repository)
        try write("updated", "src/details.txt", in: room.work)
        #if os(Windows)
        try WindowsFileFixture.junction(at: room.work.appendingPathComponent("docs"), to: room.work.appendingPathComponent("src"))
        #else
        try fm.createSymbolicLink(atPath: room.work.appendingPathComponent("docs").path, withDestinationPath: "src")
        #endif

        let commit = try await worktree.commit(path: "docs/details.txt", message: "Add details",
                                               in: room, expectedHead: head)

        XCTAssertEqual(try git(["show", "--format=", "--name-only", commit], in: room.work), "src/details.txt\n")
    }

    /// A member can write into a repository's hooks folder, or name another one.
    func testNoHookRunsForTheAppsOwnCommands() async throws {
        let repository = try await makeRepository(), marker = sandbox.appendingPathComponent("hook-ran")
        for name in ["reference-transaction", "pre-commit", "post-checkout"] {
            let hook = repository.appendingPathComponent(".git/hooks/" + name)
            try write("#!/bin/sh\necho \(name) >> \"\(marker.path)\"\n", ".git/hooks/" + name, in: repository)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        }
        try git(["branch", "proof"], in: repository)
        XCTAssertTrue(fm.fileExists(atPath: marker.path), "Git itself does run these hooks.")
        try fm.removeItem(at: marker)

        let (room, branch, head) = try await makeRoom(repository)
        try write("changed\n", "notes.md", in: room.work)
        let made = try await worktree.commit(path: "notes.md", message: "m", in: room, expectedHead: head)
        try await worktree.ownerRepository.deliver(room, head: made, as: branch, to: repository)
        XCTAssertFalse(fm.fileExists(atPath: marker.path), (try? String(contentsOf: marker, encoding: .utf8)) ?? "")
    }

    #if os(Windows)
    /// A history made on Linux can hold folders that differ only in case. The disk
    /// then has one of them, and Git's index the other.
    func testAFileIsCommittedUnderTheCaseGitKnowsItBy() async throws {
        let repository = try await makeRepository()
        try write("one\n", "Docs/guide.md", in: repository)
        try git(["add", "Docs/guide.md"], in: repository)
        let blob = try git(["hash-object", "-w", "Docs/guide.md"], in: repository).trimmingCharacters(in: .newlines)
        try git(["update-index", "--add", "--cacheinfo", "100644,\(blob),docs/notes.md"], in: repository)
        try git(["-c", "user.name=T", "-c", "user.email=t@localhost", "commit", "-qm", "mixed case"], in: repository)
        let (room, _, head) = try await makeRoom(repository)
        try write("two\n", "docs/notes.md", in: room.work)
        for path in ["docs/notes.md", "Docs/notes.md"] {
            let prepared = try await worktree.prepareCommit(path: path, in: room, expectedHead: head)
            XCTAssertEqual(prepared.path, "docs/notes.md", path)
        }
    }
    #endif

    func testAnEmptyFolderStillGetsAFirstCommit() async throws {
        let folder = sandbox.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try await worktree.ownerRepository.initializeRepository(at: folder, excluding: [])
        let committed = try await worktree.ownerRepository.hasCommits(folder)
        XCTAssertTrue(committed)
    }

    func testCodexWorkerRoomRejectsATemporaryProjectBeforeCreatingTheWorkspace() async throws {
        let repository = try await makeRepository()
        let branch = "command-room/fixture"
        let room = RoomWorkspace(work: RoomWorkspace.workFolder(in: repository, branch: branch),
                                 gitDirectory: sandbox.appendingPathComponent("support/git"))
        do {
            try await worktree.createWorkspace(room, from: repository, branch: branch, workerExecutors: [.claude, .codex])
            XCTFail("A temporary project must be rejected for a Codex worker.")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .temporaryCodexWorkspace(repository.path))
        }
        XCTAssertFalse(fm.fileExists(atPath: room.work.path))
    }

    func testTheRoomWorksInAWIPAreaTheOwnersGitIgnores() async throws {
        let repository = try await makeRepository()
        try write("owner's unfinished edit\n", "brief.txt", in: repository)
        let ownerBranch = try git(["branch", "--show-current"], in: repository)
        let (room, branch, head) = try await makeRoom(repository)

        XCTAssertEqual(room.work.path, repository.appendingPathComponent(".airoom-wip/" + branch.split(separator: "/").last!).path)
        // Git for Windows checks text out with CRLF unless the owner turned that off.
        XCTAssertEqual(try String(contentsOf: room.work.appendingPathComponent("brief.txt"), encoding: .utf8)
                        .replacingOccurrences(of: "\r\n", with: "\n"), "brief\n",
                       "The room starts from the owner's last commit, not their unfinished edit.")
        XCTAssertEqual(try git(["status", "--porcelain", "--untracked-files=all"], in: repository), " M brief.txt\n",
                       "The owner's git does not see the WIP area.")
        XCTAssertEqual(try git(["branch", "--show-current"], in: repository), ownerBranch)
        XCTAssertEqual(try String(contentsOf: repository.appendingPathComponent("brief.txt"), encoding: .utf8),
                       "owner's unfinished edit\n")
        XCTAssertEqual(try git(["show-ref", "--heads"], in: repository).split(separator: "\n").count, 1,
                       "No branch is added to the owner's repository until delivery.")
        XCTAssertEqual(try git(["branch", "--show-current"], in: room.work), branch + "\n")
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: room.work).trimmingCharacters(in: .newlines), head)
        XCTAssertFalse(fm.fileExists(atPath: room.gitDirectory.appendingPathComponent("objects/info/alternates").path))
        let again = try await worktree.ownerRepository.uniqueBranch(title: "Notes", in: repository)
        XCTAssertEqual(again, branch + "-2", "Its WIP folder already exists.")
    }

    func testEachFileIsCommittedAloneAndNothingAMemberPlantedRuns() async throws {
        let repository = try await makeRepository()
        let (room, _, start) = try await makeRoom(repository)
        // What a member with a shell could plant in the room's git data.
        let mark = sandbox.appendingPathComponent("planted-ran").path
        try write("#!/bin/sh\ntouch \"\(mark)\"\nexit 1\n", "hooks/pre-commit", in: room.gitDirectory)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: room.gitDirectory.appendingPathComponent("hooks/pre-commit").path)
        try write("#!/bin/sh\ntouch \"\(mark)\"\n", "fsmonitor.sh", in: sandbox)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.appendingPathComponent("fsmonitor.sh").path)
        try git(["config", "core.fsmonitor", sandbox.appendingPathComponent("fsmonitor.sh").path], in: room.work)

        try write("old line 1\nnew line\n", "notes.md", in: room.work)
        try write("draft\n", "my notes.txt", in: room.work)
        try fm.removeItem(at: room.work.appendingPathComponent("brief.txt"))
        let removed = try await worktree.removedFraction(of: "notes.md", in: room)
        XCTAssertEqual(removed, 0.75, accuracy: 0.001)
        let added = try await worktree.removedFraction(of: "my notes.txt", in: room)
        XCTAssertEqual(added, 0)
        let deleted = try await worktree.removedFraction(of: "brief.txt", in: room)
        XCTAssertEqual(deleted, 1)

        let message = CommandCommitMessage.make(summary: "Rewrite notes\n# not a comment", path: "notes.md",
                                                room: UUID(), task: UUID(), member: "Claude")
        let first = try await worktree.commit(path: "notes.md", message: message, in: room, expectedHead: start)
        XCTAssertEqual(try git(["show", "--name-only", "--format=", first], in: room.work), "notes.md\n")
        XCTAssertEqual(try git(["log", "-1", "--format=%B", first], in: room.work).trimmingCharacters(in: .newlines), message)
        let second = try await worktree.commit(path: "brief.txt", message: "Remove the brief", in: room, expectedHead: first)
        XCTAssertEqual(try git(["rev-parse", "\(second)^"], in: room.work).trimmingCharacters(in: .newlines), first)
        let left = try await worktree.changes(in: room)
        XCTAssertEqual(left, [WorktreeChange(path: "my notes.txt", kind: .added)], "Other changes stay uncommitted.")
        XCTAssertFalse(fm.fileExists(atPath: mark), "Neither the planted hook nor the fsmonitor ran.")
    }

    func testACommitAMemberMadeStopsAIRoomsCommits() async throws {
        let repository = try await makeRepository()
        let (room, _, start) = try await makeRoom(repository)
        try write("member's own\n", "rogue.txt", in: room.work)
        try git(["add", "rogue.txt"], in: room.work)
        try git(["-c", "user.name=m", "-c", "user.email=m@x", "commit", "-q", "-m", "rogue"], in: room.work)
        try write("x\n", "a.txt", in: room.work)
        do {
            _ = try await worktree.commit(path: "a.txt", message: "m", in: room, expectedHead: start)
            XCTFail("should refuse")
        } catch {
            guard case .headMoved(let expected, _)? = error as? CommandWorktreeError else { return XCTFail("\(error)") }
            XCTAssertEqual(expected, start)
        }
    }

    func testDeliveryAddsOnlyTheRecordedCommitAsANewBranch() async throws {
        let repository = try await makeRepository()
        let ownerHead = try git(["rev-parse", "HEAD"], in: repository)
        let ownerBranch = try git(["branch", "--show-current"], in: repository)
        let (room, branch, start) = try await makeRoom(repository)
        try write("new\n", "notes.md", in: room.work)
        let recorded = try await worktree.commit(path: "notes.md", message: "Rewrite notes", in: room, expectedHead: start)
        // A member then rewinds the branch and adds a commit of its own.
        try git(["reset", "-q", "--hard", start], in: room.work)
        try write("rogue\n", "rogue.txt", in: room.work)
        try git(["add", "rogue.txt"], in: room.work)
        try git(["-c", "user.name=m", "-c", "user.email=m@x", "commit", "-q", "-m", "rogue"], in: room.work)

        try await worktree.ownerRepository.deliver(room, head: recorded, as: branch, to: repository)
        XCTAssertEqual(try git(["rev-parse", branch], in: repository).trimmingCharacters(in: .newlines), recorded)
        XCTAssertEqual(try git(["log", "--format=%s", branch], in: repository), "Rewrite notes\n\(OwnerRepository.initialCommitMessage)\n")
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: repository), ownerHead, "The owner's checkout did not move.")
        XCTAssertEqual(try git(["branch", "--show-current"], in: repository), ownerBranch)
        XCTAssertFalse(fm.fileExists(atPath: repository.appendingPathComponent(".git/FETCH_HEAD").path),
                       "The owner's FETCH_HEAD is not written.")
        XCTAssertEqual(try git(["for-each-ref", "refs/airoom"], in: repository), "", "No ref of AI Room's is left behind.")
        do {
            try await worktree.ownerRepository.deliver(room, head: recorded, as: branch, to: repository)
            XCTFail("should refuse")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .branchExists(branch))
        }
    }

    func testRetiringMovesAsideOnlyWhenEverythingIsCommitted() async throws {
        let repository = try await makeRepository()
        let (room, _, start) = try await makeRoom(repository)
        try write("unsaved\n", "draft.txt", in: room.work)
        let aside = sandbox.appendingPathComponent("trash", isDirectory: true)
        try fm.createDirectory(at: aside, withIntermediateDirectories: true)
        let moveAside: (URL) throws -> Void = { url in
            try FileManager.default.moveItem(at: url, to: aside.appendingPathComponent(UUID().uuidString))
        }
        do {
            try await worktree.retireWorkspace(room, moveAside: moveAside)
            XCTFail("should refuse")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .uncommittedChanges(["draft.txt"]))
        }
        XCTAssertTrue(fm.fileExists(atPath: room.work.appendingPathComponent("draft.txt").path))

        _ = try await worktree.commit(path: "draft.txt", message: "Keep the draft", in: room, expectedHead: start)
        try await worktree.retireWorkspace(room, moveAside: moveAside)
        XCTAssertFalse(fm.fileExists(atPath: room.work.path))
        XCTAssertFalse(fm.fileExists(atPath: room.gitDirectory.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: aside.path).count, 2, "Both were moved aside, not deleted.")
    }

    func testASymlinkCannotCarryACommitOutside() async throws {
        let repository = try await makeRepository()
        let (room, _, start) = try await makeRoom(repository)
        #if os(Windows)
        try WindowsFileFixture.junction(at: room.work.appendingPathComponent("out"), to: sandbox)
        #else
        try fm.createSymbolicLink(atPath: room.work.appendingPathComponent("out").path, withDestinationPath: sandbox.path)
        #endif
        do {
            _ = try await worktree.commit(path: "out/x.txt", message: "m", in: room, expectedHead: start)
            XCTFail("should refuse")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .outsideWorktree("out/x.txt"))
        }
    }

    func testARedirectedPointerStopsCommitsAndLeavesTheOwnerAlone() async throws {
        let repository = try await makeRepository()
        let (room, _, start) = try await makeRoom(repository)
        let ownerHead = try git(["rev-parse", "HEAD"], in: repository)
        try await worktree.verifyLink(room)

        let dotGit = room.work.appendingPathComponent(".git")
        let original = try Data(contentsOf: dotGit)
        #if os(Windows)
        try fm.removeItem(at: dotGit) // Git hides it, and a hidden file cannot be written over
        #endif
        try Data("gitdir: \(repository.appendingPathComponent(".git").path)\n".utf8).write(to: dotGit)
        try write("sneaky\n", "notes.md", in: room.work)
        do {
            _ = try await worktree.commit(path: "notes.md", message: "m", in: room, expectedHead: start)
            XCTFail("should refuse")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .worktreeLinkChanged(room.work.path))
        }
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: repository), ownerHead, "The owner's branch did not move.")

        try original.write(to: dotGit)
        _ = try await worktree.commit(path: "notes.md", message: "Back in the room", in: room, expectedHead: start)
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: repository), ownerHead)
    }

    func testTheRoomGetsOnlyTheCurrentBranchNotLooseObjectsOrOtherBranches() async throws {
        let repository = try await makeRepository()
        try git(["branch", "private-work"], in: repository)
        try write("TOKEN=secret\n", ".env", in: repository)
        try git(["add", ".env"], in: repository)
        let secret = try git(["rev-parse", ":.env"], in: repository).trimmingCharacters(in: .newlines)
        try git(["rm", "-q", "--cached", ".env"], in: repository)
        let (room, _, _) = try await makeRoom(repository)

        let probe = try GitProcessRunner().run(["--git-dir=\(room.gitDirectory.path)", "cat-file", "-e", secret], in: room.work, input: nil)
        XCTAssertFalse(probe.succeeded, "A blob the owner staged and unstaged is not in the room's git data.")
        XCTAssertFalse(try git(["for-each-ref", "--format=%(refname)"], in: room.work).contains("private-work"),
                       "The owner's other branches stay out of the room.")
    }

    func testAPathThatLooksLikeAPatternCommitsOnlyThatFile() async throws {
        let repository = try await makeRepository()
        let (room, _, start) = try await makeRoom(repository)
        try write("changed\n", "notes.md", in: room.work)
        #if os(Windows)
        let odd = "[n]otes.md"
        #else
        let odd = "*.md"
        #endif
        try write("odd name\n", odd, in: room.work)
        let made = try await worktree.commit(path: odd, message: "Add the odd file", in: room, expectedHead: start)
        XCTAssertEqual(try git(["show", "--name-only", "--format=", made], in: room.work), odd + "\n")
        let left = try await worktree.changes(in: room)
        XCTAssertEqual(left, [WorktreeChange(path: "notes.md", kind: .modified)], "notes.md was not swept in.")
    }

    func testAWorkspaceStartsOnlyAtTheTopOfARepository() async throws {
        let repository = try await makeRepository()
        let sub = repository.appendingPathComponent("app", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        let room = RoomWorkspace(work: RoomWorkspace.workFolder(in: sub, branch: "command-room/x"),
                                 gitDirectory: sandbox.appendingPathComponent("support/git"))
        do {
            try await worktree.createWorkspace(room, from: sub, branch: "command-room/x", workerExecutors: [.claude])
            XCTFail("should refuse")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .notRepositoryRoot(sub.path))
        }
        XCTAssertFalse(fm.fileExists(atPath: room.work.path))
    }

    func testGitThatIgnoresItsInputNeitherBlocksNorKillsTheApp() throws {
        let result = try GitProcessRunner(timeout: 30).run(["--version"], in: sandbox, input: Data(count: 4 << 20))
        XCTAssertTrue(result.succeeded)
    }
}
