import AIROOMWindowsStorage
import Foundation
import XCTest

/// The packaging rehearsal preserves a real process interruption without using
/// the system Recycle Bin. Exercise the production cleanup with a local bin.
@MainActor
final class InterruptedMoveTests: XCTestCase {
    func testSetAsideEveryPartBeforeRetryingTheSameDestination() async throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("airoom-cutover-\(UUID())", isDirectory: true)
        let data = base.appendingPathComponent("roaming/AIROOMNative", isDirectory: true)
        let desk = base.appendingPathComponent("local/AIROOMNative/desk", isDirectory: true)
        let old = OldWindowsData(data: data, desk: desk)
        let source = data.appendingPathComponent("state.json")
        let original = try Data(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("Fixtures/old-main.json"))
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }
        try original.write(to: source)

        for empty in [true, false] {
            let destination = base.appendingPathComponent("new-\(empty)", isDirectory: true)
            let bin = base.appendingPathComponent("kept-\(empty)", isDirectory: true)
            let marker = ".from-old-app"
            try files.createDirectory(at: bin, withIntermediateDirectories: true)
            try files.createDirectory(at: destination.appendingPathComponent(marker), withIntermediateDirectories: true)
            let lock = try DataFolderLock(root: destination)
            defer { withExtendedLifetime(lock) {} }
            var entries = [marker]
            let pieces = [
                "attachments/a", "desk/members/claude/home/note", "flows/round/work",
                "device-key.dpapi", "device-key.spare.dpapi", "\(marker)/state.aesgcm"
            ]
            if !empty {
                for name in pieces {
                    let url = destination.appendingPathComponent(name)
                    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(name.utf8).write(to: url)
                    let root = String(try XCTUnwrap(name.split(separator: "/").first))
                    if !entries.contains(root) { entries.append(root) }
                }
            }
            var saved: [String] = []
            let kept = try OldWindowsData.abandon(in: destination) { part in
                XCTAssertTrue(OldWindowsData.isUnfinished(in: destination))
                try files.moveItem(at: part, to: bin.appendingPathComponent(part.lastPathComponent))
                saved.append(part.lastPathComponent)
            }
            XCTAssertNil(kept)
            XCTAssertEqual(saved.last, marker)
            XCTAssertEqual(saved.sorted(), entries.sorted())
            XCTAssertFalse(OldWindowsData.isUnfinished(in: destination))
            // A failed assertion must not fall through to the real Recycle Bin.
            guard !files.fileExists(atPath: destination.appendingPathComponent(marker).path) else {
                XCTFail("The unfinished move marker still exists.")
                return
            }
            let report = try old.bring(into: destination)
            XCTAssertTrue(report.paused)
            XCTAssertEqual(report.messages, 1)
            XCTAssertEqual(try Data(contentsOf: source), original)
            XCTAssertTrue(files.fileExists(atPath: destination.appendingPathComponent("state.aesgcm").path))
            if !empty {
                for name in pieces {
                    XCTAssertEqual(try Data(contentsOf: bin.appendingPathComponent(name)), Data(name.utf8))
                }
            }
        }
    }
}
