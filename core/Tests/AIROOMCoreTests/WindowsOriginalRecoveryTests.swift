#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore
@testable import AIROOMFiles

/// Leave real NTFS entries in the state immediately after a swap or a
/// deletion rename. All application handles are closed before reopening.
final class WindowsOriginalRecoveryTests: XCTestCase {
    private let fm = FileManager.default
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("or-\(Foundation.UUID())")
    private var project: URL!
    private var target: URL { project.appendingPathComponent("file.txt") }
    private var journal: URL { base.appendingPathComponent("write-back.json") }
    private var recovery: DeskRecovery { DeskRecovery(folder: project, journal: journal, targets: [:]) }
    private let before = Data("original".utf8)
    private let after = Data("proposed".utf8)
    private let mark = KeptFileDetails(mark: Data([1, 2, 3]), flags: DWORD(FILE_ATTRIBUTE_NOT_CONTENT_INDEXED))

    override func setUpWithError() throws {
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        project = base.appendingPathComponent("project")
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        try before.write(to: target)
    }

    override func tearDownWithError() throws {
        if let project, project.deletingLastPathComponent().path != base.path { try WorkspaceCopies().remove(project) }
        try WorkspaceCopies().remove(base)
    }

    private func prepare(deletion: Bool = false) throws -> WorkspacePreparation {
        let proposal = base.appendingPathComponent("new")
        try after.write(to: proposal)
        let record = try recovery.prepare([.init(path: "file.txt", before: target, after: deletion ? nil : proposal)],
                                          preservePermissions: true) { _, _ in [:] }
        var paths = ["before-0": "file.txt"]
        if !deletion { paths["after-0"] = "file.txt" }
        return try WorkspacePreparation(directory: recovery.transactionFolder(record.id), transaction: record.id, destinations: paths,
                                        digest: { read in
                                            let stream = ContentHash.sha256Stream()
                                            try read(stream.update)
                                            return stream.finalize()
                                        })
    }

    private func interruptExchange(reverse: Bool = false) throws -> URL {
        let prep = try prepare()
        let new = prep.directory.appendingPathComponent(reverse ? "before-0" : "after-0")
        let old = prep.directory.appendingPathComponent(reverse ? "after-0" : "before-0")
        if reverse { try after.write(to: target) }
        let token = Foundation.UUID()
        let temp = project.appendingPathComponent(".airoom-\(token)")
        try prep.reserve(token, path: "file.txt", source: new)
        try Data(contentsOf: new).write(to: temp, options: .withoutOverwriting)
        try prep.record(token, file: XCTUnwrap(TransactionFiles().entry(at: temp)))
        let prior = try proof(target, digest: prep.originals.digest)
        let installed = try proof(temp, digest: prep.originals.digest).id
        let item = try prep.originals.begin(prior, path: "file.txt", snapshot: old, installed: installed)
        let kept = item.location(for: target)
        func native(_ file: URL) throws -> String { try XCTUnwrap(WindowsLandingPath.extended(file)) }
        let ok = try native(target).withCString(encodedAs: UTF16.self) { a in
            try native(temp).withCString(encodedAs: UTF16.self) { b in
                try native(kept).withCString(encodedAs: UTF16.self) { c in ReplaceFileW(a, b, c, 0, nil, nil) }
            }
        }
        guard ok else { throw WindowsFileCalls.failure() }
        XCTAssertEqual(try proof(kept, digest: prep.originals.digest), prior)
        return kept
    }

    private func proof(_ file: URL, digest: WorkspacePreparation.StreamDigest? = nil) throws -> OriginalRetention.Proof {
        try withExtendedLifetime(WorkspaceRoot.required(file)) {
            try WindowsOriginals.proof($0.value, at: file, digest: digest)
        }
    }

    private func reopen() throws {
        let result = try recovery.recover { item in
            let archived = self.base.appendingPathComponent(Foundation.UUID().uuidString)
            try self.fm.moveItem(at: item, to: archived)
            return archived
        }
        XCTAssertTrue(result.remainingSnapshots.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: target), before)
    }

    private func expectBlocked(_ kept: URL) throws {
        let journalBefore = try Data(contentsOf: journal)
        let retained = try XCTUnwrap(TransactionFiles().entry(at: kept))
        XCTAssertThrowsError(try reopen()) {
            guard case WorkspaceError.recoveryRequired(let path) = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(PathRules.windows.isSame(path, kept.path), "\(path) vs \(kept.path)")
        }
        XCTAssertEqual(try Data(contentsOf: journal), journalBefore)
        XCTAssertEqual(try TransactionFiles().entry(at: kept), retained)
    }

    func testExchangePreservesCustomRulesStreamsDatesAndLookalikes() throws {
        try mark.install(on: target)
        _ = try WindowsFileFixture.sampleStream(target, write: true)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: target)
        let rules = try WindowsFileFixture.rules(of: target)
        let original = try proof(target)
        let other = project.appendingPathComponent(".airoom-\(Foundation.UUID())")
        try before.write(to: other)
        let unrelated = try proof(other)
        let kept = try interruptExchange()
        let release = try WindowsFileFixture.denyDeletion(of: kept)
        do {
            defer { release() }
            try expectBlocked(kept)
            XCTAssertEqual(try Data(contentsOf: target), after)
        }
        try reopen()
        let final = try proof(target)
        XCTAssertEqual(try WindowsFileFixture.rules(of: target), rules)
        XCTAssertEqual(final.created, original.created)
        XCTAssertEqual(final.modified, original.modified)
        XCTAssertEqual(final.streams, original.streams)
        try mark.check(target)
        XCTAssertEqual(try WindowsFileFixture.sampleStream(target), 42)
        XCTAssertEqual(try proof(other), unrelated)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: project.path).sorted(), [other.lastPathComponent, "file.txt"])
    }

    func testInterruptedRollbackRetiresTheAfterSlotOnly() throws {
        let kept = try interruptExchange(reverse: true)
        XCTAssertEqual(try Data(contentsOf: kept), after)
        try reopen()
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: project.path), ["file.txt"])
    }

    func testSubstitutionAtTheRetainedNameAndExtraLinkAreNeverRetired() throws {
        let kept = try interruptExchange()
        let moved = base.appendingPathComponent("owner")
        try fm.moveItem(at: kept, to: moved)
        try before.write(to: kept)
        try expectBlocked(kept)
        XCTAssertEqual(try Data(contentsOf: kept), before)
        try fm.removeItem(at: kept)
        try fm.moveItem(at: moved, to: kept)
        try TransactionFiles().linkExclusive(from: kept, to: moved)
        try expectBlocked(kept)
        try fm.removeItem(at: moved)
        try reopen()
    }

    func testEqualContentAtTheInstalledNameDoesNotAuthorizeRetirement() throws {
        let kept = try interruptExchange()
        let moved = base.appendingPathComponent("owner")
        try fm.moveItem(at: target, to: moved)
        try after.write(to: target)
        let replacement = try proof(target)
        try expectBlocked(kept)
        XCTAssertEqual(try proof(target), replacement)
        try fm.removeItem(at: target)
        try fm.moveItem(at: moved, to: target)
        try reopen()
    }

    func testChangedRetainedAccessIsNotDiscardedByManualAcceptance() throws {
        let kept = try interruptExchange()
        let revision = try DeskRecovery.journalSnapshot(journal).revision
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: kept)
        try expectBlocked(kept)
        XCTAssertThrowsError(try DeskRecovery.archiveManualRecovery(journal: journal, revision: revision,
                                                                     incompleteStage: nil, trash: { item in
            XCTFail("Unresolved original at \(kept.path)")
            return item
        }))
        XCTAssertEqual(try Data(contentsOf: kept), before)
    }

    func testChangingThePublishedAccessRulesPreservesBothEntries() throws {
        let kept = try interruptExchange()
        let prior = try proof(kept)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: target)
        let current = try proof(target)
        XCTAssertNotEqual(current.access, prior.access)
        try expectBlocked(kept)
        XCTAssertEqual(try proof(kept), prior)
        XCTAssertEqual(try proof(target), current)
    }

    func testExtraRetainedStreamIsNotPartOfTheSnapshot() throws {
        let kept = try interruptExchange()
        let original = try proof(kept)
        _ = try WindowsFileFixture.sampleStream(kept, write: true)
        try setWriteTime(original.modified, on: kept)
        XCTAssertEqual(try proof(kept).modified, original.modified)
        try expectBlocked(kept)
        XCTAssertEqual(try WindowsFileFixture.sampleStream(kept), 42)
    }

    private func setWriteTime(_ modified: Int64, on kept: URL) throws {
        let path = try XCTUnwrap(WindowsLandingPath.extended(kept))
        let writable = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_WRITE_ATTRIBUTES), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let writable, writable != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        var times = FILE_BASIC_INFO()
        times.LastWriteTime.QuadPart = modified
        let ok = SetFileInformationByHandle(writable, FileBasicInfo, &times, DWORD(MemoryLayout<FILE_BASIC_INFO>.size))
        CloseHandle(writable)
        XCTAssertTrue(ok)
    }

    func testTimestampOrFlagAloneBlocksRetirement() throws {
        let kept = try interruptExchange()
        let original = try proof(kept)
        try setWriteTime(original.modified - 10_000_000, on: kept)
        try expectBlocked(kept)
        try setWriteTime(original.modified, on: kept)
        XCTAssertEqual(try proof(kept), original)
        try WindowsFileFixture.setAttributes(kept, readOnly: false, hidden: true)
        try expectBlocked(kept)
        XCTAssertTrue(try WindowsFileFixture.isHidden(kept))
    }

    func testChangedMainStreamWithOriginalTimestampIsNotDiscarded() throws {
        let kept = try interruptExchange()
        let original = try proof(kept)
        let handle = try FileHandle(forWritingTo: kept)
        try handle.write(contentsOf: Data("tampered".utf8))
        try handle.close()
        try setWriteTime(original.modified, on: kept)
        XCTAssertEqual(try proof(kept), original)
        try expectBlocked(kept)
        XCTAssertEqual(try Data(contentsOf: kept), Data("tampered".utf8))
    }

    func testAChangedInstallationIDCannotAuthorizeRetirement() throws {
        let kept = try interruptExchange()
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: journal))
        let directory = recovery.transactionFolder(record.id)
        let receipt = try XCTUnwrap(TransactionFiles().children(of: directory).first { $0.lastPathComponent.hasPrefix("retaining-") })
        let original = try Data(contentsOf: receipt)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var prior = try XCTUnwrap(object["original"] as? [String: Any])
        var id = try XCTUnwrap(prior["id"] as? [String: Any])
        id["high"] = (try XCTUnwrap(id["high"] as? NSNumber)).uint64Value ^ 1
        prior["id"] = id
        var another = object
        another["original"] = prior
        try JSONSerialization.data(withJSONObject: another).write(to: receipt)
        try expectBlocked(kept)
        var installed = try XCTUnwrap(object["installed"] as? [String: Any])
        installed["high"] = (try XCTUnwrap(installed["high"] as? NSNumber)).uint64Value ^ 1
        object["installed"] = installed
        try JSONSerialization.data(withJSONObject: object).write(to: receipt)
        try expectBlocked(kept)
        try original.write(to: receipt)
        try reopen()
    }

    func testManualAcceptanceChecksTheOldFileAndKeepsThePublishedVersion() throws {
        let kept = try interruptExchange()
        let entry = try XCTUnwrap(TransactionFiles().entry(at: target))
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: journal))
        let prep = try WorkspacePreparation(directory: recovery.transactionFolder(record.id), transaction: record.id,
                                            destinations: ["before-0": "file.txt", "after-0": "file.txt"])
        let desk = try WorkspaceDirectory(project)
        XCTAssertTrue(try desk.recoverPreparation(prep).isEmpty)
        try WorkspacePreparation.requireNoOriginals(in: prep.directory)
        XCTAssertFalse(fm.fileExists(atPath: kept.path))
        XCTAssertEqual(try TransactionFiles().entry(at: target), entry)
        XCTAssertEqual(try Data(contentsOf: target), after)
    }

    private func interruptDeletion(crossVolume: Bool) throws {
        if crossVolume {
            let other = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            let volume = try XCTUnwrap(TransactionFiles().entry(at: other)).volume
            try XCTSkipIf(volume == TransactionFiles().entry(at: base)?.volume, "TEMP and the test binary need separate volumes.")
            project = other.appendingPathComponent("or-\(Foundation.UUID())")
            try fm.createDirectory(at: project, withIntermediateDirectories: false)
            try before.write(to: target)
        }
        try mark.install(on: target)
        let original = try proof(target)
        let prep = try prepare(deletion: true)
        do {
            let removals = WorkspaceRoot.PendingRemovals(in: try WorkspaceRoot(project), beside: journal, preparation: prep)
            try removals.hold("file.txt", expected: prep.directory.appendingPathComponent("before-0"), verifyingSnapshot: true)
        }
        let pending = try XCTUnwrap(prep.originals.pending().first)
        XCTAssertEqual(pending.receipt.besideTarget, crossVolume)
        let kept = pending.location(for: target)
        XCTAssertEqual(try proof(kept), original)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        do {
            let release = try WindowsFileFixture.denyDeletion(of: kept)
            defer { release() }
            try expectBlocked(kept)
        }
        try reopen()
        XCTAssertEqual(try proof(target), original)
        XCTAssertFalse(fm.fileExists(atPath: kept.path))
    }

    func testDeletionReturnsExactOriginalAfterBusyReaderCloses() throws { try interruptDeletion(crossVolume: false) }
    func testCrossVolumeDeletionReturnsExactSiblingAfterBusyReaderCloses() throws { try interruptDeletion(crossVolume: true) }

    func testBusySecondOriginalBlocksTheWholePlanUntilRetry() throws {
        let second = project.appendingPathComponent("another.txt")
        try after.write(to: second)
        let record = try recovery.prepare([.init(path: "file.txt", before: target, after: nil),
                                           .init(path: "another.txt", before: second, after: nil)],
                                          preservePermissions: true) { _, _ in [:] }
        let folder = recovery.transactionFolder(record.id)
        let prep = try WorkspacePreparation(directory: folder, transaction: record.id,
                                            destinations: ["before-0": "file.txt", "before-1": "another.txt"])
        do {
            let removals = WorkspaceRoot.PendingRemovals(in: try WorkspaceRoot(project), beside: journal, preparation: prep)
            try removals.hold("file.txt", expected: folder.appendingPathComponent("before-0"), verifyingSnapshot: true)
            try removals.hold("another.txt", expected: folder.appendingPathComponent("before-1"), verifyingSnapshot: true)
        }
        let pending = try prep.originals.pending()
        XCTAssertEqual(pending.count, 2)
        let item = try XCTUnwrap(pending.last)
        let kept = item.location(for: project.appendingPathComponent(item.path))
        do {
            let release = try WindowsFileFixture.denyDeletion(of: kept)
            defer { release() }
            try expectBlocked(kept)
            XCTAssertEqual(try prep.originals.pending().count, 2)
            XCTAssertFalse(fm.fileExists(atPath: target.path))
            XCTAssertFalse(fm.fileExists(atPath: second.path))
        }
        try reopen()
        XCTAssertEqual(try Data(contentsOf: second), after)
    }
}
#endif
