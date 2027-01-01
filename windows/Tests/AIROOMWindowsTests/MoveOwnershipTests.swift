import AIROOMFiles
@testable import AIROOMWindowsStorage
import Foundation
import struct Foundation.UUID
import WinSDK
import XCTest

/// Only the migration's own outputs may be published or removed. Another
/// writer is independent of DataFolderLock, even in a newly created folder.
@MainActor final class MoveOwnershipTests: XCTestCase {
    private let files = FileManager.default
    private let external = Data("another writer".utf8)
    private let id = "11111111-2222-3333-4444-555555555555.aesgcm"
    private var base: URL!
    private var data: URL { base.appendingPathComponent("old") }
    private var desk: URL { base.appendingPathComponent("old-desk") }
    private var root: URL { base.appendingPathComponent("new") }
    private var marker: URL { root.appendingPathComponent(".from-old-app") }
    private var old: OldWindowsData { OldWindowsData(data: data, desk: desk) }

    override func setUp() async throws {
        base = files.temporaryDirectory.appendingPathComponent("airoom-move-\(UUID())", isDirectory: true)
        try put(Data("{}".utf8), at: data.appendingPathComponent("state.json"))
    }

    override func tearDown() async throws { if let base { try WorkspaceCopies().remove(base) } }

    private func put(_ bytes: Data, at path: URL) throws {
        try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: path, options: .withoutOverwriting)
    }

    private func checkForeignFile(_ path: String, at when: OldWindowsData.Step) throws {
        let file = marker.appendingPathComponent(path)
        var created: TransactionFiles.Entry?
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root) { step in
            if step == when {
                do {
                    try self.put(self.external, at: file)
                    created = try TransactionFiles().entry(at: file)
                } catch { XCTFail("Could not prepare the synthetic file: \(error)") }
            }
        }) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertNotNil(created)
        XCTAssertEqual(try TransactionFiles().entry(at: file), created)
        XCTAssertEqual(try Data(contentsOf: file), external)
        XCTAssertEqual(try Data(contentsOf: data.appendingPathComponent("state.json")), Data("{}".utf8))
        XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
    }

    func testUnexpectedSubdirectoryCannotBeDeletedBySuccessfulCleanup() throws {
        try checkForeignFile("another-project/note.txt", at: .checking)
    }

    func testAnExistingStagingSaveIsNotOverwritten() throws {
        try checkForeignFile("state.aesgcm", at: .checking)
    }

    func testAnExistingStagingAttachmentIsNotOverwritten() throws {
        try put(Data("source".utf8), at: data.appendingPathComponent("attachments/" + id))
        try checkForeignFile("attachments/" + id, at: .attachments)
    }

    func testAnotherWritersLockIsNotTakenOrDeleted() throws {
        try checkForeignFile(".airoom-material.lock", at: .checking)
    }

    private func preparationLock() throws -> URL {
        let work = try TransactionFiles().children(of: marker).filter { $0.lastPathComponent.hasPrefix("prepared-") }
        XCTAssertEqual(work.count, 1)
        return try XCTUnwrap(work.first).appendingPathComponent(".airoom-material.lock")
    }

    func testAttachmentMovePinsOnePrivateLockUntilPublicationAndReleasesItForCleanup() throws {
        let attachment = data.appendingPathComponent("attachments/" + id)
        try put(external, at: attachment)
        let displaced = base.appendingPathComponent("displaced-lock")
        let disk = TransactionFiles()
        var identities: [TransactionFiles.Entry] = []
        let report = try old.bring(trash: MoveTestBin.keep, into: root) { step in
            guard step != .state else { return }
            do {
                let lock = try self.preparationLock()
                let identity = try disk.entry(at: lock)
                if step == .attachments {
                    XCTAssertNil(identity)
                    return
                }
                let opened = try XCTUnwrap(identity)
                XCTAssertEqual(opened.kind, .regular)
                identities.append(opened)
                // The store can reopen for read/write, but nobody may
                // rename this empty file and put a different lock there.
                XCTAssertThrowsError(try self.files.moveItem(at: lock, to: displaced))
                XCTAssertEqual(try disk.entry(at: lock), opened)
                XCTAssertNil(try disk.entry(at: displaced))
            } catch { XCTFail("Could not inspect the prepared lock: \(error)") }
        }
        XCTAssertEqual(report.attachments, 1)
        XCTAssertEqual(identities.count, 2)
        XCTAssertEqual(identities.first, identities.last)
        XCTAssertNotNil(try disk.entry(at: live))
        XCTAssertNil(try disk.entry(at: marker))
        XCTAssertNil(try disk.entry(at: root.appendingPathComponent(".airoom-material.lock")))
        XCTAssertEqual(try disk.read(attachment), external)
    }

    func testACompetingLockInThePrivateStoreIsNotAdopted() throws {
        try put(Data("attachment".utf8), at: data.appendingPathComponent("attachments/" + id))
        let disk = TransactionFiles()
        var inserted: TransactionFiles.Entry?
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root) { step in
            guard step == .attachments else { return }
            do {
                let lock = try self.preparationLock()
                try self.put(self.external, at: lock)
                inserted = try disk.entry(at: lock)
            } catch { XCTFail("Could not prepare a competing lock: \(error)") }
        }) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertNotNil(inserted)
        let lock = try preparationLock()
        XCTAssertEqual(try disk.entry(at: lock), inserted)
        XCTAssertEqual(try disk.read(lock), external)
        XCTAssertNil(try disk.entry(at: live))
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
    }

    private func changeLock(namedStream: Bool) throws {
        let disk = TransactionFiles()
        var changed: TransactionFiles.Entry?
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root) { step in
            guard step == .checking else { return }
            do {
                let lock = try self.preparationLock()
                let path = try XCTUnwrap(WindowsLandingPath.extended(lock)) + (namedStream ? ":fixture" : "")
                let handle = path.withCString(encodedAs: UTF16.self) {
                    CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil,
                                namedStream ? DWORD(CREATE_NEW) : DWORD(OPEN_EXISTING), 0, nil)
                }
                guard let handle, handle != INVALID_HANDLE_VALUE else { return XCTFail("Cannot open fixture lock") }
                defer { CloseHandle(handle) }
                var byte: UInt8 = 42
                var count: DWORD = 0
                guard WriteFile(handle, &byte, 1, &count, nil), count == 1 else { return XCTFail("Cannot write fixture byte") }
                changed = try disk.entry(at: lock)
            } catch { XCTFail("Could not modify the prepared lock: \(error)") }
        }) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertNotNil(changed)
        let lock = try preparationLock()
        XCTAssertEqual(try disk.entry(at: lock), changed)
        if namedStream { XCTAssertEqual(try stream(lock, write: false), 42) }
        else { XCTAssertEqual(try disk.read(lock), Data([42])) }
        XCTAssertNil(try disk.entry(at: live))
        XCTAssertNil(try disk.entry(at: lock.deletingLastPathComponent().appendingPathComponent("state.aesgcm")))
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
    }

    func testPrivateLockWithNewDataStopsBeforeTheStateIsPrepared() throws {
        try changeLock(namedStream: false)
    }

    func testPrivateLockWithNewStreamStopsBeforeTheStateIsPrepared() throws {
        try changeLock(namedStream: true)
    }

    func testAThirdPartyFolderIsNotPublishedAsAMemberHome() throws {
        try checkForeignFile("desk/members/claude/home/other.txt", at: .folders)
        XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent("desk").path))
    }

    func testACompetingMarkerCreatedBeforePreparationIsNotAdopted() throws {
        try checkForeignFile("note.txt", at: .state)
    }

    func testMarkerIsPinnedUntilPublication() throws {
        let displaced = root.appendingPathComponent("displaced")
        var checked = false
        _ = try old.bring(trash: MoveTestBin.keep, into: root) { step in
            guard step == .checking else { return }
            checked = true
            do { try self.files.moveItem(at: self.marker, to: displaced) }
            catch { return }
            XCTFail("Another writer moved the active staging directory")
            try? self.put(self.external, at: self.marker.appendingPathComponent("note.txt"))
        }
        XCTAssertTrue(checked)
        XCTAssertFalse(files.fileExists(atPath: displaced.path))
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        XCTAssertTrue(files.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
    }

    func testAbandonCannotClaimAFileWhereOnlyADirectoryWouldBeInstalled() throws {
        let other = root.appendingPathComponent("desk")
        try put(external, at: other)
        try put(Data(), at: marker.appendingPathComponent("state.aesgcm"))
        try put(Data(), at: root.appendingPathComponent("attachments/half"))
        var attempts = 0
        XCTAssertThrowsError(try OldWindowsData.abandon(in: root) { _ in attempts += 1 }) {
            XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse)
        }
        XCTAssertEqual(attempts, 0)
        XCTAssertEqual(try Data(contentsOf: other), external)
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
    }

    func testAbandonStopsBeforeMovingAnotherEntryWithTheSameName() throws {
        let first = root.appendingPathComponent("attachments")
        let next = root.appendingPathComponent("desk")
        try put(Data(), at: marker.appendingPathComponent("state.aesgcm"))
        for part in [first, next] { try put(Data(), at: part.appendingPathComponent("half")) }
        XCTAssertThrowsError(try OldWindowsData.abandon(in: root) { item in
            try self.files.moveItem(at: item, to: self.base.appendingPathComponent("bin-" + item.lastPathComponent))
            if item.lastPathComponent == "attachments" {
                try self.files.moveItem(at: next, to: self.base.appendingPathComponent("prior-desk"))
                try self.put(self.external, at: next.appendingPathComponent("mine"))
            }
        }) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertEqual(try Data(contentsOf: next.appendingPathComponent("mine")), external)
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
    }
    func testAbandonDoesNotAdoptAFileAfterAnUncertainTrashResult() throws {
        let part = root.appendingPathComponent("device-key.dpapi")
        try put(Data(), at: marker.appendingPathComponent("state.aesgcm"))
        try put(Data("half".utf8), at: part)
        XCTAssertThrowsError(try OldWindowsData.abandon(in: root) { item in
            try MoveTestBin.keep(item)
            try self.put(self.external, at: item)
            throw CocoaError(.fileWriteUnknown)
        }) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertEqual(try Data(contentsOf: part), external)
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
    }

    func testAnEmptyInterruptedMarkerCanBeSetAsideAndRetriedWithoutABin() throws {
        try files.createDirectory(at: marker, withIntermediateDirectories: true)
        let kept = try XCTUnwrap(OldWindowsData.abandon(in: root) { _ in throw CocoaError(.featureUnsupported) })
        XCTAssertTrue(files.fileExists(atPath: kept.appendingPathComponent(".from-old-app").path))
        XCTAssertTrue(try OldWindowsData.isNew(root))
        _ = try old.bring(trash: MoveTestBin.keep, into: root)
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
        XCTAssertTrue(files.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
        XCTAssertFalse(files.fileExists(atPath: marker.path))
    }

    func testTidyRetainsTheOriginalWhenTheBinIsUnavailable() throws {
        let live = root.appendingPathComponent("state.aesgcm")
        let staged = marker.appendingPathComponent("state.aesgcm")
        try put(Data("published".utf8), at: staged)
        try put(external, at: marker.appendingPathComponent("another.txt"))
        try TransactionFiles().linkExclusive(from: staged, to: live)
        OldWindowsData.tidy(root) { _ in throw CocoaError(.featureUnsupported) }
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        let kept = try retained()
        XCTAssertEqual(try Data(contentsOf: kept.appendingPathComponent("another.txt")), external)
        XCTAssertEqual(try Data(contentsOf: live), Data("published".utf8))
        try Data("new save".utf8).write(to: live, options: .atomic)
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
        XCTAssertEqual(try Data(contentsOf: kept.appendingPathComponent("state.aesgcm")), Data("published".utf8))
    }

    func testTidyDoesNotMoveAReplacementMarkerAfterARecyclingError() throws {
        try put(Data("published".utf8), at: live)
        try put(Data("left".utf8), at: marker.appendingPathComponent("leftover"))
        let newFile = marker.appendingPathComponent("new.txt")
        OldWindowsData.tidy(root) { item in
            try MoveTestBin.keep(item)
            try self.put(self.external, at: newFile)
            throw CocoaError(.fileWriteUnknown)
        }
        XCTAssertEqual(try Data(contentsOf: newFile), external)
        XCTAssertEqual(try Data(contentsOf: live), Data("published".utf8))
    }

    func testTidyMovesLegacyRemainsIntactAndLeavesTheNewStateAlone() throws {
        let live = root.appendingPathComponent("state.aesgcm")
        try put(Data("published".utf8), at: live)
        try put(external, at: marker.appendingPathComponent("mine.txt"))
        let target = base.appendingPathComponent("recycled")
        OldWindowsData.tidy(root) { try self.files.moveItem(at: $0, to: target) }
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("mine.txt")), external)
        XCTAssertEqual(try Data(contentsOf: live), Data("published".utf8))
    }

    private var work: URL { marker.appendingPathComponent("one-private-work-area") }
    private var lockFile: URL { work.appendingPathComponent(".airoom-material.lock") }
    private var live: URL { root.appendingPathComponent("state.aesgcm") }

    /// Set up the exact interruption between publishing the saved state and
    /// releasing this transaction's redundant hard links.
    private func published() throws -> MoveRemainder {
        try put(Data(), at: lockFile)
        try put(Data("verified".utf8), at: live)
        for folder in [work, marker] {
            try TransactionFiles().linkExclusive(from: live, to: folder.appendingPathComponent("state.aesgcm"))
        }
        return try MoveRemainder(marker: marker, work: work, lock: MoveRemainder.identity(lockFile),
                                 state: MoveRemainder.identity(live), keys: [])
    }

    private func retained() throws -> URL {
        let kept = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.hasPrefix("abandoned-move-")
        }
        XCTAssertEqual(kept.count, 1)
        return try XCTUnwrap(kept.first)
    }

    func testAnExtraFileArrivingAfterPublicationSurvivesCleanup() throws {
        let receipt = try published()
        let other = work.appendingPathComponent("other.txt")
        try put(external, at: other)
        let expected = try MoveRemainder.identity(other)
        receipt.clean()
        let saved = try retained().appendingPathComponent(work.lastPathComponent).appendingPathComponent("other.txt")
        XCTAssertEqual(try MoveRemainder.identity(saved), expected)
        XCTAssertEqual(try Data(contentsOf: saved), external)
        XCTAssertEqual(try Data(contentsOf: live), Data("verified".utf8))
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
    }

    func testCleanupDoesNotRemoveANewEntryWithTheSameNameAndContent() throws {
        let receipt = try published()
        let file = marker.appendingPathComponent("state.aesgcm")
        try files.removeItem(at: file)
        try put(Data("verified".utf8), at: file)
        let different = try MoveRemainder.identity(file)
        XCTAssertNotEqual(different, try MoveRemainder.identity(live))
        receipt.clean()
        let saved = try retained().appendingPathComponent("state.aesgcm")
        XCTAssertEqual(try MoveRemainder.identity(saved), different)
        XCTAssertEqual(try Data(contentsOf: live), Data("verified".utf8))
    }

    func testCleanupDoesNotDeleteTheLastNameIfThePublicationWasReplaced() throws {
        let receipt = try published()
        let expected = try MoveRemainder.identity(live)
        try files.removeItem(at: live)
        try put(external, at: live)
        receipt.clean()
        let saved = try retained().appendingPathComponent("state.aesgcm")
        XCTAssertEqual(try MoveRemainder.identity(saved), expected)
        XCTAssertEqual(try Data(contentsOf: saved), Data("verified".utf8))
        XCTAssertEqual(try Data(contentsOf: live), external)
    }

    private func stream(_ url: URL, write: Bool) throws -> UInt8 {
        let name = PathRules.windows.native(url.path) + ":fixture"
        let handle = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, write ? DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ), 0, nil,
                        write ? DWORD(CREATE_NEW) : DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { CloseHandle(handle) }
        var value: UInt8 = write ? 42 : 0
        var count: DWORD = 0
        let ok = write ? WriteFile(handle, &value, 1, &count, nil) : ReadFile(handle, &value, 1, &count, nil)
        guard ok && count == 1 else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return value
    }

    func testAStreamAddedToTheEmptyLockIsNotLost() throws {
        let receipt = try published()
        _ = try stream(lockFile, write: true)
        receipt.clean()
        let saved = try retained().appendingPathComponent(work.lastPathComponent).appendingPathComponent(lockFile.lastPathComponent)
        XCTAssertEqual(try stream(saved, write: false), 42)
    }

    func testAStreamAddedToTheStagingDirectoryIsNotLost() throws {
        let receipt = try published()
        _ = try stream(work, write: true)
        receipt.clean()
        let saved = try retained().appendingPathComponent(work.lastPathComponent)
        XCTAssertEqual(try stream(saved, write: false), 42)
    }

}

/// Isolate every moved item beside the synthetic destination. Never inspect
/// any other items from the current account's Recycle Bin.
enum MoveTestBin {
    static func keep(_ item: URL) throws {
        let base = item.deletingLastPathComponent().deletingLastPathComponent()
        guard base.lastPathComponent.hasPrefix("airoom-move-") || base.lastPathComponent.hasPrefix("airoom-old-") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let bin = base.appendingPathComponent("kept-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: item, to: bin.appendingPathComponent(item.lastPathComponent))
    }
}
