import XCTest
#if os(Windows)
import AIROOMFiles
#endif
@testable import AIROOMCore

final class InterruptedMaterialTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("material-test-\(UUID())")
    private let fm = FileManager.default
    private let old = UUID(), fresh = UUID()

    override func tearDown() { try? fm.removeItem(at: root) }

    private func store(at url: URL? = nil) throws -> LocalStateStore {
        try LocalStateStore(root: url ?? root, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
    }

    // Leave the same on-disk layout an interrupted process would leave, with no defer/cleanup.
    private func staged() throws -> URL {
        let active = try store()
        var state = SavedState()
        state.settings.userName = "original"
        try active.save(state)
        try active.storeAttachment(Data([1]), id: old)
        _ = try active.backup()
        let folder = try MaterialTransaction(root: root).begin(ids: [fresh], encrypted: true)
        let staging = try store(at: folder)
        state.settings.userName = "updated"
        try staging.save(state)
        try staging.storeAttachment(Data([2]), id: fresh)
        return folder
    }

    private func check(_ folder: URL, committed: Bool, data: Data? = nil) throws {
        let reopened = try store()
        let password = "fixture-material"
        let bytes = try reopened.exportPortable(password: password, rounds: 10_000)
        let exported = try PortableExportCodec.open(bytes, password: password, using: fixtureExportCrypto)
        XCTAssertEqual(exported.state.settings.userName, committed ? "updated" : "original")
        XCTAssertEqual(exported.attachments[old.uuidString], Data([1]))
        XCTAssertEqual(exported.attachments[fresh.uuidString], data)
        XCTAssertEqual(try store().load().settings.userName, exported.state.settings.userName)
        XCTAssertEqual(Set(try reopened.attachmentIDs()), data == nil ? [old] : [old, fresh])
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
    }

    func testInterruptedBeforeInstallation() throws {
        try check(staged(), committed: false)
    }

    func testInterruptedAfterInstallationAndFailedRollback() throws {
        let folder = try staged()
        let transaction = MaterialTransaction(root: root, removeLink: { _ in throw CocoaError(.fileWriteNoPermission) })
        try transaction.install(fresh, from: folder)
        XCTAssertThrowsError(try transaction.finish(folder)) { error in
            XCTAssertTrue((error as? AttachmentRollbackError)?.remaining.first?.contains(self.fresh.uuidString) == true)
        }
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
        XCTAssertFalse(try store().hasPendingAttachmentRepair())
        XCTAssertThrowsError(try store().loadAttachment(id: fresh)) {
            XCTAssertTrue($0 is MaterialTransaction.Unpublished)
        }
        XCTAssertEqual(try store().loadAttachment(id: old), Data([1]))
        XCTAssertEqual(try store().load().settings.userName, "original")
        try check(folder, committed: false)
    }

    func testExportRecoversBeforeEnumeratingAttachments() throws {
        let folder = try staged()
        try MaterialTransaction(root: root).install(fresh, from: folder)
        try check(folder, committed: false)
    }

    func testInterruptedAfterPublicationAndFailedStageCleanup() throws {
        let folder = try staged()
        let transaction = MaterialTransaction(root: root, removeStage: { _ in throw CocoaError(.fileWriteNoPermission) })
        try transaction.install(fresh, from: folder)
        let stagedState = folder.appendingPathComponent("state.aesgcm")
        let liveState = root.appendingPathComponent("state.aesgcm")
        #if os(Windows)
        // The Windows C runtime refuses to rename over an existing file.
        try FilePublication.publish(stagedState, to: liveState)
        #else
        XCTAssertEqual(rename(stagedState.path, liveState.path), 0)
        #endif
        XCTAssertFalse(fm.fileExists(atPath: stagedState.path))
        try transaction.finish(folder)
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
        try check(folder, committed: true, data: Data([2]))
    }

    func testUnmarkedFoldersAndAReplacementWithTheSameNameAreKept() throws {
        let folder = try staged()
        try MaterialTransaction(root: root).install(fresh, from: folder)
        XCTAssertThrowsError(try store().storeAttachment(Data([9]), id: fresh)) {
            XCTAssertTrue($0 is MaterialTransaction.Unpublished)
        }
        // Replace the link from outside the affected store. Its own writer
        // must no longer overwrite an installed but unpublished attachment.
        let external = root.appendingPathComponent("alternate")
        try store(at: external).storeAttachment(Data([9]), id: fresh)
        let path = "attachments/\(fresh).aesgcm"
        try fm.removeItem(at: root.appendingPathComponent(path))
        try fm.moveItem(at: external.appendingPathComponent(path), to: root.appendingPathComponent(path))
        let unrelated = root.appendingPathComponent(".material-\(UUID())")
        try fm.createDirectory(at: unrelated, withIntermediateDirectories: false)
        try check(folder, committed: false, data: Data([9]))
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
    }
}
