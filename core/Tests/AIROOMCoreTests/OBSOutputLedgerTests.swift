import XCTest
@testable import AIROOMCore

/// Which outputs are this show's to stop, without a connection or a clock.
final class OBSOutputLedgerTests: XCTestCase {
    private let life = UUID()
    private func event(_ state: OBSOutputEvent.State, _ lifecycle: UUID?) -> OBSOutputEvent {
        OBSOutputEvent(output: .record, state: state, lifecycle: lifecycle)
    }

    func testAnOutputMayBeStoppedOnlyOnceItRunsAndTheStartWasAccepted() {
        for replyFirst in [true, false] {
            var ledger = OBSOutputLedger()
            let attempt = ledger.request(.record)
            XCTAssertTrue(ledger.isCurrent(attempt, for: .record))
            XCTAssertFalse(ledger.isCurrent(attempt, for: .stream))
            XCTAssertTrue(ledger.awaitsReply(.record))
            XCTAssertEqual(ledger.record(event(.starting, life), stopRequested: false), .changed)
            if replyFirst { ledger.accept(.record) }
            XCTAssertEqual(ledger.record(event(.started, life), stopRequested: false), replyFirst ? .running : .changed)
            if !replyFirst {
                XCTAssertFalse(ledger.canStop(.record, retrying: true), "the reply is still missing")
                ledger.accept(.record)
                XCTAssertTrue(ledger.activateAfterReply(.record))
            }
            XCTAssertTrue(ledger.canStop(.record, retrying: false))
            XCTAssertEqual(ledger.active, [.record])
            ledger.requestStop(.record)
            XCTAssertFalse(ledger.canStop(.record, retrying: true), "one Stop at a time")
            ledger.failStop(.record)
            XCTAssertTrue(ledger.hasRetryable)
            XCTAssertFalse(ledger.canStop(.record, retrying: false))
            XCTAssertTrue(ledger.canStop(.record, retrying: true))
            XCTAssertEqual(ledger.record(event(.stopped, life), stopRequested: true), .changed)
            XCTAssertTrue(ledger.isEmpty)
            XCTAssertEqual(ledger.confirmedStops, [.record])
        }
    }

    func testAnOutputThatIsNotSurelyOursNeedsTheOwner() {
        var other = OBSOutputLedger()
        XCTAssertEqual(other.record(event(.started, life), stopRequested: false), .ignored, "never asked for")
        _ = other.request(.record)
        _ = other.record(event(.starting, life), stopRequested: false)
        other.accept(.record)
        XCTAssertEqual(other.record(event(.started, UUID()), stopRequested: false), .changed)
        var manual = OBSOutputLedger()
        _ = manual.request(.record)
        XCTAssertEqual(manual.record(event(.started, life), stopRequested: false), .changed)
        var lost = OBSOutputLedger()
        _ = lost.request(.record)
        lost.loseConnection()
        for var ledger in [other, manual, lost] {
            XCTAssertEqual(ledger.open, [.record])
            XCTAssertFalse(ledger.canStop(.record, retrying: true))
            XCTAssertEqual(ledger.record(event(.stopped, life), stopRequested: true), .ignored)
            XCTAssertTrue(ledger.confirmedStops.isEmpty)
        }
    }
}
