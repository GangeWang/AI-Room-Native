import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// A never-published new attachment can be left behind without changing any
/// previous attachment. Keep its receipt so a later open can retry cleanup.
@MainActor
final class StateOnlyRecoveryTests: XCTestCase {
    private let disk = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("orphan-\(UUID())", isDirectory: true)
    private let id = UUID()
    private var attachment: URL { root.appendingPathComponent("attachments/\(id).aesgcm") }
    private var live: URL { root.appendingPathComponent("state.aesgcm") }

    private func store(at folder: URL) throws -> LocalStateStore {
        try LocalStateStore(root: folder, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
    }

    private func state(_ user: String) -> SavedState {
        var value = SavedState()
        value.settings.userName = user
        return value
    }

    private func blockRemoval(_ block: Bool) throws {
        #if os(Windows)
        try WindowsFileFixture.setAttributes(attachment, readOnly: block, hidden: false)
        #elseif os(macOS)
        try FileManager.default.setAttributes([.immutable: block], ofItemAtPath: attachment.path)
        #else
        try FileManager.default.setAttributes([.posixPermissions: block ? 0o500 : 0o700],
                                              ofItemAtPath: attachment.deletingLastPathComponent().path)
        #endif
    }

    private func addOrphan() throws -> URL {
        try disk.createPrivateDirectory(attachment.deletingLastPathComponent())
        let transaction = MaterialTransaction(root: root)
        let folder = try transaction.begin(ids: [id], encrypted: true)
        let staged = try store(at: folder)
        try staged.save(state("never published"))
        try staged.storeAttachment(Data([7]), id: id)
        try transaction.install(id, from: folder)
        return folder
    }

    private func withOrphan(_ check: (LocalStateStore) throws -> Void) throws {
        try disk.createPrivateDirectory(root)
        defer { try? disk.removeDirectory(root) }
        let local = try store(at: root)
        try local.save(state("current"))
        let folder = try addOrphan()
        let transaction = MaterialTransaction(root: root)
        let original = try XCTUnwrap(disk.entry(at: attachment))
        let bytes = try disk.read(attachment)
        try blockRemoval(true)
        do {
            defer { XCTAssertNoThrow(try blockRemoval(false)) }
            XCTAssertThrowsError(try transaction.recover()) { XCTAssertTrue($0 is AttachmentRollbackError) }
            try check(local)
            XCTAssertEqual(try disk.entry(at: attachment), original)
            XCTAssertEqual(try disk.read(attachment), bytes)
            XCTAssertNotNil(try disk.entry(at: folder))
        }
        let reopened = try store(at: root)
        XCTAssertNotEqual(try reopened.load().settings.userName, "never published")
        XCTAssertNil(try disk.entry(at: attachment))
        XCTAssertNil(try disk.entry(at: folder))
    }

    private func recover(portable: Bool, damaged: Bool) throws {
        try withOrphan { local in
            let source: StateRestorer.Source
            let expected = portable ? "from password" : "from backup"
            if portable {
                // Export from a separate store with no attachment files.
                let clean = try store(at: root.appendingPathComponent("source", isDirectory: true))
                try clean.save(state(expected))
                let password = "fixture password"
                let file = root.appendingPathComponent("no-files.airoomexport")
                try clean.exportPortable(to: file, password: password, rounds: 10_000)
                let opened = try local.openPortable(file, password: password)
                XCTAssertTrue(opened.attachments.isEmpty)
                source = .portable(opened)
            } else {
                try local.save(state(expected))
                source = .backup(try local.backup())
                try local.save(state("current"))
            }
            if damaged { try Data("broken".utf8).write(to: FileAccessPath.url(live)) }
            let before = try disk.read(live)
            let restorer = StateRestorer()
            var result = restorer.replace(from: source, in: local, drafts: nil)
            if damaged {
                guard case .needsConfirmation(let copy) = result else { return XCTFail("Missing confirmation") }
                XCTAssertEqual(try disk.read(live), before)
                XCTAssertEqual(try disk.read(copy), before)
                let pending = try XCTUnwrap(restorer.takePendingConfirmation())
                result = restorer.replace(from: pending.source, in: local, drafts: nil, confirmedUnverifiedCopy: pending.copy)
                XCTAssertEqual(try disk.read(copy), before)
            }
            if case .failed(let error) = result { throw error }
            guard case .restored(let value, _, let completion) = result else { return XCTFail("No result") }
            XCTAssertEqual(completion, damaged ? .confirmed : (portable ? .portable : .backup))
            XCTAssertEqual(value.settings.userName, expected)
            XCTAssertEqual(try store(at: root).load().settings.userName, expected)
        }
    }

    private func interruptedArchive() throws -> ArchiveState {
        let local = try store(at: root)
        let host = ArchiveState(persistence: local, runner: FakeCLIRunner([:]))
        let lounge = TeamRoom(title: "Synthetic", participants: [.codex])
        host.acceptLoadedState(SavedState(rooms: [lounge]))
        try host.saveArchive()
        _ = try addOrphan()
        try blockRemoval(true)
        return host
    }

    private func cleanup() {
        try? blockRemoval(false)
        try? disk.removeDirectory(root)
    }

    private func finish(_ running: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while running(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(running())
    }

    func testRoundtableRollbackWarningClearsOnlyAfterAdoptionAndPublication() async throws {
        defer { cleanup() }
        let host = try interruptedArchive()
        let local = try XCTUnwrap(host.persistence)
        let activity = ActivityState()
        let table = RoundtableEngine(state: host, deliberation: RecordingDeliberation(),
                                     services: RoundtableServices(runner: ScriptedRunner(), workspace: root, activity: activity))
        let bytes = Data("fresh".utf8)
        let file = ChatAttachment(fileName: "new.txt", kind: .text, mediaType: "text/plain", byteCount: bytes.count)
        func open() -> UUID? {
            table.open(title: "Review", kind: .review, material: "Text", attachments: [], members: [.claude, .codex],
                       lead: .claude, peerReview: false, pickedFiles: [PickedMaterial(attachment: file, data: bytes)])
        }
        XCTAssertNil(open())
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs(local: true))
        XCTAssertTrue(host.archive.roundtableTopics.isEmpty)
        XCTAssertNil(try disk.entry(at: attachment.deletingLastPathComponent().appendingPathComponent("\(file.id).aesgcm")))
        try blockRemoval(false)
        var adopted = 0
        let listener = host.observeWillChange {
            guard table.isRunning else { return }
            adopted += 1
            if adopted == 1 {
                XCTAssertEqual(host.archive.roundtableTopics.first?.attachments.first?.id, file.id)
                XCTAssertEqual(try? local.loadAttachment(id: file.id), bytes)
                host.afterMaterialTransaction(rollbackFailed: true)
            }
        }
        XCTAssertNotNil(open())
        XCTAssertEqual(adopted, 1)
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs())
        XCTAssertNil(try disk.entry(at: attachment))
        withExtendedLifetime(listener) {}
        table.stop()
        try await finish { table.isRunning }
    }

    func testImageRollbackWarningClearsOnlyAfterAdoptionAndPublication() async throws {
        defer { cleanup() }
        let host = try interruptedArchive()
        let local = try XCTUnwrap(host.persistence)
        let activity = ActivityState()
        let images = ImageGenerationEngine(state: host, services: ImageGenerationServices(
            runner: ScriptedRunner(), workspace: root, activity: activity))
        let url = root.appendingPathComponent("tea.png")
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII="))
        try bytes.write(to: url)
        let pick = try XCTUnwrap(images.pickReference(url))
        let room = try XCTUnwrap(host.archive.rooms.first)
        var starts = 0
        func submit() -> Bool {
            images.submitImage(request: "Tea", references: [pick], in: room.id) { starts += 1 }
        }
        XCTAssertFalse(submit())
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs(local: true))
        XCTAssertTrue(host.archive.rooms[0].entries.isEmpty)
        XCTAssertFalse(try local.attachmentIDs().contains(pick.image.attachment.id))
        try blockRemoval(false)
        var adopted = false
        let listener = host.observeWillChange {
            guard activity.roomRunning else { return }
            adopted = true
            XCTAssertEqual(host.archive.rooms[0].entries.first?.images.first?.id, pick.image.id)
            XCTAssertEqual(try? local.loadAttachment(id: pick.image.attachment.id), bytes)
        }
        XCTAssertTrue(submit())
        XCTAssertTrue(adopted)
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs())
        XCTAssertNil(try disk.entry(at: attachment))
        withExtendedLifetime(listener) {}
        images.stop()
        try await finish { activity.roomRunning }
    }

    func testExportRefreshesTheWarningOnFailureAndAfterRecovery() throws {
        defer { cleanup() }
        let host = try interruptedArchive()
        let center = BackupCenter(state: host, drafts: ChatDraftBook(state: host) { _ in ("", []) }) { _ in }
        let output = root.appendingPathComponent("result.airoomexport")
        XCTAssertFalse(center.exportPortable(to: output, password: "fixture-only"))
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs(local: true))
        XCTAssertNil(try disk.entry(at: output))
        try blockRemoval(false)
        XCTAssertTrue(center.exportPortable(to: output, password: "fixture-only"))
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs())
        XCTAssertNil(try disk.entry(at: attachment))
    }

    func testBackupOnlyClearsTheWarningWhenMigrationActuallyRecovers() throws {
        defer { cleanup() }
        let host = try interruptedArchive()
        let center = BackupCenter(state: host, drafts: ChatDraftBook(state: host) { _ in ("", []) }) { _ in }
        let local = try XCTUnwrap(host.persistence)
        host.refreshAttachmentRepair(using: local)
        try blockRemoval(false)
        center.backup()
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs(local: true))
        XCTAssertNotNil(try disk.entry(at: attachment))
        try disk.writeNew(JSONEncoder().encode(host.archive), to: root.appendingPathComponent("state.json"))
        try disk.unlinkIfPresent(live)
        center.backup()
        XCTAssertEqual(host.pendingAttachmentRepair, AttachmentRepairs())
        XCTAssertNil(try disk.entry(at: attachment))
        XCTAssertNotNil(try disk.entry(at: live))
    }

    func testRefreshSkipsCleanAndTransferredOnlyStatesButRetriesUnknownState() throws {
        final class Probe: SavedStateHolding, AttachmentRepairTracking {
            let persistence: LocalStateStore?
            var archive = SavedState()
            var storageAvailable: Bool { true }
            var pendingAttachmentRepair: AttachmentRepairs? = AttachmentRepairs()
            var reads = 0
            init(_ store: LocalStateStore) { persistence = store }
            func refreshAttachmentRepair(using store: LocalStateStore) { reads += 1 }
            func persist() {}
        }
        defer { cleanup() }
        let probe = Probe(try store(at: root))
        probe.afterMaterialTransaction()
        probe.pendingAttachmentRepair = AttachmentRepairs(transferred: true)
        probe.afterMaterialTransaction()
        XCTAssertEqual(probe.reads, 0)
        probe.pendingAttachmentRepair = nil
        probe.afterMaterialTransaction()
        XCTAssertEqual(probe.reads, 1)
        probe.pendingAttachmentRepair = AttachmentRepairs()
        probe.afterMaterialTransaction(rollbackFailed: true)
        XCTAssertEqual(probe.reads, 2)
    }

    func testBackupRestoresWithLockedNewAttachment() async throws {
        try recover(portable: false, damaged: false)
    }

    func testConfirmedBackupRescuesDamagedStateWithLockedNewAttachment() async throws {
        try recover(portable: false, damaged: true)
    }

    func testEmptyImportRestoresWithLockedNewAttachment() async throws {
        try recover(portable: true, damaged: false)
    }

    func testConfirmedEmptyImportRescuesDamagedStateWithLockedNewAttachment() async throws {
        try recover(portable: true, damaged: true)
    }

    func testUnfinishedCleanupStillBlocksMaterialWritesAndExport() async throws {
        try withOrphan { local in
            let before = try disk.read(live)
            let other = UUID()
            let incoming = PortableExport(state: state("with attachment"), attachments: [other.uuidString: Data([9])])
            XCTAssertThrowsError(try local.save(state("other"), adding: [])) { XCTAssertTrue($0 is AttachmentRollbackError) }
            XCTAssertThrowsError(try local.importPortable(incoming)) { XCTAssertTrue($0 is AttachmentRollbackError) }
            XCTAssertThrowsError(try local.exportPortable(password: "fixture password", rounds: 10_000)) {
                XCTAssertTrue($0 is AttachmentRollbackError)
            }
            XCTAssertEqual(try disk.read(live), before)
            XCTAssertEqual(try local.load().settings.userName, "current")
            XCTAssertEqual(try local.attachmentIDs(), [id])
        }
    }
}
