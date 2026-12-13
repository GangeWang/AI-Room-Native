import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class BackupCenterTests: XCTestCase {
    private final class Access: ScopedFileAccess, @unchecked Sendable {
        private let lock = NSLock()
        private var visits = [URL]()
        var opened: [URL] {
            lock.lock(); defer { lock.unlock() }
            return visits
        }
        func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
            lock.lock()
            visits.append(url)
            lock.unlock()
            return try body()
        }
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-center-\(UUID())")
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testBothReadsUseScopedAccessEvenOnFailureAndNeverWriteInMemoryOnlyMode() throws {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let state = ArchiveState(persistence: store, runner: FakeCLIRunner([:]))
        let access = Access()
        var messages = [String]()
        let center = BackupCenter(state: state, fileAccess: access) { messages.append($0) }
        try store.save(state.archive)
        state.storageAvailable = true
        center.backup()
        let file = try XCTUnwrap(center.backupFiles().first?.url)
        _ = try center.previewBackup(file).get()
        state.storageAvailable = false
        state.memoryOnly = true
        let output = root.appendingPathComponent("export")
        XCTAssertFalse(center.exportPortable(to: output, password: "password"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        center.deleteBackup(file)
        center.backup()
        XCTAssertEqual(center.backupFiles().map(\.url), [file])
        XCTAssertThrowsError(try center.openPortable(output, password: "password").get())
        XCTAssertEqual(access.opened, [file, output])
        XCTAssertEqual(messages.count, 2)
    }
}
