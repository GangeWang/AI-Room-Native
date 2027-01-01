import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore
#if os(Windows)
import WinSDK
#endif

/// Retry the same task and index. Only the evidence for the retained copy changes.
final class TaskArchiveReuseTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString)
    private let round = Foundation.UUID(), task = Foundation.UUID()
    private let bytes = Data("member draft".utf8)

    private func twice(setup: (URL) throws -> Void = { _ in },
                       change: (URL, URL) throws -> Void) throws -> (URL, URL) {
        let home = root.appendingPathComponent(Foundation.UUID().uuidString)
        let source = home.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let flow = ProjectFlow(title: "Archive", folder: source.path, members: [.codex])
        let tasks = try WorkspaceStaging(storage: home.appendingPathComponent("tasks"))
        let draft = try tasks.prepare(id: task, source: source).appendingPathComponent("note.txt")
        try bytes.write(to: draft)
        try setup(draft)
        let backup = TaskConflictBackup(tasks: tasks, root: home)
        // Enumeration can return /private/var for /var. Match the folder identity.
        func save() throws -> URL { try backup.save(flow, round: round, task: task) }
        let files = TransactionFiles()
        func verifyReuse(_ folder: URL) throws {
            let existing = try XCTUnwrap(files.entry(at: folder))
            XCTAssertEqual(existing.kind, .directory)
            XCTAssertEqual(try files.entry(at: save()), existing)
        }
        let first = try save()
        try verifyReuse(first)
        try change(first, draft)
        let next = try save()
        XCTAssertNotEqual(first.lastPathComponent, next.lastPathComponent)
        try verifyReuse(next)
        XCTAssertEqual(try Data(contentsOf: draft), bytes)
        XCTAssertEqual(try Data(contentsOf: next.appendingPathComponent("before-0")), bytes)
        return (first, next)
    }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: root.path) { try WorkspaceCopies().remove(root) }
    }

    func testSameLengthCompletionMarkerMustStillMatch() throws {
        var changed = Data(), original = Data()
        let (old, new) = try twice { folder, _ in
            let marker = folder.appendingPathComponent("complete")
            original = try Data(contentsOf: marker)
            changed = original
            guard !changed.isEmpty else { return XCTFail("Missing completion digest") }
            changed[0] ^= 1
            try changed.write(to: marker)
        }
        XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent("complete")), changed)
        XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("complete")), original)
    }

    func testMatchingArchiveBehindDirectoryLinkIsNotReused() throws {
        let moved = root.appendingPathComponent("outside")
        let (link, fresh) = try twice { folder, _ in
            try fm.moveItem(at: folder, to: moved)
            #if os(Windows)
            try WindowsFileFixture.junction(at: folder, to: moved)
            #else
            try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
            #endif
        }
        let files = TransactionFiles()
        XCTAssertEqual(try files.entry(at: link)?.kind, .other)
        XCTAssertEqual(try files.entry(at: fresh)?.kind, .directory)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("before-0")), bytes)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("complete")),
                       try Data(contentsOf: fresh.appendingPathComponent("complete")))
    }

    #if os(Windows)
    func testChangedDownloadOrPinningRequiresIndependentBackup() throws {
        let plain = KeptFileDetails()
        let downloaded = KeptFileDetails(mark: Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8))
        let different = KeptFileDetails(mark: Data("[ZoneTransfer]\r\nZoneId=4\r\n".utf8))
        let pinned = KeptFileDetails(flags: DWORD(FILE_ATTRIBUTE_PINNED))
        let unindexed = KeptFileDetails(flags: DWORD(FILE_ATTRIBUTE_NOT_CONTENT_INDEXED))
        for (before, after) in [(plain, downloaded), (downloaded, plain), (downloaded, different),
                                (plain, pinned), (pinned, plain), (plain, unindexed), (unindexed, plain)] {
            let (first, second) = try twice(setup: { try before.install(on: $0) }) { _, draft in
                try fm.removeItem(at: draft)
                try bytes.write(to: draft)
                try after.install(on: draft)
            }
            try before.check(first.appendingPathComponent("before-0"))
            try after.check(second.appendingPathComponent("before-0"))
        }
    }
    #endif
}
