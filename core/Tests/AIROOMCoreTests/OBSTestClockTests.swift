import XCTest
@testable import AIROOMCore

@MainActor
final class OBSTestClockTests: XCTestCase {
    func testProductionClockAdvancesWithItsOwnSleep() async throws {
        let clock = OBSClock.continuous
        let start = clock.now()
        try await clock.sleep(.milliseconds(20))
        XCTAssertGreaterThanOrEqual(start.duration(to: clock.now()), .milliseconds(20))
    }

    // Confirm each registration before starting the next task. Task creation
    // order by itself does not establish which one reaches the clock first.
    private func register(_ duration: Duration, on time: OBSTestClock) async throws -> Task<Void, Error> {
        let count = time.pending.count
        let task = Task { try await time.clock.sleep(duration) }
        try await time.until("registered sleep \(count + 1)") { time.pending.count == count + 1 }
        return task
    }

    func testOneStepResumesInDeadlineOrderBreakingTiesByRegistration() async throws {
        let time = OBSTestClock()
        defer { time.finish() }
        let later = try await register(.seconds(3), on: time)
        let first = try await register(.seconds(2), on: time)
        let second = try await register(.seconds(2), on: time)
        let future = try await register(.seconds(4), on: time)
        XCTAssertEqual(time.advance(by: .seconds(1)), [])
        let third = try await register(.seconds(1), on: time)

        // Three at t=2 (including one that started later), then one at t=3.
        XCTAssertEqual(time.advance(by: .seconds(2)), [2, 3, 5, 1])
        XCTAssertEqual(time.pending, [.seconds(1)])
        XCTAssertEqual(time.advance(by: .seconds(1)), [4])
        XCTAssertEqual(time.advance(by: .zero), [])
        time.finish()
        for task in [first, second, third, later, future] { try await task.value }
    }

    func testCancellingTheMiddleSleeperKeepsTheOtherTiesInOrder() async throws {
        let time = OBSTestClock()
        defer { time.finish() }
        let first = try await register(.seconds(1), on: time)
        let middle = try await register(.seconds(1), on: time)
        let last = try await register(.seconds(1), on: time)
        middle.cancel()
        try await time.until("middle sleep removed") { time.pending.count == 2 }
        XCTAssertEqual(time.advance(by: .seconds(1)), [1, 3])
        XCTAssertTrue(time.pending.isEmpty)
        time.finish()
        try await first.value
        try await last.value
        do {
            try await middle.value
            XCTFail("The cancelled sleep succeeded")
        } catch is CancellationError {}
    }
}
