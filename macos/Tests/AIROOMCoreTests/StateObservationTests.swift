import XCTest
@testable import AIROOMCore

@MainActor
final class StateObservationTests: XCTestCase {
    func testCancellationAndRegistrationDuringDelivery() {
        let state = ActivityState()
        var events = [String]()
        var second: WillChangeSubscription?
        var third: WillChangeSubscription?
        let first = state.observeWillChange {
            events.append("first")
            second?.cancel()
            if third == nil { third = state.observeWillChange { events.append("third") } }
        }
        second = state.observeWillChange { events.append("second") }
        state.roomRunning = true
        XCTAssertEqual(events, ["first"])
        state.roomRunning = false
        XCTAssertEqual(events, ["first", "first", "third"])
        first.cancel()
        first.cancel()
        state.liveActive = true
        XCTAssertEqual(events, ["first", "first", "third", "third"])
        third?.cancel()
    }

    func testDroppingTokenReleasesCallbackWithoutAnotherChange() {
        final class Counter { var count = 0 }
        let state = ActivityState()
        weak var released: Counter?
        do {
            let held = Counter()
            released = held
            let token = state.observeWillChange { held.count += 1 }
            state.projectBusy = true
            XCTAssertEqual(held.count, 1)
            withExtendedLifetime(token) {}
        }
        XCTAssertNil(released)
    }

    func testCancellationReleasesCapturedObjectEvenIfTheTokenIsKept() {
        final class Listener {}
        let state = ActivityState()
        weak var released: Listener?
        let token: WillChangeSubscription
        do {
            let listener = Listener()
            released = listener
            token = state.observeWillChange { withExtendedLifetime(listener) {} }
        }
        XCTAssertNotNil(released)
        token.cancel()
        XCTAssertNil(released)
        token.cancel()
    }

    func testLegacyCallbackPrecedesSubscriptionsAndMemberUpdates() {
        let state = ArchiveState(persistence: nil, runner: CatalogRunner())
        var events = [String]()
        // Keep the baseline case name. The former callback now registers first.
        let first = state.observeWillChange { events.append("first") }
        let subscription = state.observeWillChange { events.append("subscription") }
        defer { first.cancel(); subscription.cancel() }
        state.onMembersChange = { _ in events.append("members") }

        state.archive.members[0].name = "Updated"
        XCTAssertEqual(events, ["first", "subscription", "members"])
    }

    func testLegacyCallbackIsIndependentOfArchiveSubscriptionsAndMemberUpdates() {
        let state = ArchiveState(persistence: nil, runner: CatalogRunner())
        let initial = state.archive.members[0].name
        var count = 0, first = [String](), second = [String](), after = [String]()
        let observer = state.observeWillChange { count += 1 }
        state.onMembersChange = { after.append($0.members[0].name) }
        let one = state.observeWillChange { first.append(state.archive.members[0].name) }
        let two = state.observeWillChange { second.append(state.archive.members[0].name) }
        state.archive.members[0].name = "One"
        XCTAssertEqual(first, [initial])
        XCTAssertEqual(second, [initial])
        two.cancel()
        observer.cancel()
        state.archive.members[0].name = "Two"
        XCTAssertEqual(first, [initial, "One"])
        XCTAssertEqual(second, [initial])
        XCTAssertEqual(after, ["One", "Two"])
        XCTAssertEqual(count, 1)
        one.cancel()
    }
}
