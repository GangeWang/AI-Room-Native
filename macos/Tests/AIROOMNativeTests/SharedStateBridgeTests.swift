import XCTest
import Combine
import AIROOMCore
@testable import AIROOMNative

@MainActor
final class SharedStateBridgeTests: XCTestCase {
    func testArchiveBridgeSurvivesReplacingAndClearingTheSingleCallback() {
        let store = ArchiveStore(persistence: nil, runner: FakeCLIRunner([:]), status: WorkbenchStatus())
        let state = store.state
        var values: [StorageStatus] = []
        let sink = store.objectWillChange.sink { values.append(state.storage) }
        defer { sink.cancel() }
        var legacy: [StorageStatus] = []
        state.onWillChange = { [weak state] in
            if let state { legacy.append(state.storage) }
        }
        state.memoryOnly = true
        XCTAssertEqual(values, [.unavailable])
        XCTAssertEqual(legacy, [.unavailable])
        XCTAssertEqual(store.storage, .memoryOnly)

        state.onWillChange = nil
        state.archive.settings.userName = "Tea"
        XCTAssertEqual(values, [.unavailable, .memoryOnly])
        XCTAssertEqual(legacy, [.unavailable])
        XCTAssertEqual(store.archive.settings.userName, "Tea")
    }

    func testSecondActivityBridgeDoesNotDisconnectTheFirst() {
        let state = ActivityState()
        let original = AgentActivity(state: state)
        var first: [Bool] = []
        let sink = original.objectWillChange.sink { first.append(state.roomRunning) }
        defer { sink.cancel() }
        weak var released: AgentActivity?
        var replacement: [Bool] = []
        do {
            let rebuilt = AgentActivity(state: state)
            released = rebuilt
            let other = rebuilt.objectWillChange.sink { replacement.append(state.roomRunning) }
            state.roomRunning = true
            XCTAssertEqual(first, [false])
            XCTAssertEqual(replacement, [false])
            XCTAssertTrue(original.roomRunning)
            other.cancel()
            withExtendedLifetime(rebuilt) {}
        }
        XCTAssertNil(released)
        state.roomRunning = false
        XCTAssertEqual(first, [false, true])
        XCTAssertEqual(replacement, [false])
        withExtendedLifetime(original) {}
    }
}
