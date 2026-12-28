import Foundation
import XCTest
@testable import AIROOMCore

final class FileLockTableTests: XCTestCase {
    private let a = UUID(), b = UUID()
    #if os(Windows)
    private let virtualRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("airoom-lock-\(UUID())/root", isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: virtualRoot, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: virtualRoot.deletingLastPathComponent()) }

    /// A link can appear between two claims. Windows follows links itself, so these are real junctions.
    private final class LinkedFiles: FileManager, @unchecked Sendable {
        func link(_ path: String, to destination: String) {
            let link = URL(fileURLWithPath: path), folder = link.deletingLastPathComponent()
            // "/etc" stands for a folder outside the worktree.
            let target = destination.hasPrefix("/") ? folder.deletingLastPathComponent().appendingPathComponent("outside")
                : folder.appendingPathComponent(destination)
            XCTAssertNoThrow(try createDirectory(at: target, withIntermediateDirectories: true))
            try? removeItem(at: link)
            XCTAssertNoThrow(try WindowsFileFixture.junction(at: link, to: target))
        }
    }
    #else
    private let virtualRoot = URL(fileURLWithPath: "/airoom-lock-fixture", isDirectory: true)

    /// Symlinks that exist only in the test, so a link can appear between two claims.
    private final class LinkedFiles: FileManager {
        private let lock = NSLock()
        private var links: [String: String] = [:]
        func link(_ path: String, to destination: String?) { lock.lock(); links[path] = destination; lock.unlock() }
        override func destinationOfSymbolicLink(atPath path: String) throws -> String {
            lock.lock(); defer { lock.unlock() }
            guard let destination = links[path] else { throw CocoaError(.fileReadNoSuchFile) }
            return destination
        }
    }
    #endif

    /// A link to a folder; on Windows a junction, which any account may make.
    private func link(_ url: URL, to destination: String) throws {
        #if os(Windows)
        let relative = !URL(fileURLWithPath: destination).path.elementsEqual(destination)
        try WindowsFileFixture.junction(at: url, to: relative ? url.deletingLastPathComponent().appendingPathComponent(destination)
                                        : URL(fileURLWithPath: destination))
        #else
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
        #endif
    }

    func testALinkMadeAfterAClaimCannotOpenASecondLockOnTheSameFile() {
        let files = LinkedFiles()
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["docs/x.md"], for: a), .granted(["docs/x.md"]))
        files.link(virtualRoot.path + "/docs", to: "src")
        XCTAssertEqual(table.claim(["src/x.md"], for: b), .busy(["docs/x.md": a]), "docs/x.md now lands on src/x.md.")
        XCTAssertEqual(table.holder(of: "src/x.md"), a)
        XCTAssertEqual(table.claim(["src/x.md"], for: a), .granted(["docs/x.md"]), "The holder may name it either way.")
        XCTAssertEqual(table.paths(heldBy: a), ["docs/x.md"])
        XCTAssertTrue(table.release("src/x.md", for: a))
        XCTAssertTrue(table.isEmpty)
    }

    func testRepointingALinkAfterAClaimKeepsTheFileItNowReaches() {
        let files = LinkedFiles()
        files.link(virtualRoot.path + "/docs", to: "src")
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["docs/x.md"], for: a), .granted(["src/x.md"]))
        files.link(virtualRoot.path + "/docs", to: "lib")
        XCTAssertEqual(table.claim(["lib/x.md"], for: b), .busy(["src/x.md": a]), "What A asked for now lands on lib/x.md.")
        XCTAssertEqual(table.claim(["src/x.md"], for: b), .busy(["src/x.md": a]), "Where it landed stays held too.")
        XCTAssertNil(table.holder(of: "lib/y.md"))
        files.link(virtualRoot.path + "/docs", to: "/etc")
        XCTAssertEqual(table.claim(["lib/x.md"], for: b), .granted(["lib/x.md"]), "A link out of the worktree covers nothing here.")
    }

    func testRetargetedClaimsReportBothOwnersAndHaveNoExclusiveHolder() {
        let files = LinkedFiles()
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["draft.md"], for: a), .granted(["draft.md"]))
        XCTAssertEqual(table.claim(["report.md"], for: b), .granted(["report.md"]))

        files.link(virtualRoot.path + "/draft.md", to: "report.md")
        XCTAssertEqual(table.holders(of: "report.md"), [a, b])
        XCTAssertNil(table.holder(of: "report.md"))
        XCTAssertEqual(table.claim(["report.md"], for: a), .busy(["report.md": b]))
    }

    func testReleasingAnExactClaimLeavesTheOtherClaimHeld() {
        let files = LinkedFiles()
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["draft.md", "report.md"], for: a), .granted(["draft.md", "report.md"]))

        files.link(virtualRoot.path + "/draft.md", to: "report.md")
        XCTAssertTrue(table.release("report.md", for: a))
        XCTAssertEqual(table.paths(heldBy: a), ["draft.md"])
        XCTAssertEqual(table.holder(of: "report.md"), a)
        XCTAssertTrue(table.release("draft.md", for: a))
        XCTAssertTrue(table.isEmpty)
    }

    func testPathsAreNormalizedInsideTheWorktree() {
        XCTAssertEqual(WorktreePath.normalize("notes.md"), "notes.md")
        XCTAssertEqual(WorktreePath.normalize("./docs//guide.md\n"), "docs/guide.md")
        XCTAssertEqual(WorktreePath.normalize("src/./a.swift"), "src/a.swift")
        XCTAssertEqual(WorktreePath.normalize(" a.txt"), " a.txt", "Spaces can be part of a file name.")
        XCTAssertEqual(WorktreePath.normalize(" a.txt ", rules: .posix), " a.txt ")
        XCTAssertNil(WorktreePath.normalize(" a.txt ", rules: .windows), "Windows would open \" a.txt\".")
        for outside in ["", "  ", "/etc/passwd", "~/x", "../x", "a/../../x", "a/..", ".git/config", "a/.git/HEAD",
                        ".GIT/config", "a/.Git/HEAD", ".gIt", ".", "a\0b", "src/", "a\nb"] {
            XCTAssertNil(WorktreePath.normalize(outside), outside)
        }
    }

    func testSymlinksPointingOutsideAreCaught() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("worktree-\(UUID().uuidString)")
        let root = sandbox.appendingPathComponent("work"), outside = sandbox.appendingPathComponent("outside")
        try fm.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        try link(root.appendingPathComponent("out"), to: outside.path)
        try link(root.appendingPathComponent("up"), to: "../outside")
        try link(root.appendingPathComponent("dangling"), to: outside.appendingPathComponent("not-yet").path)
        try link(root.appendingPathComponent("docs"), to: "src")

        XCTAssertTrue(WorktreePath.staysInside("src/new.swift", root: root))
        XCTAssertTrue(WorktreePath.staysInside("docs/new.md", root: root), "A link to a folder inside is fine.")
        var table = FileLockTable(root: root)
        XCTAssertEqual(table.claim(["docs/new.md"], for: a), .granted(["src/new.md"]))
        XCTAssertEqual(table.claim(["src/new.md"], for: b), .busy(["src/new.md": a]))
        XCTAssertEqual(table.holder(of: "docs/new.md"), a)
        XCTAssertTrue(table.release("src/new.md", for: a))
        XCTAssertTrue(WorktreePath.staysInside("brand/new/file.txt", root: root))
        XCTAssertFalse(WorktreePath.staysInside("out/x.txt", root: root))
        XCTAssertFalse(WorktreePath.staysInside("up/x.txt", root: root))
        XCTAssertFalse(WorktreePath.staysInside("dangling", root: root), "Writing through it would land outside.")
    }

    func testSymlinkLoopsAreNotInside() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("loop-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try link(root.appendingPathComponent("a"), to: "b")
        try link(root.appendingPathComponent("b"), to: "a")
        XCTAssertFalse(WorktreePath.staysInside("a/x", root: root))
    }

    func testCaseAndUnicodeSpellingsShareOneLock() {
        // APFS treats these as one file, so they must be one lock.
        XCTAssertEqual(WorktreePath.lockKey("Notes.md"), WorktreePath.lockKey("notes.MD"))
        XCTAssertEqual(WorktreePath.lockKey("caf\u{E9}.txt"), WorktreePath.lockKey("cafe\u{301}.txt"))
        var table = FileLockTable(root: virtualRoot)
        XCTAssertEqual(table.claim(["Notes.md"], for: a), .granted(["Notes.md"]))
        XCTAssertEqual(table.claim(["notes.md"], for: b), .busy(["Notes.md": a]))
    }

    func testClaimsAreAllOrNothing() {
        var table = FileLockTable(root: virtualRoot)
        XCTAssertEqual(table.claim(["a.txt"], for: a), .granted(["a.txt"]))
        XCTAssertEqual(table.claim(["b.txt", "a.txt"], for: b), .busy(["a.txt": a]))
        XCTAssertNil(table.holder(of: "b.txt"), "Nothing is claimed when one file is busy.")
        XCTAssertEqual(table.claim(["b.txt", "../c"], for: b), .invalid(["../c"]))
        XCTAssertNil(table.holder(of: "b.txt"), "Nothing is claimed when one path is invalid.")
    }

    func testATaskMayClaimWhatItAlreadyHolds() {
        var table = FileLockTable(root: virtualRoot)
        _ = table.claim(["a.txt"], for: a)
        XCTAssertEqual(table.claim(["a.txt", "b.txt", "./b.txt"], for: a), .granted(["a.txt", "b.txt"]))
        XCTAssertEqual(table.paths(heldBy: a), ["a.txt", "b.txt"])
    }

    func testOnlyTheHolderCanRelease() {
        var table = FileLockTable(root: virtualRoot)
        _ = table.claim(["a.txt"], for: a)
        XCTAssertFalse(table.release("a.txt", for: b))
        XCTAssertEqual(table.holder(of: "a.txt"), a)
        XCTAssertTrue(table.release("A.TXT", for: a))
        XCTAssertNil(table.holder(of: "a.txt"))
        XCTAssertEqual(table.claim(["a.txt"], for: b), .granted(["a.txt"]))
    }

    func testReleaseAllAndClear() {
        var table = FileLockTable(root: virtualRoot)
        _ = table.claim(["a.txt", "b.txt"], for: a)
        _ = table.claim(["c.txt"], for: b)
        XCTAssertEqual(table.releaseAll(for: a), ["a.txt", "b.txt"])
        XCTAssertEqual(table.holder(of: "c.txt"), b)
        table.clear()
        XCTAssertTrue(table.isEmpty)
    }
}
