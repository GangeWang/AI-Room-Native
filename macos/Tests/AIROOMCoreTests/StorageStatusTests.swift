import XCTest
import AIROOMCore

final class StorageStatusTests: XCTestCase {
    func testEditingAndWritingAreSeparatePermissions() {
        XCTAssertTrue(StorageStatus.saved.canEdit)
        XCTAssertTrue(StorageStatus.saved.canPersist)
        XCTAssertTrue(StorageStatus.memoryOnly.canEdit)
        XCTAssertFalse(StorageStatus.memoryOnly.canPersist)
        XCTAssertFalse(StorageStatus.unavailable.canEdit)
        XCTAssertFalse(StorageStatus.unavailable.canPersist)
    }

    func testOnlyUnavailableStorageNeedsTheRestoreFlagToDecideWhetherToWarn() {
        for pending in [false, true] {
            XCTAssertNil(QuitConfirmation.reason(storage: .saved, restoreQuestionPending: pending))
            XCTAssertEqual(QuitConfirmation.reason(storage: .memoryOnly, restoreQuestionPending: pending), .memoryOnly)
        }
        XCTAssertNil(QuitConfirmation.reason(storage: .unavailable, restoreQuestionPending: false))
        XCTAssertEqual(QuitConfirmation.reason(storage: .unavailable, restoreQuestionPending: true), .restoreQuestion)
    }
}
