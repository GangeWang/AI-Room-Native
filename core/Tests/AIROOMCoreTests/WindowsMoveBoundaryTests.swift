#if os(Windows)
import AIROOMFiles
import AIROOMWindowsStorage
import Foundation
import XCTest

/// The host and migration API must agree on the location of both installations.
@MainActor
final class WindowsMoveBoundaryTests: XCTestCase {
    func testAnAliasOfTheOldFolderCannotBecomeTheNewOne() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("airoom-move-\(UUID())")
        let source = root.appendingPathComponent("source")
        let alias = root.appendingPathComponent("alias")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? WorkspaceCopies().remove(root) }
        try Data("{}".utf8).write(to: source.appendingPathComponent("state.json"))
        try WindowsFileFixture.junction(at: alias, to: source)
        let old = OldWindowsData(data: source, desk: root.appendingPathComponent("desk"))
        XCTAssertThrowsError(try OldWindowsData.destination(alias.path, outside: old))
        XCTAssertThrowsError(try old.bring(into: alias)) {
            XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: source.path), ["state.json"])
    }

    func testLinkedContainersAndMemberRootsAreNeitherFollowedNorSilentlyOmitted() throws {
        let fm = FileManager.default
        for path in ["desk/members", "desk/members/claude", "desk/members/claude/home",
                     "desk/copies", "desk/rounds", "data/attachments", "data/flows", "data/flows/\(UUID())/tasks"] {
            let root = fm.temporaryDirectory.appendingPathComponent("airoom-move-\(UUID())")
            let outside = root.appendingPathComponent("outside")
            let source = root.appendingPathComponent("data")
            let destination = root.appendingPathComponent("new")
            let link = root.appendingPathComponent(path)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            defer { try? WorkspaceCopies().remove(root) }
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try WindowsFileFixture.junction(at: link, to: outside)
            try Data("{}".utf8).write(to: source.appendingPathComponent("state.json"))
            let note = outside.appendingPathComponent("other.txt")
            try Data("unrelated".utf8).write(to: note)
            let old = OldWindowsData(data: source, desk: root.appendingPathComponent("desk"))
            XCTAssertThrowsError(try old.bring(into: destination), path) {
                guard case OldWindowsDataError.unreadable = $0 else { return XCTFail("\($0)") }
            }
            XCTAssertFalse(fm.fileExists(atPath: destination.appendingPathComponent("state.aesgcm").path))
            XCTAssertEqual(try Data(contentsOf: note), Data("unrelated".utf8))
        }
    }
}
#endif
