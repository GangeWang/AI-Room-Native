import Foundation
import XCTest
@testable import AIROOMCore

/// Restoring and importing through StateRestorer, with a test key instead of the Keychain.
@MainActor
final class StateRestorerTests: XCTestCase {
    private var language = InterfaceLanguage.english

    private func store() throws -> (LocalStateStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-restorer-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (try LocalStateStore(root: dir, protector: BackupTestProtector()), dir)
    }

    private func savedWithSchedule() -> SavedState {
        var state = SavedState()
        state.settings.userName = "fixture"
        state.schedules = [ScheduledActivity(name: "中午", action: .reminder, text: "休息", hour: 12, minute: 0)]
        return state
    }

    func testARestoredBackupComesBackPausedWithItsMessage() throws {
        let (store, _) = try store()
        try store.save(savedWithSchedule())
        let backup = try store.backup()
        try store.save(SavedState())
        let restorer = StateRestorer(language: { [unowned self] in language })
        guard case .restored(let state, let paused, let message) = restorer.replace(from: .backup(backup), in: store, drafts: nil)
        else { return XCTFail("not restored") }
        XCTAssertEqual(state.settings.userName, "fixture")
        XCTAssertFalse(state.schedules[0].enabled)
        XCTAssertTrue(paused)
        XCTAssertEqual(message, "Restore complete. Check the CLI sign-ins on this Mac.")
        XCTAssertEqual(try store.load(), state, "written before it is handed back")
    }

    func testAnImportUsesTheImportMessage() throws {
        let (store, _) = try store()
        try store.save(SavedState())
        language = .zhTW
        let restorer = StateRestorer(language: { [unowned self] in language })
        guard case .restored(_, let paused, let message) = restorer.replace(
            from: .portable(PortableExport(state: SavedState(), attachments: [:])), in: store, drafts: nil)
        else { return XCTFail("not imported") }
        XCTAssertEqual(message, "匯入完成，原本的資料已先備份。請在這台 Mac 重新登入各 CLI。")
        XCTAssertEqual(paused, SavedState().autoChat.enabled || SavedState().dailyOpening.enabled)
    }

    func testAnUnreadableCurrentStateWaitsForTheOwnerThenUsesTheConfirmedCopy() throws {
        let (store, folder) = try store()
        try store.save(savedWithSchedule())
        let backup = try store.backup()
        try Data("damaged fixture".utf8).write(to: folder.appendingPathComponent("state.aesgcm"))
        let restorer = StateRestorer(language: { [unowned self] in language })
        var changes = 0
        restorer.onChange = { changes += 1 }

        guard case .needsConfirmation = restorer.replace(from: .backup(backup), in: store, drafts: nil)
        else { return XCTFail("should wait for the owner") }
        let copy = try XCTUnwrap(restorer.unverifiedCopy)
        XCTAssertEqual(restorer.cancelPendingConfirmation(), copy, "a cancel names the copy it keeps")
        XCTAssertNil(restorer.unverifiedCopy)
        XCTAssertNil(restorer.cancelPendingConfirmation(), "nothing to cancel twice")
        XCTAssertNil(restorer.takePendingConfirmation(), "nothing left after cancelling")

        _ = restorer.replace(from: .backup(backup), in: store, drafts: nil)
        let pending = try XCTUnwrap(restorer.takePendingConfirmation())
        XCTAssertNil(restorer.unverifiedCopy, "taking it clears the question")
        XCTAssertNotEqual(pending.copy, copy, "each attempt keeps its own raw copy")
        guard case .restored(_, _, let message) = restorer.replace(from: pending.source, in: store, drafts: nil,
                                                                  confirmedUnverifiedCopy: pending.copy)
        else { return XCTFail("confirmed restore failed") }
        XCTAssertEqual(message, "Data replaced. The raw copy is still in the backup list.")
        XCTAssertEqual(changes, 4, "copy set, cleared, set, cleared")
    }

    func testAFailureIsReportedAndNothingWaits() throws {
        let (store, folder) = try store()
        try store.save(SavedState())
        let missing = folder.appendingPathComponent("no-such-backup.aesgcm")
        let restorer = StateRestorer(language: { [unowned self] in language })
        guard case .failed(let message) = restorer.replace(from: .backup(missing), in: store, drafts: nil)
        else { return XCTFail("should fail") }
        XCTAssertTrue(message.hasPrefix("Could not replace current data · "))
        XCTAssertNil(restorer.unverifiedCopy)
    }
}
