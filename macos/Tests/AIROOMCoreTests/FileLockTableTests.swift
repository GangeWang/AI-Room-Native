import Foundation
import XCTest
@testable import AIROOMCore

final class FileLockTableTests: XCTestCase {
    private let a = UUID(), b = UUID()

    func testPathsAreNormalizedInsideTheWorktree() {
        XCTAssertEqual(WorktreePath.normalize("notes.md"), "notes.md")
        XCTAssertEqual(WorktreePath.normalize("./docs//guide.md "), "docs/guide.md")
        XCTAssertEqual(WorktreePath.normalize("src/./a.swift"), "src/a.swift")
        for outside in ["", "  ", "/etc/passwd", "~/x", "../x", "a/../../x", "a/..", ".git/config", "a/.git/HEAD", ".", "a\0b"] {
            XCTAssertNil(WorktreePath.normalize(outside), outside)
        }
    }

    func testCaseAndUnicodeSpellingsShareOneLock() {
        // APFS treats these as one file, so they must be one lock.
        XCTAssertEqual(WorktreePath.lockKey("Notes.md"), WorktreePath.lockKey("notes.MD"))
        XCTAssertEqual(WorktreePath.lockKey("caf\u{E9}.txt"), WorktreePath.lockKey("cafe\u{301}.txt"))
        var table = FileLockTable()
        XCTAssertEqual(table.claim(["Notes.md"], for: a), .granted(["Notes.md"]))
        XCTAssertEqual(table.claim(["notes.md"], for: b), .busy(["Notes.md": a]))
    }

    func testClaimsAreAllOrNothing() {
        var table = FileLockTable()
        XCTAssertEqual(table.claim(["a.txt"], for: a), .granted(["a.txt"]))
        XCTAssertEqual(table.claim(["b.txt", "a.txt"], for: b), .busy(["a.txt": a]))
        XCTAssertNil(table.holder(of: "b.txt"), "Nothing is claimed when one file is busy.")
        XCTAssertEqual(table.claim(["b.txt", "../c"], for: b), .invalid(["../c"]))
        XCTAssertNil(table.holder(of: "b.txt"), "Nothing is claimed when one path is invalid.")
    }

    func testATaskMayClaimWhatItAlreadyHolds() {
        var table = FileLockTable()
        _ = table.claim(["a.txt"], for: a)
        XCTAssertEqual(table.claim(["a.txt", "b.txt", "./b.txt"], for: a), .granted(["a.txt", "b.txt"]))
        XCTAssertEqual(table.paths(heldBy: a), ["a.txt", "b.txt"])
    }

    func testOnlyTheHolderCanRelease() {
        var table = FileLockTable()
        _ = table.claim(["a.txt"], for: a)
        XCTAssertFalse(table.release("a.txt", for: b))
        XCTAssertEqual(table.holder(of: "a.txt"), a)
        XCTAssertTrue(table.release("A.TXT", for: a))
        XCTAssertNil(table.holder(of: "a.txt"))
        XCTAssertEqual(table.claim(["a.txt"], for: b), .granted(["a.txt"]))
    }

    func testReleaseAllAndClear() {
        var table = FileLockTable()
        _ = table.claim(["a.txt", "b.txt"], for: a)
        _ = table.claim(["c.txt"], for: b)
        XCTAssertEqual(table.releaseAll(for: a), ["a.txt", "b.txt"])
        XCTAssertEqual(table.holder(of: "c.txt"), b)
        table.clear()
        XCTAssertTrue(table.isEmpty)
    }
}
