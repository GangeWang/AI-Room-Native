#if os(Windows)
import AIROOMCore
import AIROOMGit
import AIROOMIdentity
@testable import AIROOMHostKit
import Foundation
import XCTest

/// No Git executable, remote, or account. The host still owns the real
/// temporary archive, command-room engine, review and submission paths.
@MainActor
final class WindowsDeliverySaveTests: XCTestCase {
    private final class Recorder: GitRunning, PullRequestOpening, @unchecked Sendable {
        let room = UUID()
        let head = String(repeating: "c", count: 40)
        let isAvailable = true
        private let lock = NSLock()
        private var requests: [[String]] = []
        private var archive: URL?
        private var stoppedCopy: Data?
        private var opened = 0

        var calls: [[String]] { lock.withLock { requests } }
        var pullRequests: Int { lock.withLock { opened } }
        var beforeFirstGitCall: Data? { lock.withLock { stoppedCopy } }

        func afterReview(observe file: URL) {
            lock.withLock {
                archive = file
                requests = []
                stoppedCopy = nil
            }
        }

        func open(branch: String, title: String, body: String, repository: String?, in directory: URL) throws -> String {
            lock.withLock { opened += 1 }
            return "https://example.invalid/pull/1"
        }

        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            lock.withLock {
                if requests.isEmpty, let archive { stoppedCopy = try? Data(contentsOf: archive) }
                requests.append(arguments)
            }
            func reply(_ text: String = "", status: Int32 = 0) -> GitResult {
                GitResult(status: status, stdout: Data(text.utf8), stderr: "")
            }
            if arguments.contains("log") {
                return reply("\(head)\u{1f}Fixture\u{1f}Fixture\n\nAIROOM-Room: \(room.uuidString)\n\u{1e}\n")
            }
            if arguments.contains("remote") { return reply("git@github.com:sample/fake-repository.git\n") }
            if arguments.contains("status") { return reply("?? owner-note.txt\0") } // Keep the work area.
            if arguments.contains("show-ref") { return reply(status: 1) }
            if arguments.contains("rev-parse") {
                return arguments.contains("--verify") ? reply(status: 1) : reply(head + "\n")
            }
            return reply()
        }
    }

    private func pending(_ b: CommandBench, _ recorder: Recorder, push: Bool) async throws -> [String: Any] {
        var room = CommandRoom(id: recorder.room, title: "Fixture", goal: "Keep an owner note", folder: b.project.path,
                               branch: "command-room/check", commander: .claude, members: [.claude, .codex],
                               budget: CommandBudget(limit: 30), status: .running)
        room.head = recorder.head
        let workspace = try XCTUnwrap(RoomWorkspace(room: room, dataFolder: b.data.appendingPathComponent("command-rooms")))
        try FileManager.default.createDirectory(at: workspace.gitDirectory, withIntermediateDirectories: true)
        try b.write("gitdir: \(workspace.gitDirectory.path)\n", ".git", in: workspace.work)
        b.host.state.archive.commandRooms.rooms = [room]
        try b.host.state.saveArchive()
        try await b.open(room.id)
        try await b.call("commandRooms.review", ["room": room.id.uuidString])
        try await b.wait("approved fixture") { b.object("review")["plan"] is [String: Any] }
        let review = b.object("review")
        let plan = try XCTUnwrap(review["plan"] as? [String: Any])
        XCTAssertEqual(plan["canOpenPullRequest"] as? Bool, true)
        recorder.afterReview(observe: b.data.appendingPathComponent("state.aesgcm"))
        return ["room": room.id.uuidString, "number": try XCTUnwrap(review["number"] as? Int),
                "push": push, "openPullRequest": push, "title": "Fixture", "body": "Fixture"]
    }

    private func bench(_ recorder: Recorder) async throws -> CommandBench {
        let delivery = CommandRoomDelivery(worktree: CommandWorktree(git: recorder), git: recorder, pullRequests: recorder)
        return try await CommandBench(delivery: delivery)
    }

    func testFirstSaveFailureAfterDrainBlocksLocalDeliveryAndRemoteRequestsUntilExplicitRetry() async throws {
        for push in [false, true] {
            let recorder = Recorder()
            let b = try await bench(recorder)
            defer { b.close() }
            let answer = try await pending(b, recorder, push: push)
            let state = b.data.appendingPathComponent("state.aesgcm")
            let held = b.root.appendingPathComponent("held-state")
            let fm = FileManager.default
            try fm.moveItem(at: state, to: held)
            try fm.createDirectory(at: state, withIntermediateDirectories: false)
            XCTAssertTrue(b.host.storage.canPersist)
            XCTAssertFalse(b.host.state.lastSaveFailed)
            try await b.refused("deliver", answer, code: "shownInRoom")
            XCTAssertTrue(b.host.state.lastSaveFailed)
            XCTAssertEqual(b.host.commands.room(recorder.room)?.status, .paused)
            XCTAssertNil(b.host.commands.room(recorder.room)?.delivery)
            XCTAssertEqual(recorder.calls.count, 0)
            XCTAssertEqual(recorder.pullRequests, 0)
            guard case .saveFailed? = b.host.commands.lastError?.kind else {
                XCTFail("Expected an explicit checkpoint refusal")
                continue
            }
            guard recorder.calls.isEmpty else { continue }

            try await b.wait("review remains retryable") { b.object("review")["problem"] is String }
            XCTAssertEqual(b.object("review")["number"] as? Int, answer["number"] as? Int)
            try fm.moveItem(at: state, to: b.root.appendingPathComponent("obstacle"))
            try fm.moveItem(at: held, to: state)
            // A previous failure must not permanently disable a valid checkpoint.
            let result = try await b.call("commandRooms.deliver", answer)
            XCTAssertEqual(result["isDelivered"] as? Bool, true)
            XCTAssertFalse(b.host.state.lastSaveFailed)
            XCTAssertEqual(recorder.calls.filter { $0.contains("fetch") }.count, 1)
            XCTAssertEqual(recorder.calls.filter { $0.contains("push") }.count, push ? 1 : 0)
            XCTAssertEqual(recorder.pullRequests, push ? 1 : 0)
            let saved = try XCTUnwrap(b.host.state.persistence).load()
            XCTAssertEqual(saved.commandRooms.rooms.first?.status, .finished)
            XCTAssertEqual(saved.commandRooms.rooms.first?.delivery?.pushed, push)
        }
    }

    func testEnteringMemoryOnlyAfterReviewRefusesBeforeStoppingTheRoom() async throws {
        let recorder = Recorder()
        let b = try await bench(recorder)
        defer { b.close() }
        let answer = try await pending(b, recorder, push: true)
        b.host.state.storageAvailable = false
        b.host.state.memoryOnly = true
        try await b.refused("deliver", answer, code: "notSaving")
        XCTAssertEqual(b.host.commands.room(recorder.room)?.status, .running)
        XCTAssertTrue(recorder.calls.isEmpty)
        XCTAssertEqual(recorder.pullRequests, 0)
    }

    func testStoppedRoomIsAlreadyOnDiskAtFirstDeliveryGitCall() async throws {
        let recorder = Recorder()
        let b = try await bench(recorder)
        defer { b.close() }
        let answer = try await pending(b, recorder, push: false)
        let result = try await b.call("commandRooms.deliver", answer)
        XCTAssertEqual(result["isDelivered"] as? Bool, true)
        let snapshot = try XCTUnwrap(recorder.beforeFirstGitCall)
        let folder = b.root.appendingPathComponent("checkpoint")
        let store = try HostBench.store(folder)
        try snapshot.write(to: folder.appendingPathComponent("state.aesgcm"))
        let before = try XCTUnwrap(store.load().commandRooms.rooms.first)
        XCTAssertEqual(before.status, .paused)
        XCTAssertNil(before.delivery)
        XCTAssertEqual(recorder.calls.filter { $0.contains("fetch") }.count, 1)
        XCTAssertEqual(recorder.pullRequests, 0)
    }
}
#endif
