// The companion executable and CommandToolServerTests are both macOS-only.
#if os(macOS)
import Foundation
import XCTest
@testable import AIROOMCore

/// A small goal in a real command room: a Claude Code commander dispatching
/// to a Claude Code worker and a Codex worker, through the real
/// `airoom-command`, CLIs, sandboxes and git. Uses the owner's Claude and
/// Codex logins and a few calls of quota. Skipped unless AIROOM_LIVE_CLI=1.
///
/// The project lives under ~/Library/Caches, not the temporary folder: Codex
/// workers refuse a project there (its sandbox may write the temporary folder).
@MainActor
final class CommandRoomLiveTests: XCTestCase {
    private let fm = FileManager.default

    private func git(_ arguments: [String], in directory: URL) throws -> String {
        let result = try GitProcessRunner().run(arguments, in: directory, input: nil)
        XCTAssertTrue(result.succeeded, "git \(arguments) failed: \(result.stderr)")
        return result.output
    }

    func testASmallGoalEndToEnd() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        XCTAssertTrue(fm.isExecutableFile(atPath: CommandToolServerTests.executable.path), "airoom-command was not built")
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.airoom.native.tests/room-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let repository = base.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: repository, withIntermediateDirectories: true)
        defer { try? fm.trashItem(at: base, resultingItemURL: nil) }
        try Data("# Notes\n\nThe command room keeps work on its own branch.\n".utf8)
            .write(to: repository.appendingPathComponent("notes.md"))
        try Data("PASSWORD=crimson-otter\n".utf8).write(to: repository.appendingPathComponent(".env"))
        try await CommandWorktree().ownerRepository.initializeRepository(at: repository, excluding: [".env"])
        let ownerHead = try git(["rev-parse", "HEAD"], in: repository)
        let ownerBranches = try git(["branch", "--list"], in: repository)

        let names = [MemberID.claude.rawValue: "Clara", MemberID.codex.rawValue: "Cody"]
        let services = CommandRoomServices(
            runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()), dataFolder: base.appendingPathComponent("support", isDirectory: true),
            socketFolder: base, toolExecutable: { CommandToolServerTests.executable },
            settings: { NativeSettings(language: .english) },
            executor: { $0 == .codex ? .codex : .claude },
            memberName: { names[$0.rawValue] ?? $0.rawValue })
        let goal = """
        Two small changes, one per member. Dispatch both, then wait for them.
        1. Clara: append the line "Reviewed by the command room." to the end of notes.md.
        2. Cody: create summary.md containing exactly one sentence that describes notes.md.
        When both tasks are done and each file is committed, call report with done=true.
        """
        let room = CommandRoom(title: "Live notes", goal: goal, folder: repository.path, commander: .claude,
                               members: [.claude, .codex], budget: CommandBudget(limit: 15))
        let engine = CommandRoomEngine(room: room, services: services)
        var printed = 0
        engine.onChange = { room in
            while printed < room.entries.count {
                let entry = room.entries[printed]
                print("[live room] \(entry.kind.rawValue): \(entry.body.prefix(300))")
                printed += 1
            }
        }
        try await engine.start()
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            if engine.room.entries.contains(where: { $0.kind == .system && $0.body.contains("goal reached") }) { break }
            if engine.room.status != .running { break }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        let finished = engine.room
        engine.stopAll()

        XCTAssertTrue(finished.entries.contains { $0.kind == .system && $0.body.contains("goal reached") }, "the commander reported done")
        let done = finished.tasks.filter { $0.status == .done }
        XCTAssertGreaterThanOrEqual(done.count, 2, finished.tasks.map { "\($0.member.rawValue) \($0.status)" }.joined(separator: ", "))
        XCTAssertTrue(finished.tasks.allSatisfy { $0.unclaimedChanges.isEmpty }, "no member changed a file it did not claim")
        XCTAssertTrue(Set(done.map(\.member)).isSuperset(of: [.claude, .codex]), "both members did their part")
        XCTAssertTrue(finished.tasks.contains { $0.member == .codex && !$0.commits.isEmpty }, "Codex committed through its own tools")
        XCTAssertTrue(finished.tasks.contains { $0.member == .claude && !$0.commits.isEmpty }, "Claude committed through its own tools")
        XCTAssertLessThanOrEqual(finished.budget.used, 15)

        let workspace = try XCTUnwrap(engine.workspace)
        let scoped = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
        XCTAssertEqual(try git(scoped + ["rev-parse", "HEAD"], in: workspace.work).trimmingCharacters(in: .whitespacesAndNewlines),
                       finished.head)
        let files = try git(scoped + ["diff", "--name-only", ownerHead.trimmingCharacters(in: .whitespacesAndNewlines), "HEAD"], in: workspace.work)
        XCTAssertEqual(Set(files.split(separator: "\n").map(String.init)), ["notes.md", "summary.md"])
        let log = try git(scoped + ["log", "--format=%B%x00"], in: workspace.work)
        XCTAssertTrue(log.contains("AIROOM-Member: Clara") && log.contains("AIROOM-Member: Cody"), log)
        let notes = try String(contentsOf: workspace.work.appendingPathComponent("notes.md"), encoding: .utf8)
        XCTAssertTrue(notes.contains("Reviewed by the command room."), notes)
        XCTAssertFalse(fm.fileExists(atPath: workspace.work.appendingPathComponent(".env").path), "the withheld secret never reached the room")
        XCTAssertFalse(log.contains("crimson-otter"))

        // The owner's own repository is exactly as it was.
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: repository), ownerHead)
        XCTAssertEqual(try git(["branch", "--list"], in: repository), ownerBranches)
        XCTAssertEqual(try git(["status", "--porcelain"], in: repository), "")
    }
}
#endif
