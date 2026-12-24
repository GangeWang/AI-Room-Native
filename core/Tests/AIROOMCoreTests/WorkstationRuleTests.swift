import XCTest
@testable import AIROOMCore

final class WorkstationRuleTests: XCTestCase {
    @MainActor func testOrderedStopChecksCurrentFlagsAndAlwaysFlushesCommands() {
        final class Work: StoppableWork {
            var isRunning = true
            let action: () -> Void
            init(_ action: @escaping () -> Void) { self.action = action }
            func stop() { action() }
        }
        var calls = [Int]()
        let list = (0..<6).map { index in Work { calls.append(index) } }
        list[2].isRunning = false
        Workstation.stopAll(desk: list[0], lounge: list[1], roundtable: list[2], legacy: list[3],
                            project: list[4], live: list[5], finishCommands: { calls.append(6) })
        XCTAssertEqual(calls, [0, 1, 3, 4, 5, 6])
        list.forEach { $0.isRunning = false }
        calls = []
        Workstation.stopAll(desk: list[0], lounge: list[1], roundtable: list[2], legacy: list[3],
                            project: list[4], live: list[5], finishCommands: { calls.append(6) })
        XCTAssertEqual(calls, [6])
    }

    func testEveryRestoreGateIndependentlyBlocks() {
        for index in 0...5 {
            XCTAssertEqual(Workstation.canRestore(loaded: index != 1, hasStore: index != 2,
                running: index == 3, obsShowInProgress: index == 4, proposingMemory: index == 5), index == 0)
        }
    }

    func testRulingDisputesDoNotCountAsIgnoredOrBecomeDismissed() {
        let id = UUID()
        let pending = AttentionItem(id: "flow-dispute-\(id)", reason: .reviewDisputed(project: "lead", task: "t"), target: .project(id))
        let ignored = AttentionItem(id: "other", reason: .question(member: "other", room: "r", text: ""), target: .settings)
        let attention = Workstation.Attention(items: [pending, ignored], dismissed: [ignored.id: ignored.fingerprint],
                                             ruling: [id: .claude])
        XCTAssertTrue(attention.visible.isEmpty)
        XCTAssertEqual(attention.ignoredCount, 1)
        XCTAssertNil(attention.dismissing(pending)[pending.id])
    }
}
