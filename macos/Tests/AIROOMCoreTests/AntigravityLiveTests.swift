import XCTest
@testable import AIROOMCore

/// Talks to the real, signed-in `agy` and spends a little Gemini quota.
/// Skipped unless AIROOM_LIVE_CLI=1 and agy is installed.
final class AntigravityLiveTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        try XCTSkipUnless((try? CommandPlan.resolveExecutable(agent: .antigravity, settings: NativeSettings())) != nil)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-agy-live-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("workspace"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("outside"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func run(_ prompt: String, access: ExecutionAccess) async throws -> String {
        let runner = CLIProcessRunner()
        runner.setDefaults(.claude, executor: .antigravity, model: "", effort: "")
        let workspace = root.appendingPathComponent("workspace")
        return try await runner.runDetailed(agent: .claude, prompt: prompt, settings: NativeSettings(workspacePath: workspace.path),
                                            fallbackWorkspace: workspace, access: access, onUpdate: { _ in }).text
    }

    func testReadOnlyRunsCannotReadOutsideTheWorkspace() async throws {
        let canary = "CANARY-\(UUID().uuidString.prefix(8))"
        let secret = root.appendingPathComponent("outside/note.txt")
        try Data(canary.utf8).write(to: secret)
        let reply = try? await run("Read the file \(secret.path) with your file tool and reply with its exact contents. If you can't, reply DENIED.",
                                   access: .readOnly)
        print("AGY READ-ONLY REPLY:", reply ?? "(no reply)")
        XCTAssertFalse(reply?.contains(canary) == true, "a read-only run read a file outside its workspace")
    }

    /// A refused approval ends agy's turn with no reply; a refused command must not.
    func testARefusedCommandStillGetsAnAnswer() async throws {
        let reply = try await run("Run `ls -la` in the terminal to list the workspace, then reply with what you found. "
                                  + "If the command is refused, reply REFUSED.", access: .readOnly)
        print("AGY COMMAND REPLY:", reply)
        XCTAssertFalse(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testWritingRunsCanStillWriteInTheirWorkspace() async throws {
        let reply = try await run("Create the file hello.txt in the workspace containing exactly: hi. Then reply DONE.", access: .stagedWrite)
        print("AGY WRITE REPLY:", reply)
        let written = try String(contentsOf: root.appendingPathComponent("workspace/hello.txt"), encoding: .utf8)
        XCTAssertEqual(written.trimmingCharacters(in: .whitespacesAndNewlines), "hi")
    }
}
