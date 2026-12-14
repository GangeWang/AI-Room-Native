import Foundation
import XCTest
@testable import AIROOMCore
import AIROOMApplePDF

/// Copy into AIROOMCoreTests only for a live check. Uses a signed-in agy and a small amount of quota.
final class AntigravityResumeCheck: XCTestCase {
    func testRebuildAndResume() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-resume-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = CLIProcessRunner()
        runner.setDefaults(.claude, executor: .antigravity, model: "", effort: "")
        let settings = NativeSettings(workspacePath: dir.path)
        let missing = UUID().uuidString.lowercased()
        let token = "TEA-" + UUID().uuidString.prefix(8)
        let first = SessionPlan(resumeID: missing, fallbackPrompt:
            "No tools. The test word is \(token). Remember it and reply only with that word.")
        let rebuilt = try await runner.runDetailed(agent: .claude, prompt: "No tools. Reply only DELTA.",
            settings: settings, fallbackWorkspace: dir, options: CLIRunOptions(session: first), onUpdate: { _ in })
        XCTAssertFalse(rebuilt.resumed)
        let session = try XCTUnwrap(rebuilt.sessionID)
        XCTAssertNotEqual(session, missing)
        XCTAssertTrue(rebuilt.text.contains(token))
        let second = SessionPlan(resumeID: session, fallbackPrompt: "No tools. Reply only FALLBACK.")
        let resumed = try await runner.runDetailed(agent: .claude,
            prompt: "Without tools, repeat only the test word from my preceding message.",
            settings: settings, fallbackWorkspace: dir, options: CLIRunOptions(session: second), onUpdate: { _ in })
        XCTAssertTrue(resumed.resumed)
        XCTAssertEqual(resumed.sessionID, session)
        XCTAssertTrue(resumed.text.contains(token))
    }
}
