import XCTest
import Combine
import AIROOMCore
@testable import AIROOMNative

@MainActor
final class SharedStateBridgeTests: XCTestCase {
    func testAppExposesOnlyReadOnlyArchiveAndActivitySnapshots() {
        func readOnly<Root, Value>(_ path: KeyPath<Root, Value>, line: UInt = #line) {
            XCTAssertFalse(path is WritableKeyPath<Root, Value>, line: line)
        }
        readOnly(\WorkbenchModel.archiveStore.archive)
        readOnly(\ArchiveStore.archive)
        readOnly(\WorkbenchModel.activity.roomRunning)
        readOnly(\WorkbenchModel.activity.roundtableRunning)
        readOnly(\WorkbenchModel.activity.liveActive)
        readOnly(\AgentActivity.busyAgents)
        readOnly(\AgentActivity.roomRunning)
        readOnly(\AgentActivity.roundtableRunning)
        readOnly(\AgentActivity.projectBusy)
        readOnly(\AgentActivity.flowRunning)
        readOnly(\AgentActivity.liveActive)
        readOnly(\AgentActivity.commandRoomRunning)
    }

    func testStorageAvailabilityIsAReadOnlyViewOfTheCoreState() {
        let store = ArchiveStore(persistence: nil, runner: FakeCLIRunner([:]), status: WorkbenchStatus())
        let availability: KeyPath<ArchiveStore, Bool> = \.storageAvailable
        XCTAssertFalse(availability is WritableKeyPath<ArchiveStore, Bool>)
        XCTAssertFalse(store.storageAvailable)
        store.state.memoryOnly = true
        XCTAssertTrue(store.canEdit)
        XCTAssertFalse(store.storageAvailable)
        store.acceptLoadedState(SavedState())
        XCTAssertTrue(store.storageAvailable)
        XCTAssertEqual(store.storage, .saved)
    }

    func testArchiveBridgeSurvivesReplacingAndClearingTheSingleCallback() {
        let store = ArchiveStore(persistence: nil, runner: FakeCLIRunner([:]), status: WorkbenchStatus())
        let state = store.state
        var values: [StorageStatus] = []
        let sink = store.objectWillChange.sink { values.append(state.storage) }
        defer { sink.cancel() }
        var direct: [StorageStatus] = []
        let observer = state.observeWillChange { [weak state] in
            if let state { direct.append(state.storage) }
        }
        state.memoryOnly = true
        XCTAssertEqual(values, [.unavailable])
        XCTAssertEqual(direct, [.unavailable])
        XCTAssertEqual(store.storage, .memoryOnly)

        observer.cancel()
        state.archive.settings.userName = "Tea"
        XCTAssertEqual(values, [.unavailable, .memoryOnly])
        XCTAssertEqual(direct, [.unavailable])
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
