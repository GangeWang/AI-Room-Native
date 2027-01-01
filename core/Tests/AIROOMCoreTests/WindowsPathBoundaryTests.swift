#if os(Windows)
import Foundation
import XCTest
@testable import AIROOMCore

/// The work-area boundary on a real NTFS folder. Directory junctions need no
/// privilege, so any member's shell can make one.
final class WindowsPathBoundaryTests: XCTestCase {
    private let fm = FileManager.default
    private let a = UUID(), b = UUID()
    private var sandbox: URL!
    private var root: URL { sandbox.appendingPathComponent("work", isDirectory: true) }
    private var outside: URL { sandbox.appendingPathComponent("outside", isDirectory: true) }

    override func setUpWithError() throws {
        sandbox = fm.temporaryDirectory.appendingPathComponent("airoom-boundary-\(UUID())", isDirectory: true)
        for folder in ["work/src", "work/.git/hooks", "work/.github/workflows", "outside"] {
            try fm.createDirectory(at: sandbox.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("outside.txt"))
        try Data("inside".utf8).write(to: root.appendingPathComponent("src/Long file name.md"))
        try Data("ci".utf8).write(to: root.appendingPathComponent(".github/workflows/ci.yml"))
        try Data("config".utf8).write(to: root.appendingPathComponent(".git/config"))
    }

    override func tearDownWithError() throws {
        if let sandbox { try fm.removeItem(at: sandbox) }
    }

    private func claims(_ path: String) -> FileLockTable.ClaimResult {
        var table = FileLockTable(root: root)
        return table.claim([path], for: a)
    }

    private func read(_ path: String) throws -> Bool {
        let reader = try CommandWorktreeReader(root: root)
        return reader.reply(to: ["tool": "read_worktree_file", "arguments": ["path": path]])["success"] as? Bool ?? false
    }

    func testWindowsSpellingsThatLeaveTheWorktreeAreRefused() throws {
        for path in ["..\\outside\\outside.txt", "src\\..\\..\\outside\\outside.txt", "src/..\\../outside/outside.txt",
                     "C:\\Windows\\win.ini", "C:/Windows/win.ini", "C:win.ini", "\\Windows\\win.ini", "/Windows/win.ini",
                     "\\\\server\\share\\x", "//server/share/x", "\\\\?\\C:\\Windows\\win.ini", "\\\\.\\C:\\Windows\\win.ini"] {
            XCTAssertNil(WorktreePath.normalize(path), path)
            XCTAssertEqual(claims(path), .invalid([path]))
            XCTAssertEqual(CommandRiskPolicy().verdict(for: .touch(path: path), budget: CommandBudget(limit: 0)),
                           .deny(.outsideWorktree), path)
            XCTAssertFalse(try read(path), path)
        }
    }

    func testOtherNamesForTheGitFolderAreRefused() throws {
        for path in [".git\\hooks\\post-commit", ".git./config", ".git::$INDEX_ALLOCATION/config", ".GIT\\config",
                     "GIT~1/config", "git~2\\config", "src\\..\\.git\\config", ".git /config", ".git. . /config"] {
            XCTAssertNil(WorktreePath.normalize(path), path)
            XCTAssertEqual(claims(path), .invalid([path]))
            XCTAssertFalse(try read(path), path)
        }
    }

    func testStreamsDevicesAndNamesWindowsRewritesAreRefused() throws {
        for path in ["notes.md:stream", "notes.md::$DATA", "notes.md.", "notes.md ", "src./a.md", "NUL", "nul.txt", "src/CON",
                     "COM1.log", "LPT¹", "CONIN$", "a?.md", "a*.md", "src/<ong.md", "a\"b", "a|b", "a\u{1}b"] {
            XCTAssertNil(WorktreePath.normalize(path), path)
            XCTAssertEqual(claims(path), .invalid([path]))
            XCTAssertFalse(try read(path), path)
        }
    }

    /// Swift joins a combining mark to the character before it, which hides a
    /// separator from a comparison by character. Windows still sees it.
    func testACombiningMarkCannotHideASeparator() {
        for path in ["..\\\u{301}x", "../\u{301}x", ".git\\\u{301}x", "notes.md:\u{301}stream"] {
            XCTAssertNil(WorktreePath.normalize(path), path)
        }
    }

    func testBothSeparatorsNameOneFile() throws {
        XCTAssertEqual(WorktreePath.normalize("src\\a.md"), "src/a.md")
        XCTAssertEqual(WorktreePath.normalize(".\\docs\\\\guide.md\r\n"), "docs/guide.md")
        var table = FileLockTable(root: root)
        XCTAssertEqual(table.claim(["src\\new.md"], for: a), .granted(["src/new.md"]))
        XCTAssertEqual(table.claim(["src/NEW.md"], for: b), .busy(["src/new.md": a]))
        XCTAssertEqual(table.holder(of: ".\\src\\new.md"), a)
        XCTAssertTrue(table.release("src\\new.md", for: a))
        XCTAssertTrue(try read("src\\Long file name.md"))
    }

    func testAJunctionCannotLeadOutside() throws {
        try WindowsFileFixture.junction(at: root.appendingPathComponent("out"), to: outside)
        try WindowsFileFixture.junction(at: root.appendingPathComponent("gone"), to: outside.appendingPathComponent("not-yet"))
        try WindowsFileFixture.junction(at: root.appendingPathComponent("meta"), to: root.appendingPathComponent(".git"))
        for path in ["out/outside.txt", "out\\outside.txt", "OUT/outside.txt", "out", "out/new.txt", "gone", "gone/new.txt",
                     "meta/config", "meta"] {
            XCTAssertFalse(WorktreePath.staysInside(WorktreePath.normalize(path) ?? path, root: root), path)
            XCTAssertEqual(claims(path), .invalid([path]))
            XCTAssertFalse(try read(path), path)
        }
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("outside.txt"), encoding: .utf8), "secret")
    }

    func testAJunctionInsideSharesTheLockAndTheRules() throws {
        try WindowsFileFixture.junction(at: root.appendingPathComponent("docs"), to: root.appendingPathComponent("src"))
        try WindowsFileFixture.junction(at: root.appendingPathComponent("ci"), to: root.appendingPathComponent(".github"))
        var table = FileLockTable(root: root)
        XCTAssertEqual(table.claim(["docs/new.md"], for: a), .granted(["src/new.md"]))
        XCTAssertEqual(table.claim(["src\\new.md"], for: b), .busy(["src/new.md": a]))
        XCTAssertEqual(WorktreePath.resolveInside("ci/workflows/ci.yml", root: root), ".github/workflows/ci.yml")
        XCTAssertTrue(CommandRiskPolicy.isSensitive(".github\\workflows\\ci.yml"))
        XCTAssertEqual(CommandRiskPolicy().verdict(for: .touch(path: ".github\\workflows\\ci.yml"), budget: CommandBudget(limit: 0)),
                       .ask(.sensitivePath))
    }

    /// Claims are made on the main actor, and a member can send any paths.
    func testClaimingManyAndDeepPathsTakesNoNoticeableTime() throws {
        var lookups = 0
        var table = FileLockTable(root: root, read: WorktreePath.reader(.default)) { lookups += 1; return WorktreePath.landing(of: $0, asking: $1) }
        let ordinary = (0..<200).map { "src/module\($0 % 7)/part/file\($0).swift" }
        let deep = (0..<50).map { "d\($0)/" + (0..<200).map { "p\($0)" }.joined(separator: "/") }
        let started = try WindowsFileFixture.threadTime()
        guard case .granted = table.claim(ordinary, for: a), case .granted = table.claim(deep, for: b),
              case .granted = table.claim(["src/other.swift"], for: b) else { return XCTFail("They are free.") }
        // Each claim asks for the root, for every path in it and for every one held by then.
        XCTAssertLessThanOrEqual(lookups, (1 + 200) + (1 + 50 + 200) + (1 + 1 + 250))
        XCTAssertLessThan(try WindowsFileFixture.threadTime() - started, 5, "This took minutes when every level was asked for every path.")
        let claimed = try WindowsFileFixture.threadTime()
        XCTAssertNotNil(WorktreePath.resolveInside((0..<4_000).map { "p\($0)" }.joined(separator: "/"), root: root))
        XCTAssertLessThan(try WindowsFileFixture.threadTime() - claimed, 1, "One path, however deep, is found by halves.")
    }

    func testJunctionLoopsAreNotInside() throws {
        try WindowsFileFixture.junction(at: root.appendingPathComponent("one"), to: root.appendingPathComponent("two"))
        try WindowsFileFixture.junction(at: root.appendingPathComponent("two"), to: root.appendingPathComponent("one"))
        XCTAssertFalse(WorktreePath.staysInside("one/x", root: root))
    }

    /// Volumes that make 8.3 names give every long name a second spelling.
    func testAShortNameSharesTheLockOfTheLongOne() throws {
        let short = try XCTUnwrap(WindowsFileFixture.shortName(of: root.appendingPathComponent("src/Long file name.md")))
        try XCTSkipIf(short == "Long file name.md", "This volume makes no short names.")
        XCTAssertEqual(WorktreePath.resolveInside("src/" + short, root: root), "src/Long file name.md")
        var table = FileLockTable(root: root)
        XCTAssertEqual(table.claim(["src/Long file name.md"], for: a), .granted(["src/Long file name.md"]))
        XCTAssertEqual(table.claim(["src/" + short], for: b), .busy(["src/Long file name.md": a]))
        let hidden = try XCTUnwrap(WindowsFileFixture.shortName(of: root.appendingPathComponent(".github")))
        XCTAssertEqual(WorktreePath.resolveInside(hidden + "/workflows/ci.yml", root: root), ".github/workflows/ci.yml")
        XCTAssertFalse(try read("src/" + short), "A second spelling of a file is not read.")
    }

    func testTheRootMayBeSpelledAnyWay() throws {
        let upper = URL(fileURLWithPath: root.path.uppercased(), isDirectory: true)
        XCTAssertEqual(WorktreePath.resolveInside("SRC/long FILE name.md", root: upper), "src/Long file name.md")
        let alias = sandbox.appendingPathComponent("alias")
        try WindowsFileFixture.junction(at: alias, to: root)
        XCTAssertEqual(WorktreePath.resolveInside("src/new.md", root: alias), "src/new.md")
        XCTAssertEqual(WorktreePath.resolve(alias.path, hops: 0), WorktreePath.resolve(root.path, hops: 0))
    }

    /// Hands over the folder in the way Git, a room's data and a member's edit would.
    func testTheWorkAreasPointerMustNameTheRoomsOwnGitData() async throws {
        let room = RoomWorkspace(work: root.appendingPathComponent(".airoom-wip/x"), gitDirectory: sandbox.appendingPathComponent("rooms/x.git"))
        for folder in [room.work, room.gitDirectory] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        try WindowsFileFixture.junction(at: sandbox.appendingPathComponent("rooms/alias.git"), to: room.gitDirectory)
        let git = FakeGitRunner(), worktree = CommandWorktree(git: git)
        func pointer(_ text: String) async -> Bool {
            try? Data("gitdir: \(text)\n".utf8).write(to: room.work.appendingPathComponent(".git"))
            return (try? await worktree.changes(in: room)) != nil
        }
        let native = room.gitDirectory.path.replacingOccurrences(of: "/", with: "\\")
        for text in [room.gitDirectory.path, native, room.gitDirectory.path.uppercased(), "../../../rooms/x.git",
                     sandbox.appendingPathComponent("rooms/alias.git").path] {
            let accepted = await pointer(text)
            XCTAssertTrue(accepted, text)
        }
        let started = Date()
        for text in [root.appendingPathComponent(".git").path, "..\\..\\.git", "\\\\192.0.2.11\\share\\x.git",
                     "//192.0.2.12/share/x.git", "\\\\?\\" + native, "C:x.git", "\\x.git", "NUL"] {
            let accepted = await pointer(text)
            XCTAssertFalse(accepted, text)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "Another computer is never asked; this address would not answer for longer.")
    }

    func testACommitTakesTheFileWhereItLands() async throws {
        let room = RoomWorkspace(work: root.appendingPathComponent(".airoom-wip/x"), gitDirectory: sandbox.appendingPathComponent("rooms/x.git"))
        for folder in [room.work.appendingPathComponent("src"), room.gitDirectory] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("gitdir: \(room.gitDirectory.path)\n".utf8).write(to: room.work.appendingPathComponent(".git"))
        try WindowsFileFixture.junction(at: room.work.appendingPathComponent("docs"), to: room.work.appendingPathComponent("src"))
        try WindowsFileFixture.junction(at: room.work.appendingPathComponent("out"), to: outside)
        // Git for Windows looks inside junctions and lists what it finds there.
        let git = FakeGitRunner()
        git.on({ $0.suffix(2) == ["rev-parse", "HEAD"] }, GitResult(status: 0, stdout: Data("abc\n".utf8)))
        git.on({ $0.contains("status") }, GitResult(status: 0, stdout: Data("?? src/a.md\0?? docs/a.md\0?? out/outside.txt\0".utf8)))
        git.on({ $0.contains("write-tree") }, GitResult(status: 0, stdout: Data("tree\n".utf8)))
        git.on({ $0.contains("--name-only") }, GitResult(status: 0, stdout: Data("src/a.md\0".utf8)))
        let worktree = CommandWorktree(git: git)
        for path in ["docs/a.md", "docs\\a.md", "src\\a.md"] {
            let prepared = try await worktree.prepareCommit(path: path, in: room, expectedHead: "abc")
            XCTAssertEqual(prepared.path, "src/a.md", path)
        }
        for path in ["docs/a.md", "src\\a.md"] {
            _ = try? await worktree.commit(path: path, message: "m", in: room, expectedHead: "abc")
            XCTAssertEqual(git.calls.last { $0.arguments.contains("commit") }?.arguments.last, "src/a.md", path)
        }
        do {
            _ = try await worktree.prepareCommit(path: "out/outside.txt", in: room, expectedHead: "abc")
            XCTFail("A file outside the work area must not be committed.")
        } catch { XCTAssertEqual(error as? CommandWorktreeError, .outsideWorktree("out/outside.txt")) }
        XCTAssertFalse(git.calls.contains { $0.arguments.contains("add") && $0.arguments.last != "src/a.md" })
    }

    /// Every Codex worker may write in TEMP, so a room there would not be its own.
    func testACodexRoomInTheTempFolderIsRefusedHoweverItIsSpelled() async throws {
        let alias = sandbox.appendingPathComponent("alias")
        try WindowsFileFixture.junction(at: alias, to: root)
        for path in [root.path, root.path.uppercased(), alias.path] {
            let repository = URL(fileURLWithPath: path), git = FakeGitRunner()
            let room = RoomWorkspace(work: repository.appendingPathComponent(".airoom-wip/x"), gitDirectory: URL(fileURLWithPath: "C:/rooms/x.git"))
            do {
                try await CommandWorktree(git: git).createWorkspace(room, from: repository, branch: "command-room/x", workerExecutors: [.codex])
                XCTFail(path)
            } catch { XCTAssertEqual(error as? CommandWorktreeError, .temporaryCodexWorkspace(repository.path)) }
            XCTAssertTrue(git.calls.isEmpty)
        }
    }

    /// Git answers with its own spelling, and with a full path in a linked worktree.
    func testTheOwnersRepositoryIsRecognizedAndItsExcludeFileFound() async throws {
        let repository = URL(fileURLWithPath: root.path.uppercased()), exclude = sandbox.appendingPathComponent("common/info/exclude")
        let git = FakeGitRunner()
        git.on({ $0.contains("--show-toplevel") }, GitResult(status: 0, stdout: Data("\(root.path)\n".utf8)))
        git.on({ $0.contains("--git-path") }, GitResult(status: 0, stdout: Data("\(exclude.path)\n".utf8)))
        let owner = CommandWorktree(git: git).ownerRepository
        try await owner.prepareForWorkspace(in: repository)
        XCTAssertTrue(try String(contentsOf: exclude, encoding: .utf8).contains("/.airoom-wip/"))
        do {
            try await owner.prepareForWorkspace(in: outside)
            XCTFail("Another folder is not this repository.")
        } catch { XCTAssertEqual(error as? CommandWorktreeError, .notRepositoryRoot(outside.path)) }
    }

    /// Codex opens both TEMP and TMP. `\tmp` is an ordinary folder on Windows.
    func testBothTempFoldersCountAndAnOrdinaryTmpFolderDoesNot() async throws {
        let before = ["TEMP", "TMP"].map { ($0, ProcessInfo.processInfo.environment[$0]) }
        for folder in ["one", "two", "tmp"] { try fm.createDirectory(at: sandbox.appendingPathComponent(folder), withIntermediateDirectories: true) }
        WindowsFileFixture.setEnvironment("TEMP", sandbox.appendingPathComponent("one").path)
        WindowsFileFixture.setEnvironment("TMP", sandbox.appendingPathComponent("two").path)
        defer { for (name, value) in before { WindowsFileFixture.setEnvironment(name, value) } }
        for (folder, isRefused) in [("one", true), ("two", true), ("tmp", false), ("work", false)] {
            let repository = sandbox.appendingPathComponent(folder + "/project"), git = FakeGitRunner()
            let room = RoomWorkspace(work: repository.appendingPathComponent(".airoom-wip/x"), gitDirectory: sandbox.appendingPathComponent("rooms/x.git"))
            do {
                try await CommandWorktree(git: git).createWorkspace(room, from: repository, branch: "command-room/x", workerExecutors: [.codex])
                XCTFail("The scripted Git names no repository.")
            } catch {
                XCTAssertEqual(error as? CommandWorktreeError, isRefused ? .temporaryCodexWorkspace(repository.path) : .notRepositoryRoot(repository.path), folder)
            }
        }
    }

    /// A workspace may be reached through a link from another drive. The names
    /// of one drive must not be accepted together with the letter of the other.
    func testAWriteIsNotAcceptedOnTheOtherDrive() throws {
        let other = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("airoom-other-\(UUID())")
        try XCTSkipIf(other.path.prefix(2).lowercased() == sandbox.path.prefix(2).lowercased(), "Only one drive here.")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: other) }
        let linked = other.appendingPathComponent("work")
        try WindowsFileFixture.junction(at: linked, to: root)
        XCTAssertTrue(ZCode.isWritable(linked.path + "/src/x.md", in: linked))
        XCTAssertTrue(ZCode.isWritable(root.path + "/src/x.md", in: linked))
        XCTAssertFalse(ZCode.isWritable(root.path.prefix(2) + linked.path.dropFirst(2) + "/x.md", in: linked))
        XCTAssertFalse(ZCode.isWritable(linked.path.prefix(2) + root.path.dropFirst(2) + "/x.md", in: linked))
    }

    func testASavedBranchCannotNameAWorkFolderElsewhere() {
        func workspace(_ branch: String) -> RoomWorkspace? {
            var room = CommandRoom(title: "t", goal: "g", folder: root.path, commander: .claude, members: [])
            room.branch = branch
            return RoomWorkspace(room: room, dataFolder: sandbox)
        }
        XCTAssertNotNil(workspace("command-room/20261224-notes"))
        for branch in ["command-room/..\\..\\x", "command-room/..", "command-room/C:x", "command-room/NUL", "command-room/x."] {
            XCTAssertNil(workspace(branch), branch)
        }
    }

    func testAZCodeWriteStaysInTheWorkspace() throws {
        try WindowsFileFixture.junction(at: root.appendingPathComponent("out"), to: outside)
        try WindowsFileFixture.junction(at: root.appendingPathComponent("gone"), to: outside.appendingPathComponent("not-yet"))
        let native = root.path.replacingOccurrences(of: "/", with: "\\")
        for path in ["new.md", "src\\new.md", "src/Long file name.md", native + "\\src\\new.md", root.path.uppercased() + "/SRC/new.md"] {
            XCTAssertTrue(ZCode.isWritable(path, in: root), path)
        }
        for path in ["..\\outside\\x", "out/x", "out\\outside.txt", "gone/x", ".zcode\\x", ".git./config", "GIT~1/x", "notes.md:stream",
                     "C:\\Windows\\x", "C:x", "\\x", "/x", "\\\\server\\share\\x", "NUL", native, native + "\\..\\outside\\x",
                     outside.path + "/x"] {
            XCTAssertFalse(ZCode.isWritable(path, in: root), path)
        }
    }
}
#endif
