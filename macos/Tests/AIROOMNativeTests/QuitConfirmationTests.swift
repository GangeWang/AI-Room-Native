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
        let file = root.appendingPathComponent("state.aesgcm")
        let broken = Data("unreadable fixture".utf8)
        try broken.write(to: file)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertNil(QuitConfirmation.reason(for: model))
        model.restore(from: backup)
        XCTAssertEqual(QuitConfirmation.reason(for: model), .restoreQuestion)
        model.cancelUnverifiedRestore()
        XCTAssertTrue(model.memberLife.addMemory(.claude, text: "memory-only fixture"))
        XCTAssertEqual(QuitConfirmation.reason(for: model), .memoryOnly)

        model.restore(from: backup)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(QuitConfirmation.reason(for: model), .restoreQuestion)
        XCTAssertEqual(model.lifecycle.host.unverifiedCopy, copy)
        XCTAssertEqual(try Data(contentsOf: file), broken)
        XCTAssertEqual(try Data(contentsOf: copy), broken)

        model.cancelUnverifiedRestore()
        XCTAssertEqual(QuitConfirmation.reason(for: model), .memoryOnly)
        XCTAssertTrue(model.memberLife.card(.claude)?.memories.contains { $0.text == "memory-only fixture" } == true)

        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertNil(QuitConfirmation.reason(for: model))

        // A second response to the same question must not restore again.
        let restored = try Data(contentsOf: file)
        let copies = Set(store.backups().map(\.url))
        model.confirmUnverifiedRestore()
        XCTAssertEqual(try Data(contentsOf: file), restored)
        XCTAssertEqual(Set(store.backups().map(\.url)), copies)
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
