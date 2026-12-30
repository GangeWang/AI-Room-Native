#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// A directory junction, never a new volume mount. The GUID spelling is
/// obtained from a real handle to the test directory on the same volume.
enum RecycleVolumeFixture {
    private static func check(_ ok: Bool) throws {
        if !ok { throw NSError(domain: "Win32", code: Int(GetLastError())) }
    }

    static func junction(_ link: URL, to sibling: URL) throws {
        let rules = PathRules.windows
        guard rules.isSame(link.deletingLastPathComponent().path, sibling.deletingLastPathComponent().path),
              rules.isPlainName(link.lastPathComponent), rules.isPlainName(sibling.lastPathComponent) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let physical = try volumePath(sibling)
        // Never set a bare Volume{GUID}\ target. Use only this existing
        // child directory, with no call to the volume mount manager.
        guard physical.hasPrefix("\\\\?\\Volume{"), physical.hasSuffix("\\" + sibling.lastPathComponent) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        try make(link, substitute: "\\??\\" + physical.dropFirst(4), display: rules.native(sibling.path))
    }

    private static func volumePath(_ directory: URL) throws -> String {
        let handle = PathRules.windows.native(directory.path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { CloseHandle(handle) }
        var output = [WCHAR](repeating: 0, count: 32_768)
        let count = GetFinalPathNameByHandleW(handle, &output, DWORD(output.count), DWORD(FILE_NAME_NORMALIZED | VOLUME_NAME_GUID))
        try check(count > 0 && count < output.count)
        return String(decoding: output.prefix(Int(count)), as: UTF16.self)
    }

    /// The drive-root case uses the ordinary DOS spelling of the current
    /// sandbox drive. Only a single empty link directory is created.
    static func driveJunction(_ link: URL, drive: String) throws {
        let rules = PathRules.windows
        guard let (root, _) = rules.rooted(link.path), root == drive, drive.count == 3 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let native = rules.native(drive)
        try make(link, substitute: "\\??\\" + native, display: native)
    }

    private static func make(_ link: URL, substitute: String, display: String) throws {
        let targetBytes = substitute.utf16.count * 2, displayBytes = display.utf16.count * 2
        let length = 8 + targetBytes + 2 + displayBytes + 2
        guard length + 8 <= 16_384 else { throw CocoaError(.fileWriteInvalidFileName) }
        // IO_REPARSE_TAG_MOUNT_POINT and its two NUL-terminated UTF-16 names.
        var record: [WCHAR] = [3, 0xA000, WCHAR(length), 0, 0, WCHAR(targetBytes),
                               WCHAR(targetBytes + 2), WCHAR(displayBytes)]
        record.append(contentsOf: substitute.utf16)
        record.append(0)
        record.append(contentsOf: display.utf16)
        record.append(0)
        try FileManager.default.createDirectory(at: link, withIntermediateDirectories: false)
        let handle = PathRules.windows.native(link.path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { CloseHandle(handle) }
        var count: DWORD = 0
        try check(DeviceIoControl(handle, 0x0009_00A4, &record, DWORD(length + 8), nil, 0, &count, nil))
    }
}

final class WindowsRecycleVolumeTests: XCTestCase {
    private let fm = FileManager.default
    private let files = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("v504-\(Foundation.UUID())", isDirectory: true)
    private var alias: URL { root.appendingPathComponent("link", isDirectory: true) }
    private var owner: URL { root.appendingPathComponent("owner", isDirectory: true) }
    private var source: URL { owner.appendingPathComponent("site", isDirectory: true) }
    private var storage: URL { root.appendingPathComponent("store", isDirectory: true) }

    override func setUpWithError() throws {
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: storage, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        // Unlink the single junction without ever enumerating its contents.
        // If this fails, leave the fixture alone, including its parent.
        if try files.entry(at: alias) != nil {
            guard PathRules.windows.native(alias.path).withCString(encodedAs: UTF16.self, { RemoveDirectoryW($0) })
            else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        }
        try WorkspaceCopies().remove(root)
    }

    func testVolumeGUIDAncestorKeepsTheSourceAndRestoresAnEditedDeskCopy() throws {
        try RecycleVolumeFixture.junction(alias, to: owner)
        try roundTrip(data: storage, selected: alias.appendingPathComponent("site", isDirectory: true))
    }

    func testApplicationDataThroughAVolumeGUIDJunctionRestoresBothCopies() throws {
        try RecycleVolumeFixture.junction(alias, to: storage)
        try roundTrip(data: alias, selected: source)
    }

    func testMountedDataRejectsAJunctionAtPrivateDeskCopiesForInspectionAndReceipts() throws {
        try RecycleVolumeFixture.junction(alias, to: storage)
        let privateFolder = storage.appendingPathComponent("desk/copies", isDirectory: true)
        let copies = alias.appendingPathComponent("desk/copies", isDirectory: true)
        let receipts = copies.appendingPathComponent("receipts", isDirectory: true)
        try fm.createDirectory(at: privateFolder, withIntermediateDirectories: true)
        let expected = try XCTUnwrap(files.entry(at: privateFolder))
        try WindowsRecycleFiles.withDirectory(copies, under: alias) { XCTAssertTrue($0.matches(expected)) }
        let data = Data("private receipt".utf8)
        let written = try WindowsRecycleFiles.writeReceipt(data, named: "receipt", in: receipts,
                                                          under: alias, request: Foundation.UUID())
        XCTAssertEqual(try Data(contentsOf: written), data)

        let marker = Data("untouched".utf8)
        let other = source.appendingPathComponent("owner.txt")
        try marker.write(to: other)
        let before = try XCTUnwrap(files.entry(at: other))
        let moved = storage.appendingPathComponent("saved", isDirectory: true)
        try fm.moveItem(at: privateFolder, to: moved)
        try WindowsFileFixture.junction(at: privateFolder, to: source)
        defer {
            XCTAssertTrue(PathRules.windows.native(privateFolder.path).withCString(encodedAs: UTF16.self) {
                RemoveDirectoryW($0)
            })
        }
        XCTAssertThrowsError(try WindowsRecycleFiles.withDirectory(copies, under: alias) { _ in
            XCTFail("Only the selected data root may redirect to another directory.")
        }) { XCTAssertEqual($0 as? WindowsRecycleFiles.Failure, .unsafe) }
        XCTAssertThrowsError(try WindowsRecycleFiles.writeReceipt(data, named: "receipt", in: receipts,
                                                                 under: alias, request: Foundation.UUID()))
        XCTAssertEqual(try files.children(of: source).map(\.lastPathComponent), ["owner.txt"])
        XCTAssertEqual(try files.entry(at: other), before)
        XCTAssertEqual(try Data(contentsOf: other), marker)
        XCTAssertEqual(try files.entry(at: moved), expected)
    }

    func testJunctionLandingExactlyAtADriveRootCanPinAndRestoreTheTestSource() throws {
        let actual = try XCTUnwrap(WindowsLandingPath.of(source.path))
        let (drive, names) = try XCTUnwrap(PathRules.windows.rooted(actual))
        guard !names.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
        try RecycleVolumeFixture.driveJunction(alias, drive: drive)
        try WindowsRecycleFiles.withResolvedRoot(alias) { resolved in
            XCTAssertTrue(PathRules.windows.isSame(resolved.path, drive))
        }
        let selected = names.reduce(alias) { $0.appendingPathComponent($1, isDirectory: true) }
        try roundTrip(data: storage, selected: selected)
    }

    private func roundTrip(data: URL, selected: URL) throws {
        // Never pass a volume root or a different project into staging.
        let physical = try XCTUnwrap(files.entry(at: source))
        guard selected.lastPathComponent == "site", try files.entry(at: selected) == physical else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let topic = Conversation(agent: .claude, workFolder: selected.path)
        let archive = SavedState(conversations: [topic])
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: selected.path)
        let work = desk.staging.workingDirectory(topic.id)
        let file = work.appendingPathComponent("draft.txt")
        let edit = Data("new content 🍵".utf8)
        try edit.write(to: file)
        let identity = try XCTUnwrap(files.entry(at: work))
        let who = DeskWorkspace.RecycleOwner(id: topic.id, agent: topic.agent, workFolder: selected.path, lastMessage: nil)
        _ = try desk.discard(topic: topic.id, owner: who)
        XCTAssertNil(try files.entry(at: work))
        let catalog = WorkspaceRecycleCatalog(root: data)
        let items = try catalog.contents()
        XCTAssertEqual(items.count, 2)
        let stage = try XCTUnwrap(items.first { $0.original.path == work.deletingLastPathComponent().path })
        let round = try XCTUnwrap(items.first { $0.original.path == desk.roundDirectory(topic.id).path })
        for item in [stage, round] {
            XCTAssertTrue(item.canRestore)
            XCTAssertNil(item.manualReason)
            let restored = try WindowsDeskRecycleContext.restoring(item, root: data, archive: archive) {
                try catalog.restore(item.id)
            }
            XCTAssertEqual(restored, topic.id)
        }
        XCTAssertEqual(try files.entry(at: work), identity)
        XCTAssertEqual(try Data(contentsOf: file), edit)
        XCTAssertTrue(desk.canUndo(topic: topic.id))
        XCTAssertTrue(try catalog.contents().isEmpty)
        XCTAssertEqual(try files.entry(at: source), physical)
        XCTAssertTrue(try files.children(of: source).isEmpty)
    }
}
#endif
