#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// Losing the selected project must not strand an edit in its private copy.
/// A sharing violation on a still-present project is instead a retryable failure.
final class WindowsDeskOriginTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("origin-\(Foundation.UUID())", isDirectory: true)
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }
    private var parent: URL { root.appendingPathComponent("owner", isDirectory: true) }
    private var source: URL { parent.appendingPathComponent("project", isDirectory: true) }
    private let edit = Data("unapplied change 🍵".utf8)

    override func setUpWithError() throws {
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func manualRecovery(from original: URL, savedPath: String? = nil,
                                disconnect: () throws -> Void, reconnect: () throws -> Void = {}) throws {
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        let topic = Conversation(agent: .claude, workFolder: savedPath ?? original.path)
        let owner = DeskWorkspace.RecycleOwner(id: topic.id, agent: topic.agent, workFolder: topic.workFolder, lastMessage: nil)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: original.path)
        let work = desk.staging.workingDirectory(topic.id)
        let file = work.appendingPathComponent("pending.txt")
        try edit.write(to: file)
        try disconnect()
        let catalog = WorkspaceRecycleCatalog(root: data)
        guard case .unappliedChanges = try desk.leaveFolder(topic: topic.id, changesListed: true, owner: owner) else {
            return XCTFail("Changing the selected folder cannot authorize discarding an edit.")
        }
        XCTAssertThrowsError(try WindowsDeskRecycleContext.capture(owner, root: data, explicitDiscard: false))
        XCTAssertTrue(try catalog.contents().isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), edit)
        XCTAssertTrue(desk.canUndo(topic: topic.id))

        _ = try desk.discard(topic: topic.id, owner: owner)
        XCTAssertFalse(desk.hasCopy(topic: topic.id))
        XCTAssertFalse(desk.canUndo(topic: topic.id))
        try reconnect()
        let items = try WorkspaceRecycleCatalog(root: data).contents()
        XCTAssertEqual(items.count, 2)
        for item in items {
            XCTAssertEqual(item.manualReason, .missingSource)
            XCTAssertFalse(item.canRestore)
            XCTAssertThrowsError(try catalog.restore(item.id))
            XCTAssertNil(try TransactionFiles().entry(at: item.original))
        }
        let copy = try XCTUnwrap(items.first { $0.original.path == work.deletingLastPathComponent().path })
        let next = root.appendingPathComponent("next", isDirectory: true)
        try fm.createDirectory(at: next, withIntermediateDirectories: false)
        guard case .cleared = try desk.leaveFolder(topic: topic.id, changesListed: false, owner: owner) else {
            return XCTFail("The discarded copy must no longer block the next folder.")
        }
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: next.path)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        let recovered = root.appendingPathComponent("recovered.txt")
        try fm.copyItem(at: copy.location.appendingPathComponent("work/pending.txt"), to: recovered)
        for item in items { try catalog.remove(item.id) }
        XCTAssertTrue(try catalog.contents().isEmpty)
        XCTAssertEqual(try Data(contentsOf: recovered), edit)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: next.path).isEmpty)
    }

    func testSavedDriveLetterNoLongerExists() throws {
        // Model a reopened topic. Its copy was made while the project was
        // online. Use an unassigned letter, never map or disconnect a drive.
        let assigned = GetLogicalDrives()
        guard assigned != 0 else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        let letter = try XCTUnwrap((3...25).reversed().first { assigned & (DWORD(1) << $0) == 0 })
        let drive = String(try XCTUnwrap(UnicodeScalar(65 + letter))) + ":\\"
        guard drive.withCString(encodedAs: UTF16.self, { GetDriveTypeW($0) }) == DWORD(DRIVE_NO_ROOT_DIR) else {
            return XCTFail("The unassigned drive changed while setting up the saved path.")
        }
        try manualRecovery(from: source, savedPath: drive + root.lastPathComponent + "\\project", disconnect: {})
    }

    private func exerciseBrokenLink(_ createLink: (URL) throws -> Void) throws {
        let alias = root.appendingPathComponent("link", isDirectory: true)
        let moved = root.appendingPathComponent("unplugged", isDirectory: true)
        try createLink(alias)
        try manualRecovery(from: alias.appendingPathComponent("project", isDirectory: true), disconnect: {
            try fm.moveItem(at: parent, to: moved)
        }, reconnect: {
            try fm.moveItem(at: moved, to: parent)
        })
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: source.path).isEmpty)
    }

    func testRenamedJunctionTargetAllowsManualRecoveryOnly() throws {
        try exerciseBrokenLink { try WindowsFileFixture.junction(at: $0, to: parent) }
    }

    func testRenamedSymlinkTargetAllowsManualRecoveryOnly() throws {
        try exerciseBrokenLink { try RecycleLinkFixture.link($0, to: parent.path) }
    }

    func testFileInPlaceOfProjectIsPreservedDuringManualRecovery() throws {
        let unrelated = Data("not a working copy".utf8)
        let file = parent.appendingPathComponent("project", isDirectory: false)
        try manualRecovery(from: source, disconnect: {
            try fm.moveItem(at: source, to: root.appendingPathComponent("previous", isDirectory: true))
            try unrelated.write(to: file)
        })
        XCTAssertEqual(try Data(contentsOf: file), unrelated)
    }

    func testBusySourceKeepsTheEditedCopyUntilAFullRestoreIsPossible() throws {
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        let topic = Conversation(agent: .claude, workFolder: source.path)
        let owner = DeskWorkspace.RecycleOwner(id: topic.id, agent: topic.agent, workFolder: topic.workFolder, lastMessage: nil)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: source.path)
        let work = desk.staging.workingDirectory(topic.id)
        let pending = work.appendingPathComponent("pending.txt")
        try edit.write(to: pending)
        let catalog = WorkspaceRecycleCatalog(root: data)
        do {
            let handle = PathRules.windows.native(source.path).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_LIST_DIRECTORY), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
            defer { CloseHandle(handle) }
            XCTAssertThrowsError(try WindowsDeskRecycleContext.capture(owner, root: data, explicitDiscard: true)) {
                XCTAssertEqual(WindowsRecycleFiles.failure($0), .busy)
            }
            XCTAssertThrowsError(try desk.discard(topic: topic.id, owner: owner)) {
                XCTAssertEqual(($0 as? WindowsRecycleFailure)?.reason, .inUse)
            }
            XCTAssertTrue(try catalog.contents().isEmpty)
            XCTAssertEqual(try Data(contentsOf: pending), edit)
            XCTAssertTrue(desk.canUndo(topic: topic.id))
        }
        _ = try desk.discard(topic: topic.id, owner: owner)
        let items = try catalog.contents()
        let stage = try XCTUnwrap(items.first { $0.original.path == work.deletingLastPathComponent().path })
        let snapshot = try XCTUnwrap(items.first { $0.original.path == desk.roundDirectory(topic.id).path })
        for item in [stage, snapshot] {
            XCTAssertTrue(item.canRestore)
            XCTAssertNil(item.manualReason)
            let restored = try WindowsDeskRecycleContext.restoring(item, root: data, archive: SavedState(conversations: [topic])) {
                try catalog.restore(item.id)
            }
            XCTAssertEqual(restored, topic.id)
        }
        XCTAssertTrue(desk.canUndo(topic: topic.id))
        XCTAssertEqual(try Data(contentsOf: pending), edit)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: source.path).isEmpty)
    }
}
#endif
