@testable import AIROOMCore
import AIROOMFiles
import AIROOMWindowsStorage
import Foundation
import XCTest

final class LockedFolderTests: XCTestCase {
    func testProjectAndTransactionListsWorkWhileHostOwnsTheFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-locked-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = try DataFolderLock(root: root)
        try withExtendedLifetime(lock) {
            let store = try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: WindowsExportCryptography())
            let state = SavedState()
            try store.save(state)
            XCTAssertTrue(try TransactionFiles().children(of: root).contains { $0.lastPathComponent == ".airoom-host.lock" })
            XCTAssertTrue(try store.projectJournal.pending(in: state).isEmpty)
            XCTAssertThrowsError(try DataFolderLock(root: root)) { XCTAssertEqual($0 as? DataFolderError, .inUse) }
        }
    }
}
