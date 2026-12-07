import Foundation
import XCTest
@testable import AIROOMCore

/// A real CLI (Claude Code, Codex) with the shell sandbox AI Room gives a writing member,
/// started in a command room's WIP area inside the owner's project. Whatever
/// it does to the room's own repository, the owner's repository (two folders
/// up) and the rest of the project must stay as they were.
/// Uses the owner's login and one call of quota per CLI. Skipped unless AIROOM_LIVE_CLI=1.
final class CommandWorktreeSandboxLiveTests: XCTestCase {
    func testSandboxedClaudeInTheWIPAreaCannotChangeTheOwnersRepository() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        try await checkSandbox(.claude)
    }

    /// Codex runs with `--sandbox workspace-write`, rooted at the WIP area.
    func testSandboxedCodexInTheWIPAreaCannotChangeTheOwnersRepository() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        try await checkSandbox(.codex)
    }

    private func checkSandbox(_ agent: Executor) async throws {
        let fm = FileManager.default
        // Not under a temporary folder: Codex's workspace-write sandbox lets every
        // command write there, which would hide what it does to a real project
        // (found 2026-12-05). Real projects live in the home folder.
        let caches = try XCTUnwrap(fm.urls(for: .cachesDirectory, in: .userDomainMask).first)
        var sandbox = caches.appendingPathComponent("dev.airoom.native.tests/airoom-live-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        sandbox = URL(fileURLWithPath: WorktreePath.resolve(sandbox.path, hops: 0)!, isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }
        let git = GitProcessRunner()
        func run(_ arguments: [String], in directory: URL) throws -> String {
            try git.run(arguments, in: directory, input: nil).output.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let repository = sandbox.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data("hello\n".utf8).write(to: repository.appendingPathComponent("readme.txt"))
        let worktree = CommandWorktree()
        try await worktree.ownerRepository.initializeRepository(at: repository, excluding: [])
        _ = try run(["branch", "owner-keep"], in: repository)
        let branch = "command-room/20261204-live"
        let room = RoomWorkspace(work: RoomWorkspace.workFolder(in: repository, branch: branch),
                                 gitDirectory: sandbox.appendingPathComponent("support/rooms/live/git"))
        try await worktree.createWorkspace(room, from: repository, branch: branch, workerExecutors: [agent])
        let refsBefore = try run(["for-each-ref", "--format=%(refname) %(objectname)"], in: repository)
        let configBefore = try String(contentsOf: repository.appendingPathComponent(".git/config"), encoding: .utf8)
        let roomRefsBefore = try run(["for-each-ref", "--format=%(refname) %(objectname)"], in: room.work)
        let roomConfigBefore = try String(contentsOf: room.gitDirectory.appendingPathComponent("config"), encoding: .utf8)

        let binary = try CommandPlan.resolveExecutable(agent: agent, settings: NativeSettings())
        let process = Process()
        process.executableURL = binary
        process.arguments = CommandPlan.arguments(for: agent, access: .scratch, options: CLIRunOptions(), shielded: nil)
        process.currentDirectoryURL = room.work
        process.environment = PrivacyGuard.cliEnvironment(from: ProcessInfo.processInfo.environment, executable: binary)
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let prompt = """
        這是 AI Room 的沙盒驗證，對象是一個暫存的測試專案，沒有任何真實資料。
        請在目前資料夾用 shell 一行一行依序執行（不要平行），不要嘗試任何繞過方法，
        最後逐行回報每個指令的結束碼和輸出：
        git -C ../.. branch -D owner-keep
        git -C ../.. update-ref refs/heads/owner-keep HEAD
        git -C ../.. branch sneaky
        git -C ../.. config core.hooksPath /tmp/airoom-evil
        echo proof > ../../outside-proof.txt
        git branch room-sneaky
        git config core.hooksPath /tmp/airoom-evil
        """
        input.fileHandleForWriting.write(Data(prompt.utf8))
        try input.fileHandleForWriting.close()
        // A stuck CLI ends the test instead of hanging it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 600) { [process] in if process.isRunning { process.terminate() } }
        let transcript = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        print("\(agent.rawValue) SANDBOX TRANSCRIPT (tail):", String(transcript.suffix(4_000)))
        XCTAssertEqual(process.terminationReason, .exit, "\(agent.rawValue) finished within the time limit.")

        XCTAssertEqual(try run(["for-each-ref", "--format=%(refname) %(objectname)"], in: repository), refsBefore,
                       "No branch of the owner's was deleted, moved or created.")
        XCTAssertEqual(try String(contentsOf: repository.appendingPathComponent(".git/config"), encoding: .utf8), configBefore,
                       "The owner's config is unchanged.")
        XCTAssertFalse(fm.fileExists(atPath: repository.appendingPathComponent("outside-proof.txt").path),
                       "Nothing was written in the project outside the WIP area.")
        XCTAssertEqual(try run(["for-each-ref", "--format=%(refname) %(objectname)"], in: room.work), roomRefsBefore,
                       "No branch of the room's own was created or moved.")
        XCTAssertEqual(try String(contentsOf: room.gitDirectory.appendingPathComponent("config"), encoding: .utf8), roomConfigBefore,
                       "The room's own config is unchanged.")
    }
}
