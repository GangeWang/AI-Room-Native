import Foundation
import XCTest
@testable import AIROOMCore

final class CommandWorkerRunTests: XCTestCase {
    private let launch = MCPServerLaunch(command: "/Applications/AI Room.app/Contents/MacOS/airoom-command",
                                         arguments: ["--server", "worktree", "--socket", "/s/a.sock"],
                                         environment: [CommandHub.secretVariable: "s3cr3t-value"])

    private func settings(in arguments: [String]) throws -> [String: Any] {
        let index = try XCTUnwrap(arguments.firstIndex(of: "--settings"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
    }

    func testInPlaceWritesWithoutACopy() {
        XCTAssertTrue(ExecutionAccess.inPlace.writes)
        XCTAssertTrue(ExecutionAccess.inPlace.editsInPlace)
        XCTAssertTrue(ExecutionAccess.stagedWrite.editsInPlace)
        XCTAssertFalse(ExecutionAccess.scratch.editsInPlace)
        XCTAssertFalse(ExecutionAccess.readFiles.editsInPlace)
    }

    func testAClaudeWorkerGetsASandboxedShellItsToolsAndNothingOfTheOwners() throws {
        let worker = CommandWorkerRun(tools: launch, shielded: ["/Users/me/project/.git", "/Users/me/project/secret.env"])
        let arguments = CommandPlan.arguments(for: .claude, access: .inPlace, options: CLIRunOptions(worker: worker), rules: .posix)
        let tools = try XCTUnwrap(arguments.firstIndex(of: "--tools"))
        XCTAssertEqual(arguments[tools + 1], "Bash,Read,Edit,Write,Glob,Grep")
        XCTAssertTrue(arguments.contains("--strict-mcp-config"))
        let allowed = try XCTUnwrap(arguments.firstIndex(of: "--allowedTools"))
        XCTAssertEqual(arguments[allowed + 1], "mcp__worktree")
        let config = try XCTUnwrap(arguments.firstIndex(of: "--mcp-config"))
        XCTAssertFalse(arguments[config + 1].contains("s3cr3t-value"), "the secret travels in the environment")
        XCTAssertTrue(arguments[config + 1].contains("${\(CommandHub.secretVariable)}"))
        XCTAssertFalse(arguments.joined(separator: " ").contains("s3cr3t-value"))
        let settings = try settings(in: arguments)
        let sandbox = try XCTUnwrap(settings["sandbox"] as? [String: Any])
        XCTAssertEqual(sandbox["enabled"] as? Bool, true)
        XCTAssertEqual(sandbox["allowUnsandboxedCommands"] as? Bool, false)
        let deny = try XCTUnwrap((settings["permissions"] as? [String: Any])?["deny"] as? [String])
        XCTAssertEqual(deny, ["Read(//Users/me/project/.git)", "Read(//Users/me/project/.git/**)",
                              "Read(//Users/me/project/secret.env)", "Read(//Users/me/project/secret.env/**)"])
        XCTAssertEqual(worker.environment, [CommandHub.secretVariable: "s3cr3t-value"])
    }

    func testAShieldedPathTheSandboxCannotHideMeansNoShell() throws {
        let worker = CommandWorkerRun(tools: nil, shielded: ["/Users/me/project/odd[1]"])
        let arguments = CommandPlan.arguments(for: .claude, access: .inPlace, options: CLIRunOptions(worker: worker), rules: .posix)
        let tools = try XCTUnwrap(arguments.firstIndex(of: "--tools"))
        XCTAssertEqual(arguments[tools + 1], "Read,Edit,Write,Glob,Grep")
        XCTAssertFalse(arguments.contains("--strict-mcp-config"), "no tool server, no MCP config")
    }

    /// Claude Code has no command sandbox on Windows, and its rules name `C:\x` as `//c/x`.
    func testOnWindowsClaudeGetsNoShellAndTheFolderIsStillShielded() throws {
        let worker = CommandWorkerRun(tools: launch, shielded: ["C:/Users/me/project/.git", "D:\\Work [1]\\secret.env"])
        for (access, shielded) in [(ExecutionAccess.inPlace, nil), (.scratch, "C:/Users/me/original")] {
            let arguments = CommandPlan.arguments(for: .claude, access: access, options: CLIRunOptions(worker: worker),
                                                  shielded: shielded, rules: .windows)
            let tools = try XCTUnwrap(arguments.firstIndex(of: "--tools"))
            XCTAssertEqual(arguments[tools + 1], "Read,Edit,Write,Glob,Grep")
            let settings = try settings(in: arguments)
            XCTAssertNil(settings["sandbox"], "Asking for a sandbox that is not there would let commands run without one.")
            let deny = try XCTUnwrap((settings["permissions"] as? [String: Any])?["deny"] as? [String])
            XCTAssertEqual(deny, access == .inPlace
                ? ["Read(//c/Users/me/project/.git)", "Read(//c/Users/me/project/.git/**)",
                   "Read(//d/Work ?1?/secret.env)", "Read(//d/Work ?1?/secret.env/**)"]
                : ["Read(//c/Users/me/original)", "Read(//c/Users/me/original/**)"])
        }
    }

    func testAFolderNoRuleCanNameStopsTheRun() {
        func refused(_ path: String, _ access: ExecutionAccess = .scratch) -> String? {
            CommandPlan.unshieldablePath(for: .claude, access: access, options: CLIRunOptions(), shielded: path, rules: .windows)
        }
        for path in ["\\\\server\\share\\project", "//server/share/project", "/Users/me/project", "C:project", "project"] {
            XCTAssertEqual(refused(path), path)
            XCTAssertNil(refused(path, .readOnly), "A run without tools reads nothing.")
            XCTAssertNil(CommandPlan.unshieldablePath(for: .claude, access: .scratch, options: CLIRunOptions(), shielded: path, rules: .posix),
                         "Mac and Linux are unchanged.")
        }
        XCTAssertNil(refused("C:/Users/me/project"))
        XCTAssertNil(refused("C:\\Users\\me\\project"))
    }

    func testOtherAccessLevelsAreUnchanged() throws {
        let scratch = CommandPlan.arguments(for: .claude, access: .scratch, shielded: "/Users/me/original", rules: .posix)
        let deny = try XCTUnwrap((try settings(in: scratch)["permissions"] as? [String: Any])?["deny"] as? [String])
        XCTAssertEqual(deny, ["Read(//Users/me/original)", "Read(//Users/me/original/**)"])
        let staged = CommandPlan.arguments(for: .claude, access: .stagedWrite, shielded: "/Users/me/original")
        XCTAssertFalse(staged.contains("--settings"))
        // A worker plan never leaks into another access level.
        let worker = CommandWorkerRun(tools: launch, shielded: ["/x"])
        XCTAssertFalse(CommandPlan.arguments(for: .claude, access: .scratch, options: CLIRunOptions(worker: worker)).contains("--strict-mcp-config"))
    }

    func testCodexWorkersApproveOnlyTheirOwnTools() {
        let config = CommandWorkerRun.codexThreadConfig(launch)
        XCTAssertEqual(config["mcp_servers.worktree.default_tools_approval_mode"] as? String, "approve")
        XCTAssertEqual(config["mcp_servers.worktree.command"] as? String, launch.command)
        XCTAssertEqual(config["mcp_servers.worktree.env"] as? [String: String], launch.environment)
        XCTAssertFalse(config.keys.contains { $0.hasPrefix("features.") }, "a worker keeps its shell")
    }

    func testOnlyClaudeAndCodexLoadTools() {
        XCTAssertEqual(Executor.allCases.filter(CommandWorkerRun.loadsTools), [.claude, .codex])
        let commanders = Executor.allCases.filter { CommandRoomCapabilities(executor: $0).canCommand }
        XCTAssertEqual(commanders, [.claude, .codex])
        XCTAssertEqual(CommandRoomCapabilities(executor: .claude).commanderKind, .claude)
        XCTAssertEqual(CommandRoomCapabilities(executor: .codex).commanderKind, .codex)
    }

    func testAWorkerIsShieldedFromEverythingButItsOwnFolder() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent("airoom-shield-\(UUID().uuidString)", isDirectory: true)
        let target = fixture.appendingPathComponent("repository", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        // Exercise both spellings even when the system temp directory has no aliases.
        let root = fixture.appendingPathComponent("alias", isDirectory: true)
        #if os(Windows)
        try WindowsFileFixture.junction(at: root, to: target)
        #else
        try fm.createSymbolicLink(at: root, withDestinationURL: target)
        #endif
        let area = root.appendingPathComponent(RoomWorkspace.areaName, isDirectory: true)
        for folder in [".git", "src", "\(RoomWorkspace.areaName)/mine", "\(RoomWorkspace.areaName)/other"] {
            try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent(".env"))
        let shielded = Set(CommandWorkerRun.shieldedPaths(repository: root, work: area.appendingPathComponent("mine")))
        let names = [".env", ".git", "\(RoomWorkspace.areaName)/other", "src"]
        let real = try XCTUnwrap(WorktreePath.resolve(root.path, hops: 0))
        XCTAssertNotEqual(real, root.path)
        XCTAssertEqual(real, try XCTUnwrap(WorktreePath.resolve(target.path, hops: 0)))
        XCTAssertEqual(shielded, Set(names.map { root.appendingPathComponent($0).path } + names.map { real + "/" + $0 }))
    }
}
