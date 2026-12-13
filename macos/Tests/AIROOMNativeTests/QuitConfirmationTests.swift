import XCTest
import AIROOMCore
@testable import AIROOMNative

final class QuitConfirmationTests: XCTestCase {
    func testQuittingWithMemoryOnlyChangesNeedsConfirmation() {
        XCTAssertEqual(QuitConfirmation.reason(storage: .memoryOnly, restoreQuestionPending: false), .memoryOnly)
    }

    func testQuittingWithSavedDataNeedsNoConfirmation() {
        XCTAssertNil(QuitConfirmation.reason(storage: .saved, restoreQuestionPending: false))
    }

    func testQuittingWhileStorageIsUnavailableNeedsNoConfirmation() {
        XCTAssertNil(QuitConfirmation.reason(storage: .unavailable, restoreQuestionPending: false))
    }

    func testQuittingWhileARestoreQuestionIsWaitingNeedsConfirmation() {
        XCTAssertEqual(QuitConfirmation.reason(storage: .unavailable, restoreQuestionPending: true), .restoreQuestion)
    }

    /// Restoring again from memory-only editing pauses editing while the owner decides,
    /// so storage reads as unavailable even though the earlier edits exist only in memory.
    @MainActor
    func testMemoryOnlyEditsStillNeedConfirmationWhileARetryQuestionIsWaiting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        try store.save(SavedState())
        let backup = try store.backup()
        try Data("unreadable fixture".utf8).write(to: root.appendingPathComponent("state.aesgcm"))
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.stateLoaded }
        XCTAssertNil(QuitConfirmation.reason(for: model))
        model.restore(from: backup)
        XCTAssertEqual(QuitConfirmation.reason(for: model), .restoreQuestion)
        model.cancelUnverifiedRestore()
        XCTAssertTrue(model.memberLife.addMemory(.claude, text: "memory-only fixture"))
        XCTAssertEqual(QuitConfirmation.reason(for: model), .memoryOnly)

        model.restore(from: backup)
        XCTAssertEqual(model.storage, .unavailable)
        let copy = try XCTUnwrap(model.unverifiedSafetyCopy)
        XCTAssertEqual(QuitConfirmation.reason(for: model), .restoreQuestion)
        XCTAssertEqual(model.unverifiedSafetyCopy, copy)

        model.cancelUnverifiedRestore()
        XCTAssertEqual(QuitConfirmation.reason(for: model), .memoryOnly)
        XCTAssertTrue(model.memberLife.card(.claude)?.memories.contains { $0.text == "memory-only fixture" } == true)

        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.storage, .saved)
        XCTAssertNil(QuitConfirmation.reason(for: model))
    }

    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
