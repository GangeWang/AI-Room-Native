#if os(Windows)
@testable import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// CreateSymbolicLinkW is the NTFS operation behind mklink /D. Never change
/// machine policy, enable privileges or fall back to a junction in this test.
enum RecycleLinkFixture {
    static func link(_ link: URL, to target: String, directory: Bool = true) throws {
        let flags: DWORD = directory ? 1 : 0
        func create(_ options: DWORD) -> DWORD {
            PathRules.windows.native(link.path).withCString(encodedAs: UTF16.self) { name in
                PathRules.windows.native(target).withCString(encodedAs: UTF16.self) { path in
                    if CreateSymbolicLinkW(name, path, options) == 0 { return GetLastError() }
                    return 0
                }
            }
        }
        var code = create(flags | 2) // SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE
        if code == ERROR_INVALID_PARAMETER { code = create(flags) }
        if code == ERROR_PRIVILEGE_NOT_HELD { throw XCTSkip("Creating symbolic links requires Developer Mode or a permitted account.") }
        guard code == ERROR_SUCCESS else { throw NSError(domain: "Win32", code: Int(code)) }
    }
}

final class WindowsRecycleSymbolicLinkTests: XCTestCase {
    private typealias IO = WindowsRecycleFiles
    private let fm = FileManager.default
    private let files = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("sl-\(Foundation.UUID())", isDirectory: true)
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }
    private var owner: URL { root.appendingPathComponent("owner", isDirectory: true) }
    private var alias: URL { root.appendingPathComponent("alias", isDirectory: true) }
    private let draft = Data("keep my edit 🍵".utf8)

    override func setUpWithError() throws {
        try fm.createDirectory(at: owner.appendingPathComponent("project"), withIntermediateDirectories: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func deskRoundTrip(_ storage: URL, source: URL,
                               beforeRestore: (WorkspaceRecycleBin.Item, SavedState) throws -> Void) throws {
        let topic = Conversation(agent: .claude, workFolder: source.path)
        let archive = SavedState(conversations: [topic])
        let desk = try WorkspaceRecyclePolicy.desk(in: storage)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: source.path)
        let work = desk.staging.workingDirectory(topic.id)
        let pending = work.appendingPathComponent("draft.txt")
        let identity = try XCTUnwrap(files.entry(at: work))
        try draft.write(to: pending)
        let who = DeskWorkspace.RecycleOwner(id: topic.id, agent: topic.agent, workFolder: source.path, lastMessage: nil)
        _ = try desk.discard(topic: topic.id, owner: who)
        let catalog = WorkspaceRecycleCatalog(root: storage)
        XCTAssertTrue(try catalog.retainedOnOpen().isEmpty)
        let records = try catalog.contents()
        XCTAssertEqual(records.count, 2)
        let stage = try XCTUnwrap(records.first { $0.original.path == work.deletingLastPathComponent().path })
        let round = try XCTUnwrap(records.first { $0.original.path == desk.roundDirectory(topic.id).path })
        XCTAssertTrue(stage.canRestore && round.canRestore)
        XCTAssertNil(try files.entry(at: work))
        try beforeRestore(stage, archive)
        for record in [stage, round] {
            let restored = try WindowsDeskRecycleContext.restoring(record, root: storage, archive: archive) {
                try catalog.restore(record.id)
            }
            XCTAssertEqual(restored, topic.id)
        }
        XCTAssertEqual(try files.entry(at: work), identity)
        XCTAssertEqual(try Data(contentsOf: pending), draft)
        XCTAssertNil(try files.entry(at: source.appendingPathComponent("draft.txt")))
        XCTAssertTrue(desk.canUndo(topic: topic.id))
        XCTAssertTrue(try catalog.contents().isEmpty)
    }

    func testSourceBelowDirectorySymlinkKeepsItsIdentityAcrossRetargetAndRetry() throws {
        try RecycleLinkFixture.link(alias, to: owner.path)
        let other = root.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: other.appendingPathComponent("project"), withIntermediateDirectories: true)
        let source = alias.appendingPathComponent("project", isDirectory: true)
        try deskRoundTrip(data, source: source) { stage, archive in
            try WorkspaceCopies().remove(alias)
            try RecycleLinkFixture.link(alias, to: other.path)
            XCTAssertThrowsError(try WindowsDeskRecycleContext.restoring(stage, root: data, archive: archive) {
                XCTFail("A different project at the same spelling must not receive this edit.")
            })
            XCTAssertNil(try files.entry(at: stage.original))
            XCTAssertNotNil(try files.entry(at: stage.location))
            try WorkspaceCopies().remove(alias)
            try RecycleLinkFixture.link(alias, to: owner.path)
        }
    }

    func testApplicationBelowRelativeAndAbsoluteDirectorySymlinksCanRestore() throws {
        let intermediate = root.appendingPathComponent("route", isDirectory: true)
        let storage = data.appendingPathComponent("store", isDirectory: true)
        try fm.createDirectory(at: storage, withIntermediateDirectories: false)
        try RecycleLinkFixture.link(intermediate, to: data.path)
        try RecycleLinkFixture.link(alias, to: "route")
        let selected = alias.appendingPathComponent("store", isDirectory: true)
        try deskRoundTrip(selected, source: owner.appendingPathComponent("project", isDirectory: true)) { item, _ in
            let physical = try XCTUnwrap(WorkspaceRecycleBin(root: storage).contents().first { $0.id == item.id })
            XCTAssertTrue(item.original.path.hasPrefix(selected.path))
            XCTAssertEqual(try files.entry(at: item.location), try files.entry(at: physical.location))
        }
    }

    func testPrivateSymlinkAtTheSlotOrInTheStageRouteCannotAuthorizeAMove() throws {
        let destination = owner.appendingPathComponent(Foundation.UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let note = destination.appendingPathComponent("note")
        try draft.write(to: note)
        try RecycleLinkFixture.link(alias, to: data.path)
        let copies = alias.appendingPathComponent("desk/copies", isDirectory: true)
        try fm.createDirectory(at: copies.deletingLastPathComponent(), withIntermediateDirectories: false)
        try RecycleLinkFixture.link(copies, to: owner.path)
        let bin = WorkspaceRecycleBin(root: alias)
        let stage = copies.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        XCTAssertThrowsError(try bin.move(stage))
        XCTAssertEqual(try Data(contentsOf: note), draft)
        try WorkspaceCopies().remove(copies)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try draft.write(to: stage.appendingPathComponent("note"))
        let stored = try bin.move(stage)
        let item = try XCTUnwrap(bin.contents().first)
        let slot = stored.deletingLastPathComponent()
        let kept = root.appendingPathComponent("kept", isDirectory: true)
        try fm.moveItem(at: slot, to: kept)
        // Even a link to the original slot, receipt and payload is not a slot.
        try RecycleLinkFixture.link(slot, to: kept.path)
        XCTAssertThrowsError(try bin.restore(item.id))
        XCTAssertThrowsError(try bin.remove(item.id))
        XCTAssertEqual(try Data(contentsOf: kept.appendingPathComponent("item/note")), draft)
        XCTAssertEqual(try Data(contentsOf: note), draft)
    }

    func testAFileLinkOrDanglingDirectoryLinkIsNotAnAuthorizedRoot() throws {
        let note = owner.appendingPathComponent("note")
        let fileLink = root.appendingPathComponent("link.txt")
        try draft.write(to: note)
        try RecycleLinkFixture.link(fileLink, to: note.path, directory: false)
        XCTAssertThrowsError(try IO.withResolvedRoot(fileLink) { _ in XCTFail("file link") })
        try RecycleLinkFixture.link(alias, to: owner.path)
        try fm.moveItem(at: owner, to: root.appendingPathComponent("previous", isDirectory: true))
        XCTAssertThrowsError(try IO.withResolvedRoot(alias) { _ in XCTFail("dangling link") }) {
            XCTAssertEqual(IO.failure($0), .unsafe, "A broken link cannot authorize automatic restoration.")
        }
    }

    func testRootIdentityIsComparedWithThePinnedTargetAndPathIsRechecked() throws {
        try RecycleLinkFixture.link(alias, to: owner.path)
        let a = try XCTUnwrap(WindowsLandingPath.of(owner.path))
        let b = try XCTUnwrap(WindowsLandingPath.of(data.path))
        XCTAssertNotEqual(try files.entry(at: owner), try files.entry(at: data))
        XCTAssertThrowsError(try IO.withResolvedRoot(alias, landing: { _ in b }) { _ in
            XCTFail("A consistent but incorrect physical name must fail the object comparison.")
        })
        var reads = 0
        XCTAssertThrowsError(try IO.withResolvedRoot(alias, landing: { _ in
            reads += 1
            return reads == 1 ? a : b
        }) { _ in XCTFail("Resolution changed after the first read.") })
        XCTAssertEqual(reads, 2)
        try IO.withResolvedRoot(alias) { XCTAssertEqual($0.path, URL(fileURLWithPath: a).path) }
    }

    func testSelectedAndIntermediateLinksDenyRetargetingUntilTheOperationEnds() throws {
        let intermediate = root.appendingPathComponent("route", isDirectory: true)
        try RecycleLinkFixture.link(intermediate, to: owner.path)
        try RecycleLinkFixture.link(alias, to: intermediate.path)
        // Request access only. Do not write, delete or change a reparse point.
        func attempt(_ url: URL, _ access: DWORD) -> DWORD {
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
            let flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            return PathRules.windows.native(url.path).withCString(encodedAs: UTF16.self) { name in
                let handle = CreateFileW(name, access, share, nil, DWORD(OPEN_EXISTING), flags, nil)
                guard let handle, handle != INVALID_HANDLE_VALUE else { return GetLastError() }
                CloseHandle(handle)
                return 0
            }
        }
        let controls = [(alias, DWORD(GENERIC_WRITE)), (intermediate, DWORD(GENERIC_WRITE)), (owner, DWORD(DELETE))]
        for (url, access) in controls { XCTAssertEqual(attempt(url, access), 0, url.path) }
        try IO.withResolvedRoot(alias) { _ in
            for (url, access) in controls { XCTAssertEqual(attempt(url, access), DWORD(ERROR_SHARING_VIOLATION), url.path) }
        }
        for (url, access) in controls { XCTAssertEqual(attempt(url, access), 0, url.path) }
    }

    func testOnlyCanonicalVolumeTargetsMayNameTheMountedRoot() throws {
        let guid = "01234567-89ab-cdef-8123-456789abcdef"
        let name = "Volume{\(guid)}"
        func parse(_ target: String) throws -> (root: String, names: [String]) {
            let size = UInt16(target.utf16.count * 2)
            var record: [UInt16] = [3, 0xA000, size + 12, 0, 0, size, size + 2, 0]
            record.append(contentsOf: target.utf16)
            record.append(contentsOf: [0, 0])
            return try IO.localDestination(record, byteCount: record.count * 2, parent: "C:\\selected\\")
        }
        let prefix = "\\??\\" + name
        let mounted = try parse(prefix + "\\")
        XCTAssertTrue(mounted.names.isEmpty)
        XCTAssertEqual(mounted.root.lowercased(), name.lowercased() + "\\")
        XCTAssertEqual(try parse(prefix + "\\folder\\檔案").names, ["folder", "檔案"])
        for bad in [prefix, prefix + "wrong\\", prefix + "\\..\\escape", prefix + "\\file:other",
                    "\\??\\Volume{bad}\\", "\\??\\Volume{\(guid.dropLast())x}\\",
                    "\\??\\GLOBALROOT\\" + name + "\\", "\\\\?\\" + name + "\\"] {
            XCTAssertThrowsError(try parse(bad), bad)
        }
    }

    func testRemoteDrivePermitsManualRecoveryButNeverBecomesAPrivateRoot() throws {
        let topic = Conversation(agent: .claude, workFolder: owner.path)
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: owner.path)
        let who = DeskWorkspace.RecycleOwner(id: topic.id, agent: topic.agent, workFolder: owner.path, lastMessage: nil)
        // Simulate the drive kind only. No connection to an actual share.
        var queries = 0
        func classify(_ url: URL) throws {
            try IO.withResolvedRoot(url, landing: { _ in XCTFail("No lookup on a remote drive"); return nil },
                                    kindOf: { _ in queries += 1; return DWORD(DRIVE_REMOTE) }) { _ in
                XCTFail("An unchecked drive reached the private operation")
            }
        }
        XCTAssertThrowsError(try classify(data))
        let recovery = try WindowsDeskRecycleContext.capture(who, root: data, explicitDiscard: true) { source, _ in
            try classify(source)
            return try IO.identity(of: source)
        }
        XCTAssertEqual(recovery.manualReason, .missingSource)
        XCTAssertThrowsError(try WindowsDeskRecycleContext.capture(who, root: data) { source, _ in
            try classify(source)
            return try IO.identity(of: source)
        })
        XCTAssertEqual(queries, 3)
        XCTAssertTrue(try WorkspaceRecycleBin(root: data).contents().isEmpty)
        XCTAssertTrue(desk.hasCopy(topic: topic.id))
    }

    func testRemoteUnknownAndMalformedDirectoryLinksAreRejectedBeforeAnyLookup() throws {
        // Synthetic REPARSE_DATA_BUFFER records. No network path is opened.
        func parse(_ target: String, tag: UInt16 = 0x000C, flags: UInt16 = 0, offset: UInt16 = 0) throws -> [String] {
            let size = UInt16(target.utf16.count * 2)
            var record: [UInt16] = [tag, 0xA000, size + 12, 0, offset, size, 0, 0, flags, 0]
            record.append(contentsOf: target.utf16)
            return try IO.localDestination(record, byteCount: record.count * 2, parent: "C:\\selected\\links\\").names
        }
        XCTAssertEqual(try parse("\\??\\C:\\local\\space 🍵"), ["local", "space 🍵"])
        XCTAssertEqual(try parse("..\\work", flags: 1), ["selected", "work"])
        XCTAssertThrowsError(try parse("\\??\\UNC\\example.invalid\\share"))
        XCTAssertThrowsError(try parse("\\??\\" + "\\\\example.invalid\\share"))
        XCTAssertThrowsError(try parse("\\\\example.invalid\\share", flags: 1))
        XCTAssertThrowsError(try parse("\\??\\GLOBALROOT\\Device\\HarddiskVolume1"))
        XCTAssertThrowsError(try parse("\\??\\C:\\unexpected", tag: 0x001D))
        XCTAssertThrowsError(try parse("\\??\\C:\\unexpected", flags: 2))
        XCTAssertThrowsError(try parse("\\??\\C:\\unexpected", offset: 1))
        XCTAssertThrowsError(try parse("..\\..\\..\\unexpected", flags: 1))
    }
}
#endif
