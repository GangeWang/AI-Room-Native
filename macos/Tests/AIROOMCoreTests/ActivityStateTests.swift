import XCTest
@testable import AIROOMCore

@MainActor
final class ActivityStateTests: XCTestCase {
    func testEveryFlagCountsAsWorkAndAnnouncesTheChangeFirst() {
        let flags: [ReferenceWritableKeyPath<ActivityState, Bool>] = [
            \.roomRunning, \.roundtableRunning, \.projectBusy, \.flowRunning, \.liveActive, \.commandRoomRunning
        ]
        for flag in flags {
            let activity = ActivityState()
            var seenBefore: [Bool] = []
            activity.onWillChange = { seenBefore.append(activity.anythingRunning) }
            XCTAssertFalse(activity.anythingRunning)
            activity[keyPath: flag] = true
            XCTAssertEqual(seenBefore, [false], "the change is announced before it lands")
            XCTAssertTrue(activity.anythingRunning)
            activity[keyPath: flag] = false
            XCTAssertFalse(activity.anythingRunning)
        }
    }

    func testABusyDeskIsOnlyThatMembersDesk() {
        let activity = ActivityState()
        var changes = 0
        activity.onWillChange = { changes += 1 }
        activity.busyAgents.insert(.claude)
        XCTAssertFalse(activity.isDeskIdle(.claude))
        XCTAssertTrue(activity.isDeskIdle(.codex))
        XCTAssertTrue(activity.anythingRunning)
        activity.busyAgents.remove(.claude)
        XCTAssertTrue(activity.isDeskIdle(.claude))
        XCTAssertFalse(activity.anythingRunning)
        XCTAssertEqual(changes, 2)
    }
}
