import Foundation
import XCTest
@testable import AIROOMCore

/// Exercises the same Foundation bridges and Git actor boundary on each toolchain.
final class CorePortabilityTests: XCTestCase {
    private func json(_ source: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(source.utf8), options: [.fragmentsAllowed])
    }

    func testQuotaDistinguishesNumbersFromBothBooleanValues() throws {
        func quota(_ used: String, _ reset: String) throws -> [QuotaWindow] {
            QuotaProjection.codex(try json("""
            {"rateLimits":{"primary":{"usedPercent":\(used),"resetsAt":\(reset)}}}
            """))
        }
        for literal in ["true", "false"] {
            XCTAssertTrue(try quota(literal, "20").isEmpty)
            XCTAssertNil(try XCTUnwrap(quota("1", literal).first).resetsAt)
        }
        for literal in ["0", "1", "12.5"] {
            let window = try XCTUnwrap(quota(literal, "1").first)
            XCTAssertEqual(window.usedPercent, Double(literal))
            XCTAssertEqual(window.resetsAt, Date(timeIntervalSince1970: 1))
        }
        XCTAssertNil(JSONNumber.read(true))
        XCTAssertNil(JSONNumber.read(false))
        XCTAssertEqual(JSONNumber.read(Int8(1))?.intValue, 1)
    }

    func testReaderAcceptsNumericZeroAndOneButNotBooleansOrFractions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("ab".utf8).write(to: root.appendingPathComponent("test.txt"))
        let reader = try CommandWorktreeReader(root: root)
        for literal in ["true", "false", "0", "1", "-1", "0.5", "null", "\"0\""] {
            let result = reader.reply(to: ["tool": "read_worktree_file",
                                           "arguments": ["path": "test.txt", "offset": try json(literal)]])
            XCTAssertEqual(result["success"] as? Bool, ["0", "1"].contains(literal), literal)
        }
    }

    func testOwnerAndRoomNeverRunGitAtTheSameTime() async throws {
        let runner = ConcurrentGitProbe()
        let room = CommandWorktree(git: runner)
        let url = FileManager.default.temporaryDirectory
        let workspace = RoomWorkspace(work: url, gitDirectory: url)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    let result = try await room.head(of: workspace)
                    XCTAssertEqual(result, "fixture")
                }
                group.addTask {
                    let found = try await room.ownerRepository.hasCommits(url)
                    XCTAssertTrue(found)
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(runner.stats.peak, 1)
        XCTAssertEqual(runner.stats.calls, 24)
    }

    func testWorkspaceValidationCanEnterTheOwnerWithoutSuspending() async throws {
        let room = CommandWorktree(git: RejectingGit())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try await room.createWorkspace(RoomWorkspace(work: url, gitDirectory: url),
                                              from: url, branch: "fixture", workerExecutors: [])
            XCTFail("No repository was found")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .notRepositoryRoot(url.path))
        }
    }
}

private struct RejectingGit: GitRunning {
    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
        XCTAssertEqual(Array(arguments.suffix(2)), ["rev-parse", "--show-toplevel"])
        return GitResult(status: 1)
    }
}

private final class ConcurrentGitProbe: GitRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0, peak = 0, calls = 0

    var stats: (peak: Int, calls: Int) {
        lock.lock(); defer { lock.unlock() }
        return (peak, calls)
    }

    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
        lock.lock()
        active += 1
        calls += 1
        peak = max(peak, active)
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.005)
        lock.lock()
        active -= 1
        lock.unlock()
        return GitResult(status: 0, stdout: Data("fixture\n".utf8))
    }
}
