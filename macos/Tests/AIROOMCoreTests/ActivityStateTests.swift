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
            let subscription = activity.observeWillChange { seenBefore.append(activity.anythingRunning) }
            defer { subscription.cancel() }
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
        let subscription = activity.observeWillChange { changes += 1 }
        defer { subscription.cancel() }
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
