#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class WindowsRecycleListingTests: XCTestCase {
    private typealias Failure = WindowsRecycleFiles.Failure

    private struct Failures: WorkspaceRecycleIO {
        var rejectRead: URL?
        var busy: URL?
        var rejectMove: Bool = false
        var interruptErase: Bool = false
        func withReceipt<T>(_ url: URL, _ body: (Data) throws -> (result: T, consumed: Bool)) throws -> T {
            if url == rejectRead { throw Failure.denied }
            return try WindowsRecycleFiles.withReceipt(url, body)
        }
        func checkReaders(_ item: URL) throws {
            if item == busy { throw Failure.busy }
            try WindowsRecycleFiles.checkReaders(item)
        }
        func move(_ item: URL, to target: URL, matching stamp: Stamp) throws {
            if rejectMove { throw Failure.denied }
            try WindowsRecycleFiles.move(item, to: target, matching: stamp)
        }
        func erase(_ item: URL, matching stamp: Stamp) throws {
            if interruptErase { throw Failure.denied }
            try WindowsRecycleFiles.erase(item, matching: stamp)
        }
    }

    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("r504-\(UUID())", isDirectory: true)
    private var store: URL { root.appendingPathComponent("data", isDirectory: true) }
    private var bin: WorkspaceRecycleBin { WorkspaceRecycleBin(root: store) }
    private let note = Data("preserve-me".utf8)
    override func setUpWithError() throws { try fm.createDirectory(at: store, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func make(_ path: String) throws -> URL {
        let item = root.appendingPathComponent(path, isDirectory: true)
        try fm.createDirectory(at: item, withIntermediateDirectories: true)
        try note.write(to: item.appendingPathComponent("note"))
        return item
    }

    private func recycle() throws -> WorkspaceRecycleBin.Item {
        let path = try make("data/desk/copies/\(UUID())")
        let held = try bin.move(path)
        let id = try XCTUnwrap(UUID(uuidString: held.deletingLastPathComponent().lastPathComponent))
        return try XCTUnwrap(bin.contents(ids: [id]).first)
    }

    func testOneBadSlotDoesNotHideHealthySiblingsOrBecomeActionable() throws {
        let left = try recycle(), right = try recycle()
        let extra = try recycle(), bad = try recycle(), replaced = try recycle(), copied = try recycle()
        let corrupt = [extra, bad, replaced, copied]
        try note.write(to: extra.location.deletingLastPathComponent().appendingPathComponent("desktop.ini"))
        try note.write(to: bad.location.deletingLastPathComponent().appendingPathComponent("receipt.json"))
        try fm.moveItem(at: replaced.location, to: root.appendingPathComponent("old"))
        try fm.createDirectory(at: replaced.location, withIntermediateDirectories: false)
        try note.write(to: replaced.location.appendingPathComponent("foreign"))
        let saved = root.appendingPathComponent("backup")
        let copiedSlot = copied.location.deletingLastPathComponent()
        try fm.moveItem(at: copiedSlot, to: saved)
        try fm.copyItem(at: saved, to: copiedSlot)
        let catalog = WorkspaceRecycleCatalog(root: store)
        let list = try catalog.listing()
        XCTAssertEqual(Set(list.items.map(\.id)), [left.id, right.id])
        XCTAssertEqual(Set(list.unavailable.map(\.path)), Set(corrupt.map { $0.location.deletingLastPathComponent().path }))
        for item in corrupt {
            XCTAssertThrowsError(try catalog.restore(item.id))
            XCTAssertThrowsError(try catalog.remove(item.id))
            XCTAssertTrue(fm.fileExists(atPath: item.location.path))
        }
        try catalog.restore(left.id)
        try catalog.remove(right.id)
        XCTAssertEqual(try Data(contentsOf: left.original.appendingPathComponent("note")), note)
        XCTAssertEqual(try Data(contentsOf: replaced.location.appendingPathComponent("foreign")), note)
        XCTAssertEqual(try catalog.listing().unavailable.count, 4)
        XCTAssertTrue(try catalog.contents().isEmpty)
    }

    func testInjectedUnreadableReceiptAndBusyActionsPreserveBothCopies() throws {
        let blocked = try recycle(), good = try recycle()
        let receipt = blocked.location.deletingLastPathComponent().appendingPathComponent("receipt.json")
        let catalog = WorkspaceRecycleCatalog(root: store, files: Failures(rejectRead: receipt, busy: good.location))
        let list = try catalog.listing()
        XCTAssertEqual(list.items.map(\.id), [good.id])
        XCTAssertEqual(list.unavailable.map(\.path), [receipt.deletingLastPathComponent().path])
        for id in [good.id, blocked.id] {
            let expected: Failure = id == good.id ? .busy : .denied
            XCTAssertThrowsError(try catalog.restore(id)) { XCTAssertEqual($0 as? Failure, expected) }
            XCTAssertThrowsError(try catalog.remove(id)) { XCTAssertEqual($0 as? Failure, expected) }
        }
        XCTAssertEqual(try bin.contents().count, 2)
        XCTAssertTrue(try bin.contents().allSatisfy(\.canRestore))
        try bin.restore(good.id)
        XCTAssertEqual(try Data(contentsOf: good.original.appendingPathComponent("note")), note)
    }

    func testInjectedInterruptionAfterRenameAllowsRetryButNeverPartialRestore() throws {
        let held = try recycle()
        let faulty = WorkspaceRecycleBin(root: store, files: Failures(interruptErase: true))
        XCTAssertThrowsError(try faulty.remove(held.id)) { XCTAssertEqual($0 as? Failure, .incomplete) }
        let partial = try XCTUnwrap(bin.contents().first)
        XCTAssertFalse(partial.canRestore)
        XCTAssertEqual(partial.location.lastPathComponent, "removing")
        let busy = WorkspaceRecycleBin(root: store, files: Failures(busy: partial.location))
        XCTAssertThrowsError(try busy.remove(held.id)) { XCTAssertEqual($0 as? Failure, .busy) }
        XCTAssertThrowsError(try bin.restore(held.id))
        XCTAssertEqual(try Data(contentsOf: partial.location.appendingPathComponent("note")), note)
        try bin.remove(held.id)
        XCTAssertTrue(try bin.contents().isEmpty)
    }

    func testExternalVolumeUnavailableOrCorruptIndexKeepsTheLocalCopySelectable() throws {
        let good = try recycle()
        let work = try make("repo/.airoom-wip/review")
        let area = work.deletingLastPathComponent()
        let tree = WorkspaceRecycleBin(commandArea: area, worktree: work)
        let catalog = WorkspaceRecycleCatalog(root: store)
        let location = try catalog.moveRegistered(work, matching: XCTUnwrap(TransactionFiles().entry(at: work)), to: tree)
        let id = try XCTUnwrap(UUID(uuidString: location.deletingLastPathComponent().lastPathComponent))
        let index = store.appendingPathComponent("ri/\(id)")
        let repo = area.deletingLastPathComponent(), disconnected = root.appendingPathComponent("offline")
        try fm.moveItem(at: repo, to: disconnected)
        let away = try catalog.listing()
        XCTAssertEqual(away.items.map(\.id), [good.id])
        XCTAssertEqual(away.unavailable.map(\.path), [location.deletingLastPathComponent().path])
        XCTAssertThrowsError(try catalog.remove(id))
        try fm.moveItem(at: disconnected, to: repo)
        XCTAssertEqual(try catalog.listing().items.count, 2)
        try note.write(to: index.appendingPathComponent("link.json"))
        let bad = try catalog.listing()
        XCTAssertEqual(bad.items.map(\.id), [good.id])
        XCTAssertEqual(bad.unavailable.map(\.path), [index.path])
        XCTAssertThrowsError(try catalog.remove(id))
        try catalog.restore(good.id)
        XCTAssertEqual(try Data(contentsOf: location.appendingPathComponent("note")), note)
    }

    func testDamagedIndexWithSameIdentifierDoesNotOfferConflictingButtons() throws {
        let local = try recycle(), healthy = try recycle()
        let broken = try make("data/ri/\(local.id)")
        try note.write(to: broken.appendingPathComponent("link.json"))
        let catalog = WorkspaceRecycleCatalog(root: store)
        let list = try catalog.listing()
        XCTAssertEqual(list.items.map(\.id), [healthy.id])
        XCTAssertEqual(list.unavailable.count, 2)
        XCTAssertThrowsError(try catalog.remove(local.id))
        XCTAssertThrowsError(try catalog.restore(local.id))
        try catalog.remove(healthy.id)
        XCTAssertEqual(try Data(contentsOf: local.location.appendingPathComponent("note")), note)
    }

    func testNoncanonicalSlotAndIndexNamesAreUnavailableRatherThanMissing() throws {
        let good = try recycle()
        let slot = good.location.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("aaaa0000-0000-4000-8000-000000000000", isDirectory: true)
        let link = store.appendingPathComponent("ri/bbbb0000-0000-4000-8000-000000000000", isDirectory: true)
        for folder in [slot, link] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try note.write(to: folder.appendingPathComponent("receipt.json"))
        }
        let listed = try WorkspaceRecycleCatalog(root: store).listing()
        XCTAssertEqual(listed.items.map(\.id), [good.id])
        XCTAssertEqual(Set(listed.unavailable.map(\.path)), [slot.path, link.path])
        XCTAssertEqual(try bin.listing().unavailable.map(\.path), [slot.path])
        for folder in [slot, link] {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("receipt.json")), note)
        }
    }

    func testRejectedRenameDoesNotLeaveAPhantomExternalTicket() throws {
        let work = try make("repo/.airoom-wip/returned")
        let catalog = WorkspaceRecycleCatalog(root: store)
        let tree = WorkspaceRecycleBin(commandArea: work.deletingLastPathComponent(), worktree: work, files: Failures(rejectMove: true))
        let original = try XCTUnwrap(TransactionFiles().entry(at: work))
        XCTAssertThrowsError(try catalog.moveRegistered(work, matching: original, to: tree)) {
            XCTAssertEqual($0 as? Failure, .denied)
        }
        XCTAssertEqual(try TransactionFiles().entry(at: work), original)
        XCTAssertTrue(try catalog.listing().items.isEmpty)
        XCTAssertTrue(try catalog.listing().unavailable.isEmpty)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: store.appendingPathComponent("ri").path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("note")), note)
    }
}
#endif
