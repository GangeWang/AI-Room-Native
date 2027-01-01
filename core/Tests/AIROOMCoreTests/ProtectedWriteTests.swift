import Foundation
import XCTest
@testable import AIROOMCore

final class ProtectedWriteTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private var stateFile: URL { root.appendingPathComponent("state.aesgcm") }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("protected-write-\(UUID())", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    }

    private func store() throws -> LocalStateStore {
        try LocalStateStore(root: root, protector: BackupTestProtector())
    }

    private func denied() throws -> LocalStateStore {
        try LocalStateStore(root: root, protector: BackupTestProtector()) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    private func names(_ directory: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func mode(_ file: URL) throws -> Int {
        try XCTUnwrap(fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber).intValue
    }

    @MainActor
    func testFailedPermissionsKeepProjectAndRoomOnDiskAndNeverMoveTheCopy() throws {
        let flowID = UUID()
        let source = root.appendingPathComponent("original")
        let copies = root.appendingPathComponent("flows/\(flowID.uuidString)/tasks/unaccepted")
        let room = TeamRoom(projectID: flowID)
        var flow = ProjectFlow(id: flowID, title: "Fixture", folder: source.path, members: [.claude, .codex])
        flow.roomID = room.id
        try store().save(SavedState(rooms: [room], projectFlows: [flow]))
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: copies, withIntermediateDirectories: true)
        let file = copies.appendingPathComponent("sample.txt")
        try Data("pending".utf8).write(to: file)
        let original = try Data(contentsOf: stateFile)
        let state = ArchiveState(persistence: try denied(), runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        state.acceptLoadedState(try store().load())
        let coordinator = ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: ScriptedRunner(), workspace: root, quotaWaits: RecordingQuotaWaits(),
            activity: ActivityState(), moveToTrash: { _ in XCTFail("The save failed before moving copies") }))

        XCTAssertFalse(coordinator.delete(flowID))
        XCTAssertEqual(state.archive.projectFlows.map(\.id), [flowID])
        XCTAssertEqual(state.archive.rooms.map(\.id), [room.id])
        let reopened = try store().load()
        XCTAssertEqual(reopened.projectFlows.map(\.id), [flowID])
        XCTAssertEqual(reopened.rooms.map(\.id), [room.id])
        XCTAssertEqual(try Data(contentsOf: stateFile), original)
        XCTAssertEqual(try Data(contentsOf: file), Data("pending".utf8))
        XCTAssertEqual(try names(root), expectedAfterMaterialLock(["flows", "original", "state.aesgcm"]))
    }

    func testFailedFirstWritePublishesNothing() throws {
        let persistence = try denied()
        XCTAssertThrowsError(try persistence.save(SavedState())) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(try names(root), expectedAfterMaterialLock([]))
    }

    func testFailedAttachmentReplacementKeepsPreviousBytes() throws {
        let id = UUID()
        let existing = Data([7, 4, 0, 255])
        try store().storeAttachment(existing, id: id)
        let directory = root.appendingPathComponent("attachments")
        let before = try names(directory)
        XCTAssertThrowsError(try denied().storeAttachment(Data([3]), id: id))
        XCTAssertEqual(try store().loadAttachment(id: id), existing)
        XCTAssertEqual(try names(directory), before)
    }

    func testFailedBackupLeavesNoPartialOrHiddenFile() throws {
        let persistence = try denied()
        XCTAssertThrowsError(try persistence.backup()) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertTrue(persistence.backups().isEmpty)
        XCTAssertEqual(try names(root.appendingPathComponent("backups")), [])
    }

    func testFailedRestoreKeepsTheCurrentStateAndItsSafetyCopy() throws {
        let persistence = try store()
        var archive = SavedState()
        archive.settings.userName = "backup"
        try persistence.save(archive)
        let backup = try persistence.backup()
        archive.settings.userName = "current"
        try persistence.save(archive)
        let bytes = try Data(contentsOf: stateFile)
        XCTAssertThrowsError(try denied().restore(from: backup)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(try store().load().settings.userName, "current")
        XCTAssertEqual(try Data(contentsOf: stateFile), bytes)
        let safety = try XCTUnwrap(persistence.backups().first(where: { $0.beforeRestore }))
        XCTAssertEqual(try Data(contentsOf: safety.url), bytes)
    }

    func testFailedMaterialPermissionsDoNotPublishStateOrAttachments() throws {
        let persistence = try store()
        try persistence.save(SavedState())
        let before = try Data(contentsOf: stateFile)
        let item = ChatAttachment(fileName: "notes.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        let failing = try LocalStateStore(root: root, protector: BackupTestProtector()) { file in
            if file.lastPathComponent == "\(item.id.uuidString).aesgcm" { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        var updated = try persistence.load()
        updated.settings.userName = "not committed"
        XCTAssertThrowsError(try failing.save(updated, adding: [PickedMaterial(attachment: item, data: Data([1]))])) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(try Data(contentsOf: stateFile), before)
        XCTAssertEqual(try names(root), expectedAfterMaterialLock(["state.aesgcm"]))
    }

    func testFailedFinalRenamePreservesDestinationAndRemovesStagingFiles() throws {
        let persistence = try store()
        try fm.createDirectory(at: stateFile, withIntermediateDirectories: false)
        let marker = stateFile.appendingPathComponent("untouched")
        try Data([9]).write(to: marker)
        XCTAssertThrowsError(try persistence.save(SavedState()))
        XCTAssertEqual(try Data(contentsOf: marker), Data([9]))
        XCTAssertEqual(try names(root), expectedAfterMaterialLock(["state.aesgcm"]))
    }

    func testSuccessfulWritesPublishPrivateFilesAndNoTemporaryItems() throws {
        let persistence = try store()
        var archive = SavedState()
        try persistence.save(archive)
        archive.settings.userName = "replacement"
        try persistence.save(archive)
        XCTAssertEqual(try store().load().settings.userName, "replacement")
        let id = UUID()
        try persistence.storeAttachment(Data([8]), id: id)
        let backup = try persistence.backup()
        XCTAssertEqual(try mode(stateFile), 0o600)
        XCTAssertEqual(try mode(root.appendingPathComponent("attachments/\(id.uuidString).aesgcm")), 0o600)
        XCTAssertEqual(try mode(backup), 0o600)
        XCTAssertEqual(try names(root), expectedAfterMaterialLock(["attachments", "backups", "state.aesgcm"]))
        XCTAssertEqual(try names(backup.deletingLastPathComponent()), [backup.lastPathComponent])
    }
}
