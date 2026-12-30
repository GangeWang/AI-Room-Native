import Foundation
import XCTest
@testable import AIROOMCore

/// Restoring and importing through StateRestorer, with a test key instead of the Keychain.
@MainActor
final class StateRestorerTests: XCTestCase {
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
        let restorer = StateRestorer()
        guard case .restored(let state, let paused, let completion) = restorer.replace(from: .backup(backup), in: store, drafts: nil)
        else { return XCTFail("not restored") }
        XCTAssertEqual(state.settings.userName, "fixture")
        XCTAssertFalse(state.schedules[0].enabled)
        XCTAssertTrue(paused)
        XCTAssertEqual(completion, .backup)
        XCTAssertEqual(try store.load(), state, "written before it is handed back")
    }

    func testBackupAndImportInterruptOnlyTheLostRepliesBeforeWritingToDisk() throws {
        let (store, _) = try store()
        let messages: [ChatMessage] = [
            ChatMessage(role: .user, body: "keep this question"),
            ChatMessage(role: .assistant, body: "kept", delivery: .completed),
            ChatMessage(role: .assistant, body: "執行中", delivery: .inProgress),
            ChatMessage(role: .assistant, body: "unfinished text", delivery: .inProgress)
        ]
        let topic = Conversation(agent: .codex, messages: messages, draft: "下一題")
        let original = SavedState(conversations: [topic])
        try store.save(original)
        let file = try store.backup()
        let exported = PortableExport(state: original, attachments: [:])
        var expected = topic
        for i in [2, 3] { expected.messages[i].delivery = .interrupted }
        for source in [StateRestorer.Source.backup(file), .portable(exported)] {
            try store.save(SavedState())
            let result = StateRestorer().replace(from: source, in: store, drafts: nil)
            guard case .restored(let restored, _, _) = result else { return XCTFail("Expected recovery") }
            XCTAssertEqual(restored.conversations, [expected])
            XCTAssertEqual(try store.load().conversations, [expected])
            XCTAssertEqual(restored.conversations.first?.messages.filter(\.belongsInHistory), Array(messages.prefix(2)))
        }
        XCTAssertEqual(exported.state.conversations, [topic])
    }

    func testAnImportUsesTheImportMessage() throws {
        let (store, _) = try store()
        try store.save(SavedState())
        let restorer = StateRestorer()
        guard case .restored(_, let paused, let completion) = restorer.replace(
            from: .portable(PortableExport(state: SavedState(), attachments: [:])), in: store, drafts: nil)
        else { return XCTFail("not imported") }
        XCTAssertEqual(completion, .portable)
        XCTAssertEqual(paused, SavedState().autoChat.enabled || SavedState().dailyOpening.enabled)
    }

    func testAnUnreadableCurrentStateWaitsForTheOwnerThenUsesTheConfirmedCopy() throws {
        let (store, folder) = try store()
        try store.save(savedWithSchedule())
        let backup = try store.backup()
        try Data("damaged fixture".utf8).write(to: folder.appendingPathComponent("state.aesgcm"))
        let restorer = StateRestorer()
        var changes = 0
        restorer.onChange = { changes += 1 }

        guard case .needsConfirmation(let requestedCopy) = restorer.replace(from: .backup(backup), in: store, drafts: nil)
        else { return XCTFail("should wait for the owner") }
        let copy = try XCTUnwrap(restorer.unverifiedCopy)
        XCTAssertEqual(requestedCopy, copy)
        XCTAssertEqual(restorer.cancelPendingConfirmation(), copy, "a cancel names the copy it keeps")
        XCTAssertNil(restorer.unverifiedCopy)
        XCTAssertNil(restorer.cancelPendingConfirmation(), "nothing to cancel twice")
        XCTAssertNil(restorer.takePendingConfirmation(), "nothing left after cancelling")

        _ = restorer.replace(from: .backup(backup), in: store, drafts: nil)
        let pending = try XCTUnwrap(restorer.takePendingConfirmation())
        XCTAssertNil(restorer.unverifiedCopy, "taking it clears the question")
        XCTAssertNotEqual(pending.copy, copy, "each attempt keeps its own raw copy")
        guard case .restored(_, _, let completion) = restorer.replace(from: pending.source, in: store, drafts: nil,
                                                                  confirmedUnverifiedCopy: pending.copy)
        else { return XCTFail("confirmed restore failed") }
        XCTAssertEqual(completion, .confirmed)
        XCTAssertEqual(changes, 4, "copy set, cleared, set, cleared")
    }

    func testAFailureIsReportedAndNothingWaits() throws {
        let (store, folder) = try store()
        try store.save(SavedState())
        let missing = folder.appendingPathComponent("no-such-backup.aesgcm")
        let restorer = StateRestorer()
        guard case .failed(let error) = restorer.replace(from: .backup(missing), in: store, drafts: nil)
        else { return XCTFail("should fail") }
        XCTAssertFalse(error.localizedDescription.isEmpty)
        XCTAssertNil(restorer.unverifiedCopy)
    }
}
