#if os(Windows)
import AIROOMCore
import AIROOMFiles
@testable import AIROOMWindowsStorage
import Foundation
import WinSDK
import XCTest

/// Claude's CL-02. A scanner can keep the last staging link alive over
/// startup, while the first later save replaces the published file.
@MainActor
final class ReviewHeldMarkerTests: XCTestCase {
    private let files = FileManager.default
    private var base: URL!
    private var root: URL { base.appendingPathComponent("new", isDirectory: true) }
    private var marker: URL { root.appendingPathComponent(".from-old-app", isDirectory: true) }
    private var state: URL { root.appendingPathComponent("state.aesgcm") }
    private var link: URL { marker.appendingPathComponent("state.aesgcm") }

    override func setUp() async throws {
        base = files.temporaryDirectory.appendingPathComponent("airoom-move-held-\(Foundation.UUID())", isDirectory: true)
        let data = base.appendingPathComponent("roaming/AIROOMNative", isDirectory: true)
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/old-main.json")
        try files.copyItem(at: source, to: data.appendingPathComponent("state.json"))
        let old = OldWindowsData(data: data, desk: base.appendingPathComponent("local/AIROOMNative/desk"))
        _ = try old.bring(trash: MoveTestBin.keep, into: root)
        try files.createDirectory(at: marker, withIntermediateDirectories: false)
        try TransactionFiles().linkExclusive(from: state, to: link)
    }

    override func tearDown() async throws {
        if let base { try files.removeItem(at: base) }
    }

    private func holdMarker() throws {
        let native = link.path.replacingOccurrences(of: "/", with: "\\")
        let handle = try XCTUnwrap(native.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        })
        guard handle != INVALID_HANDLE_VALUE else { throw CocoaError(.fileReadUnknown) }
        defer { CloseHandle(handle) }
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
        XCTAssertTrue(OldWindowsData.tidy(root) { _ in throw CocoaError(.featureUnsupported) })
        XCTAssertTrue(files.fileExists(atPath: link.path))
    }

    func testAHeldLeftoverDoesNotLockTheOwnerOutLater() throws {
        try holdMarker()
        let store = try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: nil)
        var saved = try store.load()
        _ = try XCTUnwrap(saved.conversations.first)
        saved.conversations[0].draft = "first save after migration"
        try store.save(saved)
        XCTAssertNotEqual(try TransactionFiles().entry(at: state), try TransactionFiles().entry(at: link))
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root), "second start would refuse the folder")
        OldWindowsData.tidy(root, trash: MoveTestBin.keep)
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        XCTAssertEqual(try store.load().conversations.first?.draft, "first save after migration")
    }

    func testPendingLinkCannotBeSubstitutedAfterConfirmation() throws {
        try holdMarker()
        try files.moveItem(at: link, to: base.appendingPathComponent("held"))
        try files.copyItem(at: state, to: link)
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
        XCTAssertFalse(OldWindowsData.tidy(root) { _ in XCTFail("must not recycle a different file") })
        XCTAssertTrue(files.fileExists(atPath: link.path))
    }

    func testReceiptCannotBeReusedInAReplacementMarker() throws {
        try holdMarker()
        let retired = base.appendingPathComponent("retired")
        try files.moveItem(at: marker, to: retired)
        try files.createDirectory(at: marker, withIntermediateDirectories: false)
        for name in try files.contentsOfDirectory(atPath: retired.path) {
            try files.moveItem(at: retired.appendingPathComponent(name), to: marker.appendingPathComponent(name))
        }
        try Data("a different file".utf8).write(to: state, options: .atomic)
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
        XCTAssertFalse(OldWindowsData.tidy(root) { _ in XCTFail("must not recycle a replacement marker") })
    }

    func testReceiptCannotAuthorizeADifferentRoot() throws {
        try holdMarker()
        let retired = base.appendingPathComponent("first-root")
        try files.moveItem(at: root, to: retired)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try files.moveItem(at: retired.appendingPathComponent(".from-old-app"), to: marker)
        try Data("different root".utf8).write(to: state)
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
        XCTAssertFalse(OldWindowsData.tidy(root) { _ in XCTFail("must not recycle another root's marker") })
    }

    func testMissingLiveStateStillBlocksOpening() throws {
        try holdMarker()
        try files.moveItem(at: state, to: base.appendingPathComponent("kept"))
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
        XCTAssertFalse(OldWindowsData.tidy(root) { _ in XCTFail("must not recycle the only copy") })
    }

    func testRepeatedHoldsAllowMoreThanOneSave() throws {
        let store = try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: nil)
        for attempt in 1...3 {
            try holdMarker()
            var saved = try store.load()
            _ = try XCTUnwrap(saved.conversations.first)
            saved.conversations[0].draft = "held \(attempt)"
            try store.save(saved)
            XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
        }
        XCTAssertEqual(try store.load().conversations.first?.draft, "held 3")
        XCTAssertTrue(OldWindowsData.tidy(root, trash: MoveTestBin.keep))
        XCTAssertFalse(files.fileExists(atPath: marker.path))
    }

    func testUnwritableReceiptRefusesAnUnprotectedFirstSave() throws {
        try holdMarker()
        let proof = try XCTUnwrap(files.contentsOfDirectory(at: marker, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(".published-") })
        try files.removeItem(at: proof)
        try files.createDirectory(at: proof, withIntermediateDirectories: false)
        try withExtendedLifetime(WorkspaceRoot.ReadLease(link)) {
            XCTAssertFalse(OldWindowsData.tidy(root) { _ in throw CocoaError(.featureUnsupported) })
        }
        XCTAssertEqual(try TransactionFiles().entry(at: link), try TransactionFiles().entry(at: state))
        XCTAssertTrue(OldWindowsData.tidy(root, trash: MoveTestBin.keep))
    }
}
#endif
