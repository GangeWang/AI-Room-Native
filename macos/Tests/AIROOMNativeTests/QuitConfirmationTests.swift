import XCTest
@testable import AIROOMNative

final class QuitConfirmationTests: XCTestCase {
    func testQuittingWithMemoryOnlyChangesNeedsConfirmation() {
        XCTAssertTrue(QuitConfirmation.isRequired(for: .memoryOnly))
    }

    func testQuittingWithSavedDataNeedsNoConfirmation() {
        XCTAssertFalse(QuitConfirmation.isRequired(for: .saved))
    }

    func testQuittingWhileStorageIsUnavailableNeedsNoConfirmation() {
        XCTAssertFalse(QuitConfirmation.isRequired(for: .unavailable))
    }
}
