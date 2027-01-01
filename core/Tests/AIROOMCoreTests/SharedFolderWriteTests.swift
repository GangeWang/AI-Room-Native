#if os(macOS)
import Foundation
import XCTest
@testable import AIROOMCore

/// /private/tmp normally gives new files group wheel. A non-member can
/// create them there but cannot restore that group with fchown.
final class SharedFolderWriteTests: XCTestCase {
    private enum Operation { case create, replace, recover }

    func testNewFileKeepsFolderGroupAndSourceMetadata() throws { try check(.create) }
    func testReplacementKeepsFolderGroupAndSourceMetadata() throws { try check(.replace) }
    func testReopenedTransactionRestoresOriginalMetadata() throws { try check(.recover) }

    private func status(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        return info
    }

    private func check(_ operation: Operation) throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }

        let target = folder.appendingPathComponent("item")
        let candidate = base.appendingPathComponent("candidate")
        let journal = base.appendingPathComponent("write-back.json")
        let attribute = "org.airoom.write-marker"
        let flags = UInt32(UF_HIDDEN | UF_NODUMP)
        let stamp = Date(timeIntervalSince1970: 1_700_001_234)
        func install(_ file: URL, _ text: String, mode: Int, date: Date) throws {
            try Data(text.utf8).write(to: file)
            XCTAssertEqual(text.withCString { setxattr(file.path, attribute, $0, text.utf8.count, 0, 0) }, 0)
            try fm.setAttributes([.posixPermissions: mode, .modificationDate: date], ofItemAtPath: file.path)
            XCTAssertEqual(chflags(file.path, flags), 0)
        }

        if operation != .create { try install(target, "original", mode: 0o640, date: stamp) }
        let modified = stamp.addingTimeInterval(300)
        try install(candidate, "proposed", mode: 0o750, date: modified)
        let recovery = DeskRecovery(folder: folder, journal: journal, targets: [:])
        let record = try recovery.prepare([.init(path: "item", before: operation == .create ? nil : target, after: candidate)],
                                          preservePermissions: true) { _, _ in [:] }
        let restoring = operation == .recover
        if restoring {
            // Simulate termination after the replacement but before commit.
            try install(target, "proposed", mode: 0o750, date: modified)
            let reopened = DeskRecovery(folder: folder, journal: journal, targets: [:])
            _ = try reopened.recover { item in
                let moved = base.appendingPathComponent(UUID().uuidString)
                try fm.moveItem(at: item, to: moved)
                return moved
            }
        } else {
            try recovery.apply(record)
        }

        let expected = restoring ? "original" : "proposed"
        let info = try status(target)
        XCTAssertEqual(try Data(contentsOf: target), Data(expected.utf8))
        XCTAssertEqual(info.st_gid, try status(folder).st_gid)
        XCTAssertEqual(info.st_mode & 0o777, restoring ? 0o640 : 0o750)
        XCTAssertEqual(info.st_flags & flags, flags)
        XCTAssertEqual(info.st_mtimespec.tv_sec, Int((restoring ? stamp : modified).timeIntervalSince1970))
        var marker = [UInt8](repeating: 0, count: 64)
        let count = getxattr(target.path, attribute, &marker, marker.count, 0, 0)
        XCTAssertEqual(String(decoding: marker.prefix(max(0, count)), as: UTF8.self), expected)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["item"])
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
    }
}
#endif
