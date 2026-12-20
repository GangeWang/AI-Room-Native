import Foundation
import XCTest
@testable import AIROOMCore

final class Acceptance307ExecutorTests: XCTestCase {
    private func echo(_ exec: AIROOMCore.Executor, _ code: String) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("air-echo-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        let member = MemberID(rawValue: "fixture")
        runner.setDefaults(member, executor: exec, model: "", effort: "")
        let output = try await runner.run(agent: member,
            prompt: "Synthetic acceptance check. Use no tools. Reply with only \(code).",
            settings: NativeSettings(workspacePath: folder.path), fallbackWorkspace: folder, access: .readOnly) { _ in }
        let reply = output.trimmingCharacters(in: .whitespacesAndNewlines)
        print("ECHO executor=\(exec.rawValue) exact=\(reply == code) contains=\(reply.contains(code))")
        XCTAssertTrue(reply == code)
    }

    func testClaude() async throws { try await echo(.claude, "QUARTZ-3071") }
    func testCodex() async throws { try await echo(.codex, "MINT-3072") }
    func testDeepSeek() async throws { try await echo(.deepseek, "PEAR-3073") }
    func testGemini() async throws { try await echo(.antigravity, "CEDAR-3074") }
}
