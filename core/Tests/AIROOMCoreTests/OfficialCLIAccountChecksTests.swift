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

    func testZCodeFormatStatusIsCachedUntilAnotherCheck() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".zcode/v2")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("credentials.json")
        try JSONSerialization.data(withJSONObject: ["zcodejwttoken": "enc:v2:os:fixture"]).write(to: file)
        let checks = OfficialCLIAccountChecks { agent, settings in
            OfficialCLIProbe.check(agent: agent, settings: settings, environment: [:], home: home.path)
        }
        let executable = home.appendingPathComponent("fixture-zcode")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let settings = NativeSettings(zcodePath: executable.path)
        checks.check(.zcode, settings: settings)
        await settle(checks, .zcode)
        let status = try XCTUnwrap(checks.statuses[.zcode])
        XCTAssertEqual(status, .unreadableSignIn)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(checks.statuses[.zcode], status)
        checks.check(.zcode, settings: settings)
        await settle(checks, .zcode)
        XCTAssertEqual(checks.statuses[.zcode], .notLoggedIn)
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
