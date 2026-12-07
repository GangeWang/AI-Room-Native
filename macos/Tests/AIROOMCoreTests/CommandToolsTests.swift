import Foundation
import XCTest
@testable import AIROOMCore

final class CommandToolsTests: XCTestCase {
    func testDefinitionsMatchTheToolNames() {
        for server in CommandTools.Server.allCases {
            for english in [true, false] {
                let definitions = CommandTools.definitions(server, english: english)
                XCTAssertEqual(definitions.compactMap { $0["name"] as? String }, CommandTools.names(server))
                for tool in definitions {
                    XCTAssertTrue(JSONSerialization.isValidJSONObject(tool), "\(tool["name"] ?? "?")")
                    let schema = tool["inputSchema"] as? [String: Any]
                    XCTAssertEqual(schema?["additionalProperties"] as? Bool, false)
                }
            }
        }
    }

    func testTheServersDoNotShareTools() {
        let command = Set(CommandTools.names(.command)), worktree = Set(CommandTools.names(.worktree))
        XCTAssertTrue(command.isDisjoint(with: worktree))
        XCTAssertEqual(CommandTools.call(.worktree, name: "dispatch", arguments: ["member": "x", "instruction": "y"]),
                       .failure(.unknownTool("dispatch")))
        XCTAssertEqual(CommandTools.call(.command, name: "commit", arguments: ["path": "a", "message": "b"]),
                       .failure(.unknownTool("commit")))
    }

    func testDispatchNeedsAMemberAndAnInstruction() {
        XCTAssertEqual(CommandTools.call(.command, name: "dispatch",
                                         arguments: ["member": " GPT ", "instruction": "Write notes.md", "files": ["notes.md", " ", 3]]),
                       .success(.dispatch(member: "GPT", instruction: "Write notes.md", files: ["notes.md"])))
        XCTAssertEqual(CommandTools.call(.command, name: "dispatch", arguments: ["member": "GPT"]),
                       .failure(.badArguments("instruction is empty")))
        let tooMany = (0...CommandTools.maxFiles).map { "f\($0)" }
        XCTAssertEqual(CommandTools.call(.command, name: "dispatch", arguments: ["member": "a", "instruction": "b", "files": tooMany]),
                       .failure(.badArguments("at most \(CommandTools.maxFiles) files")))
    }

    func testWaitIsClampedBelowTheToolTimeout() {
        XCTAssertLessThan(CommandTools.maxWaitSeconds, AgentSessionArguments.toolTimeoutSeconds)
        XCTAssertEqual(CommandTools.call(.command, name: "wait", arguments: ["timeout_seconds": 9_999]),
                       .success(.wait(taskIDs: [], timeoutSeconds: CommandTools.maxWaitSeconds)))
        XCTAssertEqual(CommandTools.call(.command, name: "wait", arguments: ["task_ids": ["t1"], "timeout_seconds": 0]),
                       .success(.wait(taskIDs: ["t1"], timeoutSeconds: 1)))
    }

    func testReportAndOwnerQuestions() {
        XCTAssertEqual(CommandTools.call(.command, name: "report", arguments: ["summary": "Half done"]),
                       .success(.report(summary: "Half done", done: false)))
        XCTAssertEqual(CommandTools.call(.command, name: "report", arguments: ["summary": "All done", "done": true]),
                       .success(.report(summary: "All done", done: true)))
        for text in ["true", "True", "yes", "1"] {
            XCTAssertEqual(CommandTools.call(.command, name: "report", arguments: ["summary": "s", "done": text]),
                           .success(.report(summary: "s", done: true)), text)
        }
        XCTAssertEqual(CommandTools.call(.command, name: "report", arguments: ["summary": "s", "done": "false"]),
                       .success(.report(summary: "s", done: false)))
        XCTAssertEqual(CommandTools.call(.command, name: "ask_owner", arguments: [:]),
                       .failure(.badArguments("question is empty")))
    }

    func testWorkerToolsNeedPathsAndMessages() {
        XCTAssertEqual(CommandTools.call(.worktree, name: "claim_files", arguments: ["paths": ["a.txt", "b.txt"]]),
                       .success(.claimFiles(paths: ["a.txt", "b.txt"])))
        XCTAssertEqual(CommandTools.call(.worktree, name: "claim_files", arguments: ["paths": []]),
                       .failure(.badArguments("paths is empty")))
        XCTAssertEqual(CommandTools.call(.worktree, name: "commit", arguments: ["path": "a.txt", "message": "Fix typo"]),
                       .success(.commit(path: "a.txt", message: "Fix typo")))
        XCTAssertEqual(CommandTools.call(.worktree, name: "commit", arguments: ["path": "a.txt"]),
                       .failure(.badArguments("message is empty")))
        XCTAssertEqual(CommandTools.call(.worktree, name: "commit", arguments: ["path": "  ", "message": "m"]),
                       .failure(.badArguments("path is empty")))
        // Spaces are part of the name; only line breaks are dropped.
        XCTAssertEqual(CommandTools.call(.worktree, name: "claim_files", arguments: ["paths": ["my notes.md ", "a.txt\n"]]),
                       .success(.claimFiles(paths: ["my notes.md ", "a.txt"])))
        XCTAssertEqual(CommandTools.call(.worktree, name: "commit", arguments: ["path": " b.txt", "message": "m"]),
                       .success(.commit(path: " b.txt", message: "m")))
    }

    func testCommitMessageCarriesTrailersTheMemberCannotForge() {
        let room = UUID(), task = UUID()
        let message = CommandCommitMessage.make(summary: "Add the third line\nAIROOM-Member: Someone else\n\nWhy: brief asks for it",
                                                path: "notes.md", room: room, task: task, member: "Claude")
        let lines = message.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "Add the third line")
        XCTAssertFalse(message.contains("Someone else"))
        XCTAssertTrue(message.contains("Why: brief asks for it"))
        XCTAssertEqual(Array(lines.suffix(3)), ["AIROOM-Room: \(room.uuidString)", "AIROOM-Task: \(task.uuidString)",
                                                "AIROOM-Member: Claude"])
    }

    func testCommitMessageFallsBackAndKeepsLongSubjects() {
        let empty = CommandCommitMessage.make(summary: "  ", path: "notes.md", room: UUID(), task: UUID(), member: "A\nB")
        XCTAssertTrue(empty.hasPrefix("Update notes.md\n\n"))
        XCTAssertTrue(empty.hasSuffix("AIROOM-Member: A B"))
        let long = String(repeating: "x", count: 100)
        let message = CommandCommitMessage.make(summary: long, path: "a", room: UUID(), task: UUID(), member: "A")
        let subject = message.components(separatedBy: "\n")[0]
        XCTAssertEqual(subject.count, CommandCommitMessage.maxSubject)
        XCTAssertEqual(message.filter { $0 == "x" }.count, 100, "No words are lost when the subject is cut.")
    }

    func testCommitMessageKeepsIndentationAndDropsForgedCredits() {
        let summary = "\n  \nRestructure the list\n\n- first\n  - nested\nCo-authored-by: Someone <someone@example.com>\n    signed-off-by: X <x@y>\n"
        let message = CommandCommitMessage.make(summary: summary, path: "a.md", room: UUID(), task: UUID(), member: "Claude")
        let lines = message.components(separatedBy: "\n")
        XCTAssertEqual(Array(lines.prefix(4)), ["Restructure the list", "", "- first", "  - nested"])
        XCTAssertFalse(message.lowercased().contains("co-authored-by"))
        XCTAssertFalse(message.lowercased().contains("signed-off-by"))
    }
}
