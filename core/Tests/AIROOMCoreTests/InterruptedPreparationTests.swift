import Foundation
import XCTest
@testable import AIROOMFiles
@testable import AIROOMCore

/// Reopen the real journal, including the case where the target hasn't
/// changed yet and the recovery plan therefore contains no edits.
final class InterruptedPreparationTests: XCTestCase {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("ip-\(UUID())")
    private let fm = FileManager.default
    private let original = Data("original".utf8)
    private let replacement = Data(repeating: 23, count: 131_073)
    private let path = "sub/file"
    private var project: URL { base.appendingPathComponent("work") }
    private var target: URL { project.appendingPathComponent(path) }
    private var sibling: URL { target.deletingLastPathComponent() }
    private var journal: URL { base.appendingPathComponent("write-back.json") }
    private var recovery: DeskRecovery { DeskRecovery(folder: project, journal: journal, targets: [:]) }

    override func setUpWithError() throws {
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        try original.write(to: target)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func prepare() throws -> DeskRecovery.Record {
        let next = base.appendingPathComponent("candidate")
        try replacement.write(to: next)
        return try recovery.prepare([.init(path: path, before: target, after: next)],
                                    preservePermissions: true) { _, _ in [:] }
    }

    private func reopen() throws {
        let result = try recovery.recover { file in
            let moved = self.base.appendingPathComponent(UUID().uuidString)
            try self.fm.moveItem(at: file, to: moved)
            return moved
        }
        XCTAssertTrue(result.remainingSnapshots.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    private func interrupt(_ record: DeskRecovery.Record, bytes: Int, undo: Bool = false) throws -> URL {
        let directory = recovery.transactionFolder(record.id)
        let slot = undo ? "before-0" : "after-0"
        let prep = try WorkspacePreparation(directory: directory, transaction: record.id, destinations: [slot: path])
        let token = UUID()
        let temp = sibling.appendingPathComponent(".airoom-\(token)")
        try Data().write(to: temp, options: .withoutOverwriting)
        let id = try XCTUnwrap(TransactionFiles().entry(at: temp))
        try prep.reserve(token, path: path, source: directory.appendingPathComponent(slot))
        try prep.record(token, file: id)
        let writer = try FileHandle(forWritingTo: temp)
        try writer.write(contentsOf: (undo ? original : replacement).prefix(bytes))
        try writer.close()
        return temp
    }

    private func expectPreserved(_ temp: URL) throws {
        let bytes = try Data(contentsOf: temp)
        let prior = try Data(contentsOf: target)
        XCTAssertThrowsError(try reopen())
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: target), prior)
        XCTAssertEqual(try Data(contentsOf: temp), bytes)
    }

    func testEmptyPartialPreparedAndPublishedDoNotLeaveASiblingOrDeleteLookalikes() throws {
        let other = sibling.appendingPathComponent(".airoom-\(UUID())")
        try replacement.write(to: other)
        for count in [0, 65_536, replacement.count, -1] {
            let record = try prepare()
            XCTAssertEqual(record.tracksPreparation, true)
            let temp = try interrupt(record, bytes: count < 0 ? replacement.count : count)
            let outside = project.appendingPathComponent(temp.lastPathComponent)
            try replacement.write(to: outside)
            if count < 0 {
                try fm.removeItem(at: target)
                try fm.moveItem(at: temp, to: target)
            }
            try reopen()
            XCTAssertFalse(fm.fileExists(atPath: temp.path))
            XCTAssertEqual(try Data(contentsOf: other), replacement)
            XCTAssertEqual(try Data(contentsOf: outside), replacement)
        }
    }

    func testInterruptedReverseEditUsesTheBeforeSlot() throws {
        let record = try prepare()
        try replacement.write(to: target)
        let candidate = try interrupt(record, bytes: 4, undo: true)
        try reopen()
        XCTAssertFalse(fm.fileExists(atPath: candidate.path))
    }

    func testDifferentFileAtRecordedNameSurvivesAndOwnerCanRetry() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: replacement.count)
        let moved = base.appendingPathComponent("moved")
        try fm.moveItem(at: temp, to: moved)
        try replacement.write(to: temp)
        try expectPreserved(temp)
        try fm.removeItem(at: temp)
        try reopen()
        XCTAssertEqual(try Data(contentsOf: moved), replacement)
    }

    func testSameIdentityWithDifferentBytesStopsRecoveryBeforeRestoringTheTarget() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: replacement.count)
        let file = try FileHandle(forWritingTo: temp)
        try file.seek(toOffset: 65_536)
        try file.write(contentsOf: Data([9]))
        try file.close()
        try replacement.write(to: target)
        try expectPreserved(temp)
    }

    func testExtraHardLinkIsNotACleanupPermit() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: replacement.count)
        let other = base.appendingPathComponent("other")
        try TransactionFiles().linkExclusive(from: temp, to: other)
        XCTAssertEqual(try TransactionFiles().entry(at: temp), try TransactionFiles().entry(at: other))
        try expectPreserved(temp)
        try fm.removeItem(at: other)
        try reopen()
        XCTAssertFalse(fm.fileExists(atPath: temp.path))
    }

    func testUnverifiedReceiptCannotAuthorizeRemoval() throws {
        var record = try prepare()
        let temp = try interrupt(record, bytes: 0)
        record.digests = nil
        try JSONEncoder().encode(record).write(to: journal)
        try expectPreserved(temp)
    }

    func testLegacyJournalDoesNotClaimAnUnrelatedSibling() throws {
        var record = try prepare()
        record.tracksPreparation = nil
        let temp = try interrupt(record, bytes: 6)
        try JSONEncoder().encode(record).write(to: journal)
        try reopen()
        XCTAssertEqual(try Data(contentsOf: temp), replacement.prefix(6))
    }

    func testUnrelatedOrMalformedReceiptPreservesEvidence() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: 17)
        let url = recovery.transactionFolder(record.id).appendingPathComponent("preparing.json")
        let data = try Data(contentsOf: url)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for (key, value) in [("slot", "before-1"), ("transaction", UUID().uuidString), ("slot", "../../note")] {
            var changed = raw
            changed[key] = value
            try JSONSerialization.data(withJSONObject: changed).write(to: url)
            try expectPreserved(temp)
        }
        try Data([1]).write(to: url)
        try expectPreserved(temp)
        try data.write(to: url)
        try reopen()
        XCTAssertFalse(fm.fileExists(atPath: temp.path))
    }

    func testPendingReceiptCannotBeOverwrittenByAnotherAttempt() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: 9)
        let directory = recovery.transactionFolder(record.id)
        let receipt = directory.appendingPathComponent("preparing.json")
        let data = try Data(contentsOf: receipt)
        XCTAssertThrowsError(try recovery.apply(record))
        XCTAssertEqual(try Data(contentsOf: receipt), data)
        XCTAssertEqual(try Data(contentsOf: target), original)
        try reopen()
        XCTAssertFalse(fm.fileExists(atPath: temp.path))
    }

    #if os(Windows)
    func testBusyPreparationIsRetryable() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: 35)
        let release = try WindowsFileFixture.denyDeletion(of: temp)
        do {
            defer { release() }
            XCTAssertThrowsError(try reopen())
            XCTAssertTrue(fm.fileExists(atPath: journal.path))
        }
        try reopen()
        XCTAssertFalse(fm.fileExists(atPath: temp.path))
    }
    #endif

    func testApplicationAndItsRollbackUseTheVerifiedPreparation() throws {
        let record = try prepare()
        let dir = recovery.transactionFolder(record.id)
        let prep = try WorkspacePreparation(directory: dir, transaction: record.id,
                                            destinations: ["before-0": path, "after-0": path])
        var events: [String] = []
        let writer = DeskRecovery(folder: project, journal: journal, targets: [:], onCreate: { [self] name in
            XCTAssertEqual(name, path)
            #if os(macOS)
            // Same APFS volume. No uncommitted sibling is ever visible.
            let temps = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("preparing-") }
            XCTAssertEqual(temps.count, 1)
            XCTAssertNil(try prep.pending())
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: sibling.path), ["file"])
            #else
            let item = try XCTUnwrap(prep.pending())
            XCTAssertEqual(item.receipt.slot, events.isEmpty ? "after-0" : "before-0")
            XCTAssertNotNil(item.receipt.number)
            XCTAssertEqual(item.path, path)
            #endif
            events.append(name)
        })
        enum Interruption: Error { case stop }
        XCTAssertThrowsError(try writer.apply(record) {
            XCTAssertEqual(try Data(contentsOf: self.target), self.replacement)
            try prep.requireClear()
            throw Interruption.stop
        }) { error in
            guard case Interruption.stop = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(events, [path, path])
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: sibling.path), ["file"])
    }

    func testReopenedWriteRegistersItsOwnReversePreparation() throws {
        let record = try prepare()
        try replacement.write(to: target)
        var events: [String] = []
        let reopened = DeskRecovery(folder: project, journal: journal, targets: [:], onCreate: { name in
            events.append(name)
            throw CocoaError(.fileWriteNoPermission)
        })
        XCTAssertThrowsError(try reopened.recover { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertEqual(events, [path])
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: target), replacement)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: sibling.path), ["file"])
        XCTAssertTrue(fm.fileExists(atPath: recovery.transactionFolder(record.id).path))
        try reopen()
    }

    func testReservationWithoutIdentityNeverAuthorizesDeletingAnEmptyFile() throws {
        let record = try prepare()
        let dir = recovery.transactionFolder(record.id)
        let prep = try WorkspacePreparation(directory: dir, transaction: record.id, destinations: ["after-0": path])
        let token = UUID()
        let file = sibling.appendingPathComponent(".airoom-\(token)")
        try prep.reserve(token, path: path, source: dir.appendingPathComponent("after-0"))
        XCTAssertNil(try prep.pending()?.receipt.number)
        try Data().write(to: file)
        try expectPreserved(file)
        try fm.removeItem(at: file)
        try reopen()
    }

    func testWrongTransactionDirectoryAndWrongSlotCannotAuthorizeCleanup() throws {
        let record = try prepare()
        let dir = recovery.transactionFolder(record.id)
        XCTAssertThrowsError(try WorkspacePreparation(directory: dir, transaction: UUID(), destinations: [:]))
        let prep = try WorkspacePreparation(directory: dir, transaction: record.id, destinations: ["after-0": path])
        let slot = dir.appendingPathComponent("after-0")
        XCTAssertThrowsError(try prep.reserve(UUID(), path: path, source: base.appendingPathComponent("after-0")))
        XCTAssertThrowsError(try prep.reserve(UUID(), path: "other", source: slot))
        let token = UUID()
        try prep.reserve(token, path: path, source: slot)
        XCTAssertThrowsError(try prep.reserve(UUID(), path: path, source: slot))
        XCTAssertThrowsError(try prep.finish(UUID()))
        XCTAssertEqual(try prep.pending()?.receipt.token, token)
        try reopen()
    }

    func testReceiptCannotTargetAFileOutsideTheTransactionEvenIfTheNameMatches() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: 2)
        let receipt = recovery.transactionFolder(record.id).appendingPathComponent("preparing.json")
        let data = try Data(contentsOf: receipt)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["upper", "volume", "number"] {
            var changed = raw
            let current = try XCTUnwrap(changed[key] as? NSNumber).uint64Value
            changed[key] = current ^ 1
            try JSONSerialization.data(withJSONObject: changed).write(to: receipt)
            try expectPreserved(temp)
        }
        try data.write(to: receipt)
        try reopen()
    }

    #if !os(Windows)
    func testLinkPublicationInterruptedBetweenCreatingTheFinalNameAndDroppingTheTemporary() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: replacement.count)
        try fm.removeItem(at: target)
        try fm.linkItem(at: temp, to: target)
        try reopen()
        XCTAssertFalse(fm.fileExists(atPath: temp.path))
    }

    func testSymlinkToAnotherFileNeverBecomesARecoveryCandidate() throws {
        let record = try prepare()
        let temp = try interrupt(record, bytes: replacement.count)
        let user = base.appendingPathComponent("user")
        try fm.moveItem(at: temp, to: user)
        try fm.createSymbolicLink(at: temp, withDestinationURL: user)
        try expectPreserved(temp)
        XCTAssertEqual(try Data(contentsOf: user), replacement)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: temp.path), user.path)
    }
    #endif

}
