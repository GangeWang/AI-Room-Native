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

    @discardableResult
    private func reopen() throws -> DeskWorkspace.DiscardResult {
        let result = try recovery.recover { file in
            let moved = self.base.appendingPathComponent(UUID().uuidString)
            try self.fm.moveItem(at: file, to: moved)
            return moved
        }
        XCTAssertTrue(result.remainingSnapshots.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: target), original)
        return result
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

    #if os(macOS)
    func testNewAndReplacedFilesKeepInheritedAccess() throws {
        // Give the destination a different group where the user has a choice.
        func group(_ file: URL) throws -> gid_t {
            var value = stat()
            guard lstat(file.path, &value) == 0 else { throw CocoaError(.fileReadUnknown) }
            return value.st_gid
        }
        func command(_ path: String, _ arguments: [String]) throws -> String {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
            return String(decoding: data, as: UTF8.self)
        }
        let originalGroup = try group(base)
        var groups = [gid_t](repeating: 0, count: Int(max(0, getgroups(0, nil))))
        let count = getgroups(Int32(groups.count), &groups)
        let desired = groups.prefix(max(0, Int(count))).first { $0 != originalGroup } ?? originalGroup
        XCTAssertEqual(chown(sibling.path, uid_t.max, desired), 0)
        _ = try command("/bin/chmod", ["+a", "group:admin allow read,readattr,readextattr,readsecurity,file_inherit", sibling.path])
        let next = base.appendingPathComponent("new")
        try replacement.write(to: next)
        let record = try recovery.prepare([.init(path: path, before: target, after: next),
                                           .init(path: "sub/added", before: nil, after: next)],
                                          preservePermissions: true) { _, _ in [:] }
        try recovery.apply(record)
        for file in [target, sibling.appendingPathComponent("added")] {
            XCTAssertEqual(try Data(contentsOf: file), replacement)
            XCTAssertEqual(try group(file), desired)
            let acl = try command("/bin/ls", ["-le", file.path])
            XCTAssertTrue(acl.contains("group:admin inherited allow"), acl)
        }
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
            let item = try XCTUnwrap(prep.pending())
            XCTAssertEqual(item.receipt.slot, events.isEmpty ? "after-0" : "before-0")
            XCTAssertNotNil(item.receipt.number)
            XCTAssertEqual(item.path, path)
            // The Windows writer holds the file exclusively. Inspect the
            // directory entry without opening the file through Foundation.
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: sibling.path).contains(item.receipt.name))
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

    private func reserveEmpty(_ record: DeskRecovery.Record) throws -> URL {
        let dir = recovery.transactionFolder(record.id)
        let prep = try WorkspacePreparation(directory: dir, transaction: record.id, destinations: ["after-0": path])
        let token = UUID()
        let file = sibling.appendingPathComponent(".airoom-\(token)")
        try prep.reserve(token, path: path, source: dir.appendingPathComponent("after-0"))
        XCTAssertNil(try prep.pending()?.receipt.number)
        try Data().write(to: file, options: .withoutOverwriting)
        return file
    }

    func testReservationWithoutIdentityLeavesEmptyFileAndReportsItsLocation() throws {
        let file = try reserveEmpty(prepare())
        let identity = try XCTUnwrap(TransactionFiles().entry(at: file))
        try replacement.write(to: target)
        let result = try reopen()
        XCTAssertEqual(result.retainedPreparations.map(\.path), [file.path])
        XCTAssertEqual(try TransactionFiles().entry(at: file), identity)
        XCTAssertEqual(try Data(contentsOf: file), Data())
    }

    func testReservationCannotSkipContentOrExtraLink() throws {
        let file = try reserveEmpty(prepare())
        try replacement.write(to: target)
        try Data([1]).write(to: file)
        try expectPreserved(file)
        try Data().write(to: file)
        let other = base.appendingPathComponent("second-owner")
        try TransactionFiles().linkExclusive(from: file, to: other)
        try expectPreserved(file)
        try fm.removeItem(at: other)
        XCTAssertEqual(try reopen().retainedPreparations.map(\.path), [file.path])
    }

    func testReservationReportSurvivesAnotherInterruptedRollback() throws {
        let file = try reserveEmpty(prepare())
        try replacement.write(to: target)
        let failing = DeskRecovery(folder: project, journal: journal, targets: [:], onCreate: { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        XCTAssertThrowsError(try failing.recover { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertEqual(try Data(contentsOf: file), Data())
        XCTAssertEqual(try Data(contentsOf: target), replacement)
        XCTAssertEqual(try reopen().retainedPreparations.map(\.path), [file.path])
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    #if os(Windows)
    func testReservationCannotSkipNamedStreams() throws {
        let file = try reserveEmpty(prepare())
        XCTAssertEqual(try WindowsFileFixture.sampleStream(file, write: true), 42)
        try expectPreserved(file)
        XCTAssertEqual(try WindowsFileFixture.sampleStream(file), 42)
    }
    #else
    func testDeviceChangeRequiresStableParentAndFileBirth() throws {
        let record = try prepare()
        let tx = recovery.transactionFolder(record.id)
        let source = tx.appendingPathComponent("after-0")
        let prep = try WorkspacePreparation(directory: tx, transaction: record.id, destinations: ["after-0": path])
        let token = UUID()
        let file = sibling.appendingPathComponent(".airoom-\(token)")
        try prep.reserve(token, path: path, source: source)
        try Data(replacement.prefix(256)).write(to: file)
        let parent = open(sibling.path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(parent, 0)
        defer { close(parent) }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var info = stat(), frozen = stat()
        XCTAssertEqual(fstat(reader.fileDescriptor, &info), 0)
        XCTAssertEqual(lstat(source.path, &frozen), 0)
        let actual = try XCTUnwrap(PreparationAnchor.read(parent: parent, file: reader.fileDescriptor, info: info, source: frozen))
        let entry = try XCTUnwrap(TransactionFiles().entry(at: file))
        let old = TransactionFiles.Entry(kind: .regular, volume: entry.volume ^ 1, number: entry.number)
        try prep.record(token, file: old, anchor: actual)
        let receipt = tx.appendingPathComponent("preparing.json")
        let data = try Data(contentsOf: receipt)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // A partial identity must never be reinterpreted as a device change.
        for field in ["volume", "number", "upper", "anchor"] {
            var changed = original
            changed.removeValue(forKey: field)
            try JSONSerialization.data(withJSONObject: changed).write(to: receipt)
            try expectPreserved(file)
        }
        var keys = ["parentNumber", "parentBirth", "fileBirth"]
        #if os(macOS)
        keys.append("volumeUUID")
        #endif
        for key in keys {
            var changed = original
            var anchor = try XCTUnwrap(changed["anchor"] as? [String: Any])
            if key == "volumeUUID" { anchor[key] = UUID().uuidString }
            else if key == "parentNumber" { anchor[key] = actual.parentNumber ^ 1 }
            else { anchor[key] = ["seconds": 1, "nanos": 0] }
            changed["anchor"] = anchor
            try JSONSerialization.data(withJSONObject: changed).write(to: receipt)
            try expectPreserved(file)
        }
        try data.write(to: receipt)
        try reopen()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
    }
    #endif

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
