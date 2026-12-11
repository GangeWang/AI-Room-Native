import Foundation
import XCTest
@testable import AIROOMCore

/// A probe that counts its calls and answers once the test lets it.
private final class HeldProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [Executor] = []
    private let release = DispatchSemaphore(value: 0)
    var answer: OfficialCLIStatus = .authenticated

    var asked: [Executor] { lock.withLock { calls } }
    func letOneFinish() { release.signal() }
    func run(_ agent: Executor, _ settings: NativeSettings) -> OfficialCLIStatus {
        lock.withLock { calls.append(agent) }
        release.wait()
        return answer
    }
}

@MainActor
final class OfficialCLIAccountChecksTests: XCTestCase {
    private func settle(_ checks: OfficialCLIAccountChecks, _ agent: Executor) async {
        for _ in 0..<2_000 where checks.statuses[agent] == .checking { try? await Task.sleep(nanoseconds: 1_000_000) }
    }

    func testACheckShowsCheckingThenTheResultAndIsNotStartedTwice() async {
        let probe = HeldProbe()
        probe.answer = .notLoggedIn
        let checks = OfficialCLIAccountChecks(probe: { probe.run($0, $1) })
        var changes = 0
        checks.onChange = { changes += 1 }
        checks.check(.codex, settings: NativeSettings())
        checks.check(.codex, settings: NativeSettings())
        XCTAssertEqual(checks.statuses[.codex], .checking)
        probe.letOneFinish()
        await settle(checks, .codex)
        XCTAssertEqual(checks.statuses[.codex], .notLoggedIn)
        XCTAssertEqual(probe.asked, [.codex], "a second press while checking does nothing")
        XCTAssertEqual(changes, 2, "checking, then the result")
    }

    func testEachCLIIsCheckedOnItsOwn() async {
        let probe = HeldProbe()
        let checks = OfficialCLIAccountChecks(probe: { probe.run($0, $1) })
        checks.check(.claude, settings: NativeSettings())
        checks.check(.codex, settings: NativeSettings())
        probe.letOneFinish()
        probe.letOneFinish()
        await settle(checks, .claude)
        await settle(checks, .codex)
        XCTAssertEqual(checks.statuses, [.claude: .authenticated, .codex: .authenticated])
        // Once finished, the same CLI can be checked again.
        checks.check(.claude, settings: NativeSettings())
        probe.letOneFinish()
        await settle(checks, .claude)
        XCTAssertEqual(probe.asked.filter { $0 == .claude }.count, 2)
    }
}
