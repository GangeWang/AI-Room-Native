#if os(Windows)
@testable import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// These operations deliberately use Win32 directly, independently of the snapshot implementation.
final class WindowsDownloadUndoTests: XCTestCase {
    private let fm = FileManager.default
    private let pinned = DWORD(FILE_ATTRIBUTE_PINNED)
    private let unindexed = DWORD(FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)
    private let mark = Data("[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.invalid/fixture.zip\r\n".utf8)
    private var root: URL!
    private var source: URL { root.appendingPathComponent("source") }
    private var old: URL { source.appendingPathComponent("old.txt") }
    private var keep: URL { source.appendingPathComponent("keep.txt") }
    private let id = Foundation.UUID()

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("download-undo-\(Foundation.UUID())")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old)
        try Data("before".utf8).write(to: keep)
    }

    override func tearDownWithError() throws {
        if let root { try WorkspaceCopies().remove(root) }
    }

    private func desk() throws -> DeskWorkspace {
        let trash = root.appendingPathComponent("trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        return try DeskWorkspace(root: root.appendingPathComponent("desk")) { item in
            let retained = trash.appendingPathComponent(Foundation.UUID().uuidString)
            try self.fm.moveItem(at: item, to: retained)
            return retained
        }
    }

    private func change(_ work: URL) throws {
        try fm.removeItem(at: work.appendingPathComponent("old.txt"))
        try Data("after".utf8).write(to: work.appendingPathComponent("keep.txt"))
    }

    private func native(_ url: URL) -> String {
        // A retained original lives beneath both a topic and a transaction UUID.
        let path = PathRules.windows.native(url.path)
        return path.hasPrefix("\\\\?\\") ? path : "\\\\?\\" + path
    }

    private func stream(_ url: URL, name: String = "Zone.Identifier", writing: Data? = nil) throws -> Data {
        let handle = (native(url) + ":" + name).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, writing == nil ? DWORD(GENERIC_READ) : DWORD(GENERIC_WRITE),
                        DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE), nil, writing == nil ? DWORD(OPEN_EXISTING) : DWORD(CREATE_ALWAYS),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "stream", code: Int(GetLastError())) }
        defer { CloseHandle(handle) }
        var count: DWORD = 0
        if let writing {
            if !writing.isEmpty {
                let ok = writing.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
                guard ok, count == writing.count else { throw CocoaError(.fileWriteUnknown) }
            }
            return writing
        }
        var size = LARGE_INTEGER()
        guard GetFileSizeEx(handle, &size), (0...200_000).contains(size.QuadPart) else { throw CocoaError(.fileReadUnknown) }
        var data = Data(count: Int(size.QuadPart))
        if !data.isEmpty {
            let ok = data.withUnsafeMutableBytes { ReadFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
            guard ok, count == data.count else { throw CocoaError(.fileReadUnknown) }
        }
        return data
    }

    private func set(_ flags: DWORD, on url: URL) throws {
        let ok = native(url).withCString(encodedAs: UTF16.self) {
            SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_ARCHIVE) | flags)
        }
        guard ok else { throw NSError(domain: "attributes", code: Int(GetLastError())) }
        XCTAssertEqual(try attributes(url), flags)
    }

    private func attributes(_ url: URL) throws -> DWORD {
        let bits = native(url).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard bits != DWORD.max else { throw CocoaError(.fileReadUnknown) }
        return bits & (pinned | unindexed | DWORD(FILE_ATTRIBUTE_HIDDEN))
    }

    private func markedRound(flags: DWORD, data: Data?, afterCopy: Bool) throws {
        let workspace = try desk()
        func decorate() throws {
            if let data { _ = try stream(old, writing: data) }
            try set(flags, on: old)
        }
        if !afterCopy { try decorate() }
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        try change(workspace.staging.workingDirectory(id))
        if afterCopy { try decorate() }
        let prior = try fm.attributesOfItem(atPath: old.path)
        let applied = try workspace.apply(topic: id, original: source.path)
        XCTAssertEqual(Set(applied.map(\.path)), ["old.txt", "keep.txt"])
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertEqual(try attributes(old), flags)
        if let data { XCTAssertEqual(try stream(old), data) }
        else { XCTAssertThrowsError(try stream(old)) }
        let restored = try fm.attributesOfItem(atPath: old.path)
        for key in [FileAttributeKey.creationDate, .modificationDate] {
            XCTAssertEqual(restored[key] as? Date, prior[key] as? Date)
        }
    }

    func testDownloadedFileCanBeDeletedAndUndoneAfterReopening() throws {
        try markedRound(flags: 0, data: mark, afterCopy: false)
    }

    func testNotIndexedAddedAfterCopyIsCapturedAtWriteTime() throws {
        try markedRound(flags: unindexed, data: nil, afterCopy: true)
    }

    func testPinnedFileCanBeRestored() throws {
        try markedRound(flags: pinned, data: nil, afterCopy: false)
    }

    func testAllThreeAddedAfterCopySurviveRestoringHiddenFile() throws {
        try markedRound(flags: pinned | unindexed | DWORD(FILE_ATTRIBUTE_HIDDEN), data: mark, afterCopy: true)
    }

    func testEmptyDownloadStreamIsDistinctFromNoStream() throws {
        try markedRound(flags: 0, data: Data(), afterCopy: false)
    }

    func testBinaryZoneSpansSeveralChunks() throws {
        try markedRound(flags: unindexed, data: Data((0..<140_000).map { UInt8(truncatingIfNeeded: $0) }), afterCopy: false)
    }

    private func ownerRemovesOurEdit() throws {
        try Data("ORIGINAL".utf8).write(to: old)
        _ = try stream(old, writing: mark)
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let work = workspace.staging.workingDirectory(id)
        try Data("replacement".utf8).write(to: work.appendingPathComponent("old.txt"))
        try workspace.apply(topic: id, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("replacement".utf8))
        try change(work)
        try fm.removeItem(at: old)
        let written = try desk().apply(topic: id, original: source.path)
        XCTAssertEqual(written.map(\.path), ["keep.txt"])
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
    }

    func testOwnerRemovedEarlierEditStillRestoresFirstVersionOnUndo() throws {
        try ownerRemovesOurEdit()
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("ORIGINAL".utf8))
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    func testOwnerReusingRemovedNameBlocksUndoUntilVacant() throws {
        try ownerRemovesOurEdit()
        try Data("independent".utf8).write(to: old)
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
        XCTAssertTrue(try desk().canUndo(topic: id))
        XCTAssertEqual(try Data(contentsOf: old), Data("independent".utf8))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        try fm.removeItem(at: old)
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("ORIGINAL".utf8))
    }

    func testOwnersRemovalOfOurAdditionIsNotReversed() throws {
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let work = workspace.staging.workingDirectory(id), file = work.appendingPathComponent("new.txt")
        try Data([1]).write(to: file)
        try workspace.apply(topic: id, original: source.path)
        try fm.removeItem(at: file)
        let added = source.appendingPathComponent("new.txt")
        try fm.removeItem(at: added)
        try Data([2]).write(to: work.appendingPathComponent("keep.txt"))
        try desk().apply(topic: id, original: source.path)
        // An absent current file alone would also appear to undo correctly.
        // The next Apply must no longer consider this name our addition.
        let versions = try DeskWrittenVersions(round: workspace.roundDirectory(id),
                                               baseline: workspace.staging.baselineDirectory(id), copies: WorkspaceCopies())
        XCTAssertEqual(versions.paths, ["keep.txt"])
        XCTAssertTrue(versions.added.isEmpty)
        try Data([3]).write(to: added)
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: added), Data([3]))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    /// Emulate a home directory whose children inherit different rules from
    /// those in the application's transaction folder. Only scratch files change.
    private func distinctParents() throws {
        try WindowsFileFixture.setRules("D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;OW)", on: source)
        XCTAssertTrue(try WindowsFileFixture.rules(of: source) != WindowsFileFixture.rules(of: root))
        for file in [old, keep] {
            let data = try Data(contentsOf: file)
            try fm.removeItem(at: file)
            try data.write(to: file)
        }
        // Legacy inheritance, without the auto-inherited flag. Windows
        // resolves these entries relative to the file's current parent.
        try WindowsFileFixture.setRules("D:(A;;FA;;;SY)(A;;FA;;;OW)", on: old)
    }

    func testDeskCanCommitAndUndoAcrossDifferentInheritedPermissions() throws {
        try distinctParents()
        try markedRound(flags: 0, data: nil, afterCopy: false)
    }

    func testProjectCanAcceptAcrossDifferentInheritedPermissions() throws {
        try distinctParents()
        let project = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: Foundation.UUID())
        try change(project.roundFolder(id, original: source.path))
        try project.acceptRound(id, original: source.path, reported: project.roundChanges(id))
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
    }

    private func renameDownload(in work: URL, data: Data) throws {
        let installer = work.appendingPathComponent("installer.txt")
        try fm.moveItem(at: work.appendingPathComponent("old.txt"), to: installer)
        XCTAssertEqual(try stream(installer), data)
    }

    private func renameOnDesk(editSibling: Bool = false, download: Data? = nil) throws -> URL {
        let data = download ?? mark
        _ = try stream(old, writing: data)
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let work = workspace.staging.workingDirectory(id)
        try renameDownload(in: work, data: data)
        if editSibling { try Data("after".utf8).write(to: work.appendingPathComponent("keep.txt")) }
        try workspace.apply(topic: id, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        let installer = source.appendingPathComponent("installer.txt")
        XCTAssertEqual(try Data(contentsOf: installer), Data("old".utf8))
        XCTAssertEqual(try stream(installer), data)
        return installer
    }

    func testRenamedDownloadKeepsMarkAcrossApplyReopenAndUndo() throws {
        let installer = try renameOnDesk()
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: installer.path))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try stream(old), mark)
    }

    /// The operation performed by Explorer's Unblock checkbox / Unblock-File.
    private func unblock(_ file: URL, content: String = "old") throws {
        let removed = (native(file) + ":Zone.Identifier").withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
        guard removed else { throw NSError(domain: "unblock", code: Int(GetLastError())) }
        XCTAssertThrowsError(try stream(file))
        XCTAssertEqual(try Data(contentsOf: file), Data(content.utf8))
    }

    func testUnblockingRenamedDownloadAllowsUndoOfWholeRoundAfterReopen() throws {
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertFalse(try desk().canUndo(topic: id))
    }

    func testUnblockingRenamedHiddenDownloadRestoresHiddenOriginalAndWholeRound() throws {
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        try set(hidden, on: old)
        let installed = try renameOnDesk(editSibling: true)
        XCTAssertEqual(try attributes(installed), hidden)
        try unblock(installed)
        XCTAssertEqual(try attributes(installed), hidden)

        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try attributes(old), hidden)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertFalse(try desk().canUndo(topic: id))
    }

    func testUnblockingHiddenRenameRestoresAPresentEmptyMark() throws {
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        try set(hidden, on: old)
        let installed = try renameOnDesk(download: Data())
        try unblock(installed)
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        XCTAssertEqual(try attributes(old), hidden)
        XCTAssertEqual(try stream(old), Data())
    }

    func testDownloadReceiptRequiresAnAdditionWithAnInstalledCopy() throws {
        let installed = try renameOnDesk(editSibling: true)
        let workspace = try desk()
        let round = workspace.roundDirectory(id)
        let written = round.appendingPathComponent("written")
        let manifest = written.appendingPathComponent("added-downloads.json")
        let receipts = try Data(contentsOf: manifest)
        let saved = written.appendingPathComponent("current/installer.txt")
        let parked = root.appendingPathComponent("parked.txt")
        func checkRefusal() {
            XCTAssertThrowsError(try DeskWrittenVersions(round: round, baseline: workspace.staging.baselineDirectory(id),
                                                         copies: WorkspaceCopies())) {
                guard case WorkspaceError.recoveryRequired(let path) = $0 else { return XCTFail("\($0)") }
                XCTAssertEqual(path, written.path)
            }
        }

        let wrongPath = ["keep.txt": try RecoveryIntegrity.undoDetails(saved)]
        try JSONEncoder().encode(wrongPath).write(to: manifest)
        checkRefusal()
        try receipts.write(to: manifest)
        try fm.moveItem(at: saved, to: parked)
        checkRefusal()
        try fm.moveItem(at: parked, to: saved)
        XCTAssertEqual(try stream(installed), mark)
        try workspace.undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    func testHiddenSnapshotWithoutAMarkIsNotAValidDownloadReceipt() throws {
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        try set(hidden, on: old)
        let installed = try renameOnDesk()
        try unblock(installed)
        let written = try desk().roundDirectory(id).appendingPathComponent("written")
        let saved = written.appendingPathComponent("current/installer.txt")
        try unblock(saved)
        // A damaged receipt could match the bytes of an unmarked snapshot.
        let receipts = ["installer.txt": try RecoveryIntegrity.undoDetails(saved)]
        try JSONEncoder().encode(receipts).write(to: written.appendingPathComponent("added-downloads.json"))
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path)) {
            guard case WorkspaceError.conflict(let paths) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(paths, ["installer.txt"])
        }
        XCTAssertEqual(try attributes(installed), hidden)
        XCTAssertEqual(try Data(contentsOf: installed), Data("old".utf8))
        XCTAssertTrue(try desk().canUndo(topic: id))
    }

    func testDeletingUnblockedHiddenRenameKeepsOriginalForUndo() throws {
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        try set(hidden, on: old)
        let installed = try renameOnDesk()
        try unblock(installed)
        try fm.removeItem(at: desk().staging.workingDirectory(id).appendingPathComponent("installer.txt"))
        let review = DeletionReview()
        try desk().apply(topic: id, original: source.path, review: review)
        XCTAssertNil(review.request)
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try attributes(old), hidden)
    }

    func testUnblockingHiddenRenameDoesNotAllowNewPinnedOrIndexingFlags() throws {
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        try set(hidden, on: old)
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        try fm.removeItem(at: desk().staging.workingDirectory(id).appendingPathComponent("installer.txt"))
        for flag in [pinned, unindexed, pinned | unindexed] {
            try set(hidden | flag, on: installed)
            let review = DeletionReview()
            XCTAssertThrowsError(try desk().apply(topic: id, original: source.path, review: review))
            XCTAssertEqual(review.request?.protected.map(\.reason), [.attributes])
            XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
            XCTAssertEqual(try attributes(installed), hidden | flag)
            XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
            XCTAssertTrue(try desk().canUndo(topic: id))
        }
        try set(hidden, on: installed)
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try attributes(old), hidden)
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    func testHiddenPrivateCopyCannotAuthorizeRemovingOwnerHiddenAttribute() throws {
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        try set(hidden, on: installed)
        let workspace = try desk()
        let current = workspace.roundDirectory(id).appendingPathComponent("written/current/installer.txt")
        try set(hidden, on: current)
        let baseline = workspace.staging.baselineDirectory(id).appendingPathComponent("installer.txt")
        try set(hidden, on: baseline)
        try fm.removeItem(at: workspace.staging.workingDirectory(id).appendingPathComponent("installer.txt"))

        let review = DeletionReview()
        XCTAssertThrowsError(try desk().apply(topic: id, original: source.path, review: review))
        XCTAssertEqual(review.request?.protected.map(\.reason), [.attributes])
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path)) {
            guard case WorkspaceError.conflict(let paths) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(paths, ["installer.txt"])
        }
        XCTAssertEqual(try attributes(installed), hidden)
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertTrue(try desk().canUndo(topic: id))
    }

    private func editHiddenRenameThenUnblock() throws -> URL {
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        try set(hidden, on: old)
        let installed = try renameOnDesk()
        let work = try desk().staging.workingDirectory(id).appendingPathComponent("installer.txt")
        // Later work may lack the original stream. An edit keeps the owner's
        // existing streams independently of what the work copy carries.
        try unblock(work)
        let handle = try FileHandle(forWritingTo: work)
        try handle.write(contentsOf: Data("new".utf8))
        try handle.close()
        try desk().apply(topic: id, original: source.path)
        XCTAssertEqual(try Data(contentsOf: installed), Data("new".utf8))
        XCTAssertEqual(try stream(installed), mark)
        try unblock(installed, content: "new")
        XCTAssertEqual(try attributes(installed), hidden)
        return installed
    }

    func testUnblockingHiddenRenameAllowsUndoAfterAnotherEdit() throws {
        let installed = try editHiddenRenameThenUnblock()
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try attributes(old), DWORD(FILE_ATTRIBUTE_HIDDEN))
    }

    func testDeletingEditedHiddenRenameUsesInstalledMarkInsteadOfWorkCopy() throws {
        let installed = try editHiddenRenameThenUnblock()
        try fm.removeItem(at: desk().staging.workingDirectory(id).appendingPathComponent("installer.txt"))
        let review = DeletionReview()
        try desk().apply(topic: id, original: source.path, review: review)
        XCTAssertNil(review.request)
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try attributes(old), DWORD(FILE_ATTRIBUTE_HIDDEN))
    }

    func testDeletingUnblockedRenameDoesNotRequestConsentForAMissingStream() throws {
        let installed = try renameOnDesk()
        try unblock(installed)
        try fm.removeItem(at: desk().staging.workingDirectory(id).appendingPathComponent("installer.txt"))
        let review = DeletionReview()
        let applied = try desk().apply(topic: id, original: source.path, review: review)
        XCTAssertNil(review.request)
        XCTAssertEqual(applied.map(\.path), ["installer.txt"])
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try stream(old), mark)
    }

    func testNewMarkBetweenReviewAndBackupStillProtectsAnUnblockedAddition() throws {
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        let workspace = try desk(), copies = WorkspaceCopies()
        let work = workspace.staging.workingDirectory(id), baseline = workspace.staging.baselineDirectory(id)
        let name = "installer.txt"
        try fm.removeItem(at: work.appendingPathComponent(name))
        let versions = try DeskWrittenVersions(round: workspace.roundDirectory(id),
                                               baseline: baseline, copies: copies)
        let edit = WorkspaceDirectory.Edit(path: name, before: baseline.appendingPathComponent(name), after: nil)
        let plan = try DeletionPlan([edit], for: id, work: work, destination: source, review: DeletionReview(),
                                    copies: copies, previous: versions)
        XCTAssertEqual(plan.writes.map(\.path), [name])
        let ownerMark = Data(repeating: 9, count: mark.count)
        _ = try stream(installed, writing: ownerMark)
        let folder = root.appendingPathComponent("transaction")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let directory = try WorkspaceDirectory(source)
        XCTAssertThrowsError(try directory.snapshot(plan.writes, inside: folder, preserveUnchangedPermissions: true)) {
            guard case WorkspaceError.conflict(let paths) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(paths, [name])
        }
        XCTAssertEqual(try stream(installed), ownerMark)
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertTrue(workspace.canUndo(topic: id))
    }

    func testRemovingTheMarkDoesNotAuthorizeRemovingNewOwnerAttributes() throws {
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        try fm.removeItem(at: desk().staging.workingDirectory(id).appendingPathComponent("installer.txt"))
        for flag in [pinned, unindexed, DWORD(FILE_ATTRIBUTE_HIDDEN)] {
            try set(flag, on: installed)
            let review = DeletionReview()
            XCTAssertThrowsError(try desk().apply(topic: id, original: source.path, review: review))
            XCTAssertEqual(review.request?.protected.map(\.reason), [.attributes])
            XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
            XCTAssertEqual(try attributes(installed), flag)
            XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
            XCTAssertTrue(try desk().canUndo(topic: id))
        }
        try set(0, on: installed)
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try stream(old), mark)
    }

    func testPresentEmptyReplacementIsNotAnUnblockedRename() throws {
        let installed = try renameOnDesk(editSibling: true)
        _ = try stream(installed, writing: Data())
        try fm.removeItem(at: desk().staging.workingDirectory(id).appendingPathComponent("installer.txt"))
        let review = DeletionReview()
        XCTAssertThrowsError(try desk().apply(topic: id, original: source.path, review: review))
        XCTAssertEqual(review.request?.protected.map(\.reason), [.streams])
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
        XCTAssertEqual(try stream(installed), Data())
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        try unblock(installed)
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    func testUnblockingRenamedFileCannotOverrideAnExternalEdit() throws {
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        try Data("owner".utf8).write(to: installed)
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
        XCTAssertEqual(try Data(contentsOf: installed), Data("owner".utf8))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertTrue(try desk().canUndo(topic: id))
    }

    func testUnblockingRenamedDownloadDoesNotOverrideHardLinksOrCustomPermissions() throws {
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        let link = root.appendingPathComponent("owner-link.txt")
        let linked = native(link).withCString(encodedAs: UTF16.self) { name in
            native(installed).withCString(encodedAs: UTF16.self) { CreateHardLinkW(name, $0, nil) }
        }
        guard linked else { throw NSError(domain: "link", code: Int(GetLastError())) }
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path)) {
            XCTAssertEqual(($0 as? WindowsUndoRefusal)?.reason, .links)
        }
        XCTAssertEqual(try Data(contentsOf: link), Data("old".utf8))
        try fm.removeItem(at: link)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: installed)
        let rules = try WindowsFileFixture.rules(of: installed)
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path)) {
            XCTAssertEqual(($0 as? WindowsUndoRefusal)?.reason, .customAccess)
        }
        XCTAssertEqual(try WindowsFileFixture.rules(of: installed), rules)
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertTrue(try desk().canUndo(topic: id))
    }

    func testUnblockingRenamedFileCannotAuthorizeRemovingAnotherStream() throws {
        let installed = try renameOnDesk(editSibling: true)
        try unblock(installed)
        _ = try stream(installed, name: "owner", writing: Data([1]))
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
        XCTAssertEqual(try stream(installed, name: "owner"), Data([1]))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertTrue(try desk().canUndo(topic: id))
    }

    func testOwnerChangedMarkAfterRenameBlocksUndoEvenAtEqualLength() throws {
        let installer = try renameOnDesk()
        let updated = Data(repeating: 7, count: mark.count)
        _ = try stream(installer, writing: updated)
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
        XCTAssertTrue(try desk().canUndo(topic: id))
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try stream(installer), updated)
    }

    func testProjectRenamedDownloadKeepsEvenAnEmptyMark() throws {
        _ = try stream(old, writing: Data())
        let project = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: Foundation.UUID())
        try renameDownload(in: project.roundFolder(id, original: source.path), data: Data())
        try project.acceptRound(id, original: source.path, reported: project.roundChanges(id))
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try stream(source.appendingPathComponent("installer.txt")), Data())
    }

    func testTaskRenameSurvivesBothMergeAndProjectAcceptance() throws {
        let data = Data(repeating: 0xA5, count: 70_001)
        _ = try stream(old, writing: data)
        let project = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: Foundation.UUID())
        let round = try project.roundFolder(id, original: source.path), task = Foundation.UUID()
        let work = try project.taskFolder(task, round: id)
        try renameDownload(in: work, data: data)
        let name = "installer.txt"
        let renamed = work.appendingPathComponent(name)
        _ = try stream(renamed, name: "private", writing: Data([3]))
        try set(unindexed, on: renamed)
        try project.mergeTask(task, round: id)
        XCTAssertEqual(try stream(round.appendingPathComponent(name)), data)
        XCTAssertEqual(try stream(old), data)
        try project.acceptRound(id, original: source.path, reported: project.roundChanges(id))
        let installed = source.appendingPathComponent(name)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try stream(installed), data)
        XCTAssertThrowsError(try stream(installed, name: "private"))
        XCTAssertEqual(try attributes(installed), 0)
    }

    func testInterruptedMarkedAdditionWithTwoFrozenSourcesResumesAndKeepsZone() throws {
        let ws = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: Foundation.UUID())
        let target = try ws.roundFolder(id, original: source.path), task = Foundation.UUID()
        let folder = try ws.taskFolder(task, round: id), stage = ws.tasks.stageDirectory(task)
        let copy = folder.appendingPathComponent("setup.txt"), output = target.appendingPathComponent("setup.txt")
        try Data("new".utf8).write(to: copy)
        _ = try stream(copy, writing: mark)
        let journal = stage.appendingPathComponent("write-back.json")
        let directory = try WorkspaceDirectory(target)
        var snapshots: [URL] = []
        // Capture two actual transactions before a successful commit. The second
        // attempt freezes an identical download under a different private name.
        for _ in 0..<2 {
            var data = Data()
            struct Stop: Error {}
            XCTAssertThrowsError(try directory.transact([.init(path: "setup.txt", before: nil, after: copy)], journal: journal) {
                data = try Data(contentsOf: journal)
                XCTAssertEqual(try self.stream(output), self.mark)
                throw Stop()
            }) { XCTAssertTrue($0 is Stop) }
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let edits = try XCTUnwrap(object["edits"] as? [[String: String]])
            let frozen = URL(fileURLWithPath: try XCTUnwrap(edits.first?["after"]))
            XCTAssertTrue(frozen.deletingLastPathComponent().lastPathComponent.hasPrefix("downloads-"))
            // Recreate the private files left behind when a process stops.
            try fm.createDirectory(at: frozen.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("new".utf8).write(to: frozen)
            _ = try stream(frozen, writing: mark)
            try data.write(to: snapshots.isEmpty ? stage.appendingPathComponent("interrupted.json") : journal)
            snapshots.append(frozen)
        }
        XCTAssertNotEqual(snapshots[0], snapshots[1])
        XCTAssertEqual(try ws.merged(task, round: id), 0)
        XCTAssertEqual(try stream(output), mark)
        XCTAssertFalse(fm.fileExists(atPath: source.appendingPathComponent("setup.txt").path))
        try ws.acceptRound(id, original: source.path, reported: ws.roundChanges(id))
        XCTAssertEqual(try stream(source.appendingPathComponent("setup.txt")), mark)
    }

    func testPrivateMergeWithMarkedAdditionCanRollBackOnSaveFailure() throws {
        _ = try stream(old, writing: mark)
        let project = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: Foundation.UUID())
        let round = try project.roundFolder(id, original: source.path), task = Foundation.UUID()
        try renameDownload(in: project.taskFolder(task, round: id), data: mark)
        let renamed = round.appendingPathComponent("installer.txt")
        struct Stop: Error {}
        XCTAssertThrowsError(try project.tasks.apply(id: task, original: round, rebaseline: false) { _ in
            XCTAssertEqual(try self.stream(renamed), self.mark)
            throw Stop()
        }) { XCTAssertTrue($0 is Stop, "\($0)") }
        XCTAssertEqual(try stream(round.appendingPathComponent("old.txt")), mark)
        XCTAssertFalse(fm.fileExists(atPath: renamed.path))
        let stage = project.tasks.stageDirectory(task)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: stage.path).contains { $0.hasPrefix("downloads-") })
        try project.mergeTask(task, round: id)
        XCTAssertEqual(try stream(renamed), mark)
        if fm.fileExists(atPath: stage.path) {
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: stage.path).contains { $0.hasPrefix("downloads-") })
        }
    }

    func testRenamedDownloadCanBeEditedThenRemovedInTheSameRound() throws {
        let installed = try renameOnDesk()
        let work = try desk().staging.workingDirectory(id).appendingPathComponent("installer.txt")
        try Data("changed".utf8).write(to: work)
        try desk().apply(topic: id, original: source.path)
        XCTAssertEqual(try stream(installed), mark)
        try fm.removeItem(at: work)
        try desk().apply(topic: id, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try stream(old), mark)
    }

    func testChangedMarkOnRenamedFileNeedsConsentOnLaterDelete() throws {
        let installed = try renameOnDesk()
        let changed = Data(repeating: 4, count: mark.count)
        _ = try stream(installed, writing: changed)
        try fm.removeItem(at: desk().staging.workingDirectory(id).appendingPathComponent("installer.txt"))
        let pending = DeletionReview()
        XCTAssertThrowsError(try desk().apply(topic: id, original: source.path, review: pending))
        let request = try XCTUnwrap(pending.request)
        XCTAssertEqual(request.protected.map(\.reason), [.streams])
        try desk().apply(topic: id, original: source.path, review: DeletionReview(confirming: request))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try stream(installed), changed)
    }

    func testAdditionWithoutMarkReceiptCannotAuthorizeDeletingAMarkedFile() throws {
        let installed = try renameOnDesk()
        let written = try desk().roundDirectory(id).appendingPathComponent("written")
        try fm.removeItem(at: written.appendingPathComponent("added-downloads.json"))
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path)) {
            XCTAssertEqual(($0 as? WindowsUndoRefusal)?.reason, .streams)
        }
        XCTAssertEqual(try stream(installed), mark)
        XCTAssertTrue(try desk().canUndo(topic: id))
    }

    func testChangedDownloadInPendingAdditionRequiresNewConsent() throws {
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let work = workspace.staging.workingDirectory(id)
        try change(work)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: old)
        let added = work.appendingPathComponent("added.txt"), installed = source.appendingPathComponent("added.txt")
        try Data("unchanged".utf8).write(to: added)
        _ = try stream(added, writing: mark)
        func ask() throws -> DeletionReview.Request {
            let review = DeletionReview()
            XCTAssertThrowsError(try workspace.apply(topic: id, original: source.path, review: review))
            return try XCTUnwrap(review.request)
        }
        let question = try ask()
        let updated = Data(repeating: 5, count: mark.count)
        _ = try stream(added, writing: updated)
        XCTAssertThrowsError(try workspace.apply(topic: id, original: source.path, review: DeletionReview(confirming: question))) {
            guard case WorkspaceError.invalidPhase = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(fm.fileExists(atPath: installed.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        try workspace.apply(topic: id, original: source.path, review: DeletionReview(confirming: ask()))
        XCTAssertEqual(try stream(installed), updated)
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
    }

    func testPrivateMarkNeverReplacesOwnersMarkOnEdit() throws {
        _ = try stream(old, writing: mark)
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let edited = workspace.staging.workingDirectory(id).appendingPathComponent("old.txt")
        try Data([42]).write(to: edited)
        _ = try stream(edited, writing: Data([5]))
        // ReplaceFileW can mask a bad journal when the destination exists.
        // Verify that even a later recovery cannot install the private mark.
        let baseline = workspace.staging.baselineDirectory(id).appendingPathComponent("old.txt")
        let edits = try WorkspaceDirectory(source).snapshot([.init(path: "old.txt", before: baseline, after: edited)],
                                                            inside: root, preserveUnchangedPermissions: true)
        XCTAssertEqual(try stream(XCTUnwrap(edits.first?.before)), mark)
        let replacement = try XCTUnwrap(edits.first?.after)
        XCTAssertEqual(try Data(contentsOf: replacement), Data([42]))
        XCTAssertThrowsError(try stream(replacement)) { XCTAssertEqual(($0 as NSError).code, Int(ERROR_FILE_NOT_FOUND)) }
        try workspace.apply(topic: id, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data([42]))
        XCTAssertEqual(try stream(old), mark)
    }

    func testSecondApplyDeletesAnEditWithANewerDownloadMark() throws {
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let work = workspace.staging.workingDirectory(id)
        try Data("revision".utf8).write(to: work.appendingPathComponent("old.txt"))
        try workspace.apply(topic: id, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("revision".utf8))
        _ = try stream(old, writing: mark)
        try set(unindexed | pinned, on: old)
        try change(work)
        try workspace.apply(topic: id, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        try Data("third".utf8).write(to: work.appendingPathComponent("keep.txt"))
        try workspace.apply(topic: id, original: source.path)
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try attributes(old), pinned | unindexed)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    private func prepareDeletion(retainedLength: Int? = nil) throws -> (DeskRecovery, DeskRecovery.Record, URL) {
        _ = try stream(old, writing: mark)
        try set(pinned | unindexed, on: old)
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        try change(workspace.staging.workingDirectory(id))
        let journal: URL
        if let retainedLength {
            // Isolate the transaction in a padded directory. Its file and transaction
            // UUIDs are fresh each run, but their lengths are fixed. Check the actual
            // retained file inside apply, independently of the desk's short ID.
            let base = URL(fileURLWithPath: try XCTUnwrap(WindowsLandingPath.of(root.path)), isDirectory: true)
            let probe = DeskRecovery(folder: source, journal: base.appendingPathComponent("write-back.json"), targets: [:])
            let file = probe.transactionFolder(id).appendingPathComponent(".airoom-retained-\(id)")
            let padding = retainedLength - file.path.utf16.count - 1
            guard (1...255).contains(padding) else { throw CocoaError(.fileWriteInvalidFileName) }
            let container = base.appendingPathComponent(String(repeating: "p", count: padding), isDirectory: true)
            try fm.createDirectory(at: container, withIntermediateDirectories: false)
            journal = container.appendingPathComponent("write-back.json")
        } else {
            journal = workspace.staging.stageDirectory(id).appendingPathComponent("write-back.json")
        }
        let recovery = DeskRecovery(folder: source, journal: journal, targets: [:])
        let before = workspace.staging.baselineDirectory(id).appendingPathComponent("old.txt")
        let record = try recovery.prepare([.init(path: "old.txt", before: before, after: nil)],
                                          preservePermissions: true) { _, _ in [:] }
        return (recovery, record, journal)
    }

    private func interrupt(tamper: Bool) throws {
        let (recovery, record, journal) = try prepareDeletion()
        let saved = recovery.transactionFolder(record.id).appendingPathComponent("before-0")
        do {
            let pending = WorkspaceRoot.PendingRemovals(in: try WorkspaceRoot(source), beside: journal)
            try pending.hold("old.txt", expected: saved, verifyingSnapshot: true)
        }
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        if tamper {
            _ = try stream(saved, writing: Data(repeating: 1, count: mark.count))
            XCTAssertThrowsError(try desk().recover(topic: id, agent: .claude, original: source.path))
            XCTAssertTrue(fm.fileExists(atPath: journal.path))
            XCTAssertFalse(fm.fileExists(atPath: old.path))
        } else {
            _ = try desk().recover(topic: id, agent: .claude, original: source.path)
            XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
            XCTAssertEqual(try stream(old), mark)
            XCTAssertEqual(try attributes(old), pinned | unindexed)
        }
    }

    func testInterruptionRestoresMarkedFile() throws { try interrupt(tamper: false) }
    func testModifiedSnapshotMarkIsNeverInstalledDuringRecovery() throws { try interrupt(tamper: true) }

    func testEqualLengthMarkChangeAfterPreparationBlocksWrite() throws {
        let (recovery, record, _) = try prepareDeletion()
        let updated = Data(repeating: 2, count: mark.count)
        let snapshot = recovery.transactionFolder(record.id).appendingPathComponent("before-0")
        _ = try stream(old, writing: updated)
        try matchLastWriteTime(of: snapshot, at: old)
        XCTAssertThrowsError(try recovery.apply(record))
        XCTAssertEqual(try stream(old), updated)
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
    }

    private func matchLastWriteTime(of source: URL, at target: URL) throws {
        // Keep all 100 ns digits. A rounded Foundation date would allow
        // the timestamp check alone to reject the changed stream.
        func open(_ url: URL) throws -> HANDLE {
            let raw = native(url).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES),
                            DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING), 0, nil)
            }
            guard let raw, raw != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
            return raw
        }
        let first = try open(source)
        defer { CloseHandle(first) }
        let second = try open(target)
        defer { CloseHandle(second) }
        var time = FILETIME(), readBack = FILETIME()
        guard GetFileTime(first, nil, nil, &time), SetFileTime(second, nil, nil, &time),
              GetFileTime(second, nil, nil, &readBack), CompareFileTime(&time, &readBack) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func testDeletionThenRecreationInOneRoundDoesNotLoseTheOriginalDownloadOnUndo() throws {
        let workspace = try desk()
        _ = try stream(old, writing: mark)
        try set(pinned | unindexed, on: old)
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let work = workspace.staging.workingDirectory(id)
        try change(work)
        try workspace.apply(topic: id, original: source.path)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        try Data("new".utf8).write(to: work.appendingPathComponent("old.txt"))
        try workspace.apply(topic: id, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("new".utf8))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try attributes(old), pinned | unindexed)
        XCTAssertEqual(try stream(old), mark)
    }

    func testAccessComparisonSeesDACLChangesWithoutConsultingTimestamps() throws {
        let held = root.appendingPathComponent("retained.txt")
        try fm.moveItem(at: old, to: held)
        let raw = native(held).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let raw, raw != INVALID_HANDLE_VALUE else { throw NSError(domain: "access", code: Int(GetLastError())) }
        defer { CloseHandle(raw) }
        let before = try WindowsUndoMetadata.Access(raw)
        XCTAssertEqual(try WindowsUndoMetadata.Access(raw), before)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: held)
        XCTAssertNotEqual(try WindowsUndoMetadata.Access(raw), before)
    }

    func testAccessChangedAfterMovingStillRetainsTheOriginal() throws {
        try checkRetainedAccess()
    }

    func testChangingAccessOnRetainedPathOf259Units() throws { try checkRetainedAccess(length: 259) }
    func testChangingAccessOnRetainedPathOf260Units() throws { try checkRetainedAccess(length: 260) }
    func testChangingAccessOnRetainedPathOf261Units() throws { try checkRetainedAccess(length: 261) }
    func testChangingAccessOnRetainedPathOf262Units() throws { try checkRetainedAccess(length: 262) }

    private func checkRetainedAccess(length: Int? = nil) throws {
        let (recovery, record, journal) = try prepareDeletion(retainedLength: length)
        // The saved path is physical, while TEMP can use an 8.3 alias.
        let location = try XCTUnwrap(WindowsLandingPath.of(recovery.transactionFolder(record.id).path))
        let folder = URL(fileURLWithPath: location, isDirectory: true)
        let identity = try WorkspaceRoot.readRegularFile(old).identity
        let previous = try WindowsFileFixture.rules(of: old)
        let changed = "D:P(A;;FA;;;SY)(A;;FA;;;OW)"
        let revision = try DeskRecovery.journalSnapshot(journal).revision
        var modified: URL?
        try XCTAssertThrowsError(try recovery.apply(record) {
            // Enumerate names only. The transaction holds the data handle exclusively.
            let names = try self.fm.contentsOfDirectory(atPath: folder.path)
            let name = try XCTUnwrap(names.first { $0.hasPrefix(".airoom-retained-") })
            let file = folder.appendingPathComponent(name)
            if let length { XCTAssertEqual(file.path.utf16.count, length) }
            try WindowsFileFixture.setRules(changed, on: file)
            modified = file
        }) { error in
            guard case WorkspaceError.recoveryRequired(let path) = error else { return XCTFail("\(error)") }
            let retained = URL(fileURLWithPath: path)
            XCTAssertEqual(retained.path, try XCTUnwrap(modified).path)
            if let length { XCTAssertEqual(retained.path.utf16.count, length) }
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(retained).identity, identity)
            XCTAssertEqual(try self.stream(retained), self.mark)
            let rules = try WindowsFileFixture.rules(of: retained)
            XCTAssertNotEqual(rules, previous)
            XCTAssertEqual(rules, changed)
        }
        XCTAssertNotNil(modified)
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try DeskRecovery.journalSnapshot(journal).revision, revision)
    }

    func testBackupChangedWhileCommittingRetainsTheExactOriginal() throws {
        let (recovery, record, journal) = try prepareDeletion()
        let backup = recovery.transactionFolder(record.id).appendingPathComponent("before-0")
        let identity = try WorkspaceRoot.readRegularFile(old).identity
        var attempted = false
        try XCTAssertThrowsError(try recovery.apply(record) {
            _ = try self.stream(backup, writing: Data([1]))
            attempted = true
        }) { error in
            guard case WorkspaceError.recoveryRequired(let path) = error else { return XCTFail("\(error)") }
            let retained = URL(fileURLWithPath: path)
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(retained).identity, identity)
            XCTAssertEqual(try self.stream(retained), self.mark)
        }
        XCTAssertTrue(attempted)
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
    }
    func testFlagChangeAfterPreparationBlocksWrite() throws {
        let (recovery, record, _) = try prepareDeletion()
        try set(pinned, on: old)
        XCTAssertThrowsError(try recovery.apply(record))
        XCTAssertEqual(try attributes(old), pinned)
    }

    func testUndoKeepsAdditionIfOwnerAddedDownloadMark() throws {
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let created = source.appendingPathComponent("added.txt")
        try Data("added".utf8).write(to: workspace.staging.workingDirectory(id).appendingPathComponent("added.txt"))
        try workspace.apply(topic: id, original: source.path)
        _ = try stream(created, writing: mark)
        XCTAssertThrowsError(try workspace.undoRound(topic: id, agent: .claude, original: source.path)) {
            XCTAssertEqual(($0 as? WindowsUndoRefusal)?.reason, .streams)
        }
        XCTAssertEqual(try stream(created), mark)
        XCTAssertTrue(workspace.canUndo(topic: id))
    }

    func testStoredOriginalWithDamagedDownloadMarkIsNeverRestored() throws {
        let workspace = try desk()
        _ = try stream(old, writing: mark)
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        try change(workspace.staging.workingDirectory(id))
        try workspace.apply(topic: id, original: source.path)
        let original = workspace.roundDirectory(id).appendingPathComponent("written/originals/old.txt")
        _ = try stream(original, writing: Data([0]))
        XCTAssertThrowsError(try desk().undoRound(topic: id, agent: .claude, original: source.path))
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
    }

    func testLaterDeletionOfAnAdditionCannotDiscardOwnerMetadata() throws {
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        let file = source.appendingPathComponent("added.txt")
        let work = workspace.staging.workingDirectory(id), added = work.appendingPathComponent("added.txt")
        try Data("owner copy".utf8).write(to: added)
        try workspace.apply(topic: id, original: source.path)
        _ = try stream(file, writing: mark)
        try fm.removeItem(at: added)
        try Data("after".utf8).write(to: work.appendingPathComponent("keep.txt"))
        let pending = DeletionReview()
        XCTAssertThrowsError(try workspace.apply(topic: id, original: source.path, review: pending))
        let request = try XCTUnwrap(pending.request)
        XCTAssertEqual(request.protected.map(\.reason), [.streams])
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        try workspace.apply(topic: id, original: source.path, review: DeletionReview(confirming: request))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        try desk().undoRound(topic: id, agent: .claude, original: source.path)
        XCTAssertEqual(try stream(file), mark)
        XCTAssertEqual(try Data(contentsOf: file), Data("owner copy".utf8))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    func testUnreadableDownloadStreamRequiresExplicitDecision() throws {
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        try change(workspace.staging.workingDirectory(id))
        _ = try stream(old, writing: mark)
        let raw = (native(old) + ":Zone.Identifier").withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let raw, raw != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { CloseHandle(raw) }
        let review = DeletionReview()
        XCTAssertThrowsError(try workspace.apply(topic: id, original: source.path, review: review))
        XCTAssertEqual(review.request?.protected.map(\.reason), [.inspection])
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
    }

    private func restoreInProgress() throws -> (DeskRecovery, DeskRecovery.Record, URL) {
        let deleted = root.appendingPathComponent("saved.txt")
        try fm.moveItem(at: old, to: deleted)
        _ = try stream(deleted, writing: mark)
        try set(pinned | unindexed, on: deleted)
        let journal = root.appendingPathComponent("undo.json")
        let undo = DeskRecovery(folder: source, journal: journal, targets: [:])
        let record = try undo.prepare([.init(path: "old.txt", before: nil, after: deleted)],
                                      preservePermissions: false) { _, _ in [:] }
        return (undo, record, journal)
    }

    func testFailedUndoCanRollBackItsOwnRestoredDownload() throws {
        let (undo, record, journal) = try restoreInProgress()
        struct Stop: Error {}
        XCTAssertThrowsError(try undo.apply(record) {
            XCTAssertEqual(try self.stream(self.old), self.mark)
            throw Stop()
        }) { XCTAssertTrue($0 is Stop, "\($0)") }
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
    }

    func testRestartCanRollBackAnInterruptedUndoWithAMark() throws {
        let (undo, record, journal) = try restoreInProgress()
        let after = undo.transactionFolder(record.id).appendingPathComponent("after-0")
        try WorkspaceRoot(source).replace("old.txt", expected: nil, with: after, checkPermissions: true)
        XCTAssertEqual(try stream(old), mark)
        let reopened = DeskRecovery(folder: source, journal: journal, targets: [:])
        _ = try reopened.recover { item in
            let target = self.root.appendingPathComponent(Foundation.UUID().uuidString)
            try self.fm.moveItem(at: item, to: target)
            return target
        }
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
    }

    func testFailedUndoMustKeepNewOwnerStreamEvenOnItsOwnRestoredFile() throws {
        let (undo, record, journal) = try restoreInProgress()
        struct Stop: Error {}
        let replacement = Data(repeating: 0, count: mark.count)
        XCTAssertThrowsError(try undo.apply(record) {
            _ = try self.stream(self.old, writing: replacement)
            throw Stop()
        }) {
            guard case WorkspaceError.recoveryRequired = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try stream(old), replacement)
    }

    func testProjectAcceptsDeletionAndEditOnSameRound() throws {
        let project = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: Foundation.UUID())
        let work = try project.roundFolder(id, original: source.path)
        try change(work)
        for file in [old, keep] {
            _ = try stream(file, writing: mark)
            try set(pinned | unindexed, on: file)
        }
        let reported = try project.roundChanges(id)
        try project.acceptRound(id, original: source.path, reported: reported)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertEqual(try stream(keep), mark)
        XCTAssertEqual(try attributes(keep), pinned | unindexed)
        try project.acceptRound(id, original: source.path, reported: reported)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
    }

    private func projectWithMetadata(_ flags: DWORD, download: Bool) throws {
        for file in [old, keep] {
            if download { _ = try stream(file, writing: mark) }
            try set(flags, on: file)
        }
        let store = root.appendingPathComponent("state"), flow = Foundation.UUID()
        let project = try ProjectWorkspace(root: store, flowID: flow)
        let work = try project.roundFolder(id, original: source.path)
        try change(work)
        let changes = try project.roundChanges(id)
        let identity = try WorkspaceRoot.readRegularFile(old).identity
        struct Stop: Error {}
        var attempted = false
        XCTAssertThrowsError(try project.rounds.writeBack(id: id, original: source, remembers: true) {
            attempted = true
            XCTAssertFalse(self.fm.fileExists(atPath: self.old.path))
            XCTAssertEqual(try Data(contentsOf: self.keep), Data("after".utf8))
            throw Stop()
        }) { XCTAssertTrue($0 is Stop, "\($0)") }
        XCTAssertTrue(attempted)
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(old).identity, identity)
        for file in [old, keep] {
            XCTAssertEqual(try attributes(file), flags)
            if download { XCTAssertEqual(try stream(file), mark) }
            else { XCTAssertThrowsError(try stream(file)) }
        }
        let reopened = try ProjectWorkspace(root: store, flowID: flow)
        try reopened.acceptRound(id, original: source.path, reported: changes)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertEqual(try attributes(keep), flags)
        if download { XCTAssertEqual(try stream(keep), mark) }
        else { XCTAssertThrowsError(try stream(keep)) }
    }

    func testProjectRollbackThenAcceptDownload() throws { try projectWithMetadata(0, download: true) }
    func testProjectRollbackThenAcceptPinned() throws { try projectWithMetadata(pinned, download: false) }
    func testProjectRollbackThenAcceptNotIndexed() throws { try projectWithMetadata(unindexed, download: false) }
    func testProjectRollbackThenAcceptAllThree() throws { try projectWithMetadata(pinned | unindexed, download: true) }

    func testRefusesUnknownStreamBesideZoneWithoutCommittingSibling() throws {
        let workspace = try desk()
        try workspace.beginRound(topic: id, agent: .claude, original: source.path)
        try change(workspace.staging.workingDirectory(id))
        _ = try stream(old, writing: mark)
        _ = try stream(old, name: "other", writing: Data([1]))
        XCTAssertThrowsError(try workspace.apply(topic: id, original: source.path)) { error in
            XCTAssertEqual((error as? WindowsUndoRefusal)?.reason, .streams)
        }
        XCTAssertEqual(try stream(old, name: "other"), Data([1]))
        XCTAssertEqual(try stream(old), mark)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    func testKeptTaskRebasesDownloadedAdditionAndOnlyRemovesTheReducedDraft() throws {
        let ws = try ProjectWorkspace(root: root, flowID: Foundation.UUID())
        let round = try ws.roundFolder(id, original: source.path)
        let draft = try ws.taskFolder(id, round: id)
        let changes = KeptTaskChanges(ws.tasks.stageDirectory(id), copies: ws.tasks.copies)
        for url in [round.appendingPathComponent("first"), draft.appendingPathComponent("first"),
                    draft.appendingPathComponent("second")] {
            try Data([1]).write(to: url)
            _ = try stream(url, writing: mark)
            try set(pinned | unindexed, on: url)
        }
        let first = WorkspaceDirectory.Edit(path: "first", before: draft.appendingPathComponent("first"), after: nil)
        let second = WorkspaceDirectory.Edit(path: "second", before: draft.appendingPathComponent("second"), after: nil)
        var note = try changes.confirmation([first, second])
        XCTAssertTrue(try changes.reducing([second], from: &note))
        try changes.align(note, task: id, tasks: ws.tasks, round: round, expand: { _ in XCTFail("Unexpected extra reduction") }) { _ in }
        let file = ws.tasks.baselineDirectory(id).appendingPathComponent("first")
        XCTAssertEqual(try stream(file), mark)
        XCTAssertEqual(try attributes(file), pinned | unindexed)
        XCTAssertFalse(fm.fileExists(atPath: draft.appendingPathComponent("second").path))
        XCTAssertTrue(try ws.tasks.changes(id: id).isEmpty)
    }
}
#endif
