import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

final class HomePageTests: SampleTestCase {
    private func list(_ content: [String: Any], _ name: String) throws -> [[String: Any]] {
        let list = try XCTUnwrap((content["lists"] as? [String: [String: Any]])?[name])
        let order = list["order"] as? [String] ?? [], put = list["put"] as? [String: [String: Any]] ?? [:]
        return order.compactMap { put[$0] }
    }
    private func values(_ content: [String: Any]) throws -> [String: Any] { try XCTUnwrap(content["set"] as? [String: Any]) }

    private static func studio() -> SavedState {
        var state = empty()
        var first = ProjectFlow(id: id(2), title: "茶館官網改版", folder: "C:/Projects/tea-shop-site", members: [.claude, .codex])
        first.step = .plan
        var second = ProjectFlow(id: id(3), title: "菜單整理", folder: "C:/Projects/menu-2026/drafts/seasonal/winter", members: [.codex])
        second.step = .completed
        // The plan waits for the owner: the one item on the waiting list.
        state.projectFlows = [first, second]
        return state
    }

    private func addThird(_ host: WorkstationHost) async throws {
        let gemini = MemberTemplate.all.first { $0.id == "gemini" }
        XCTAssertNotNil(host.addMember(template: gemini, executor: .antigravity, name: "Gemini"))
        host.cliAccounts.check(.antigravity, settings: host.archive.settings)
        try await wait { host.cliAccounts.statuses[.antigravity] == .authenticated }
    }

    func testCountsCardsChecksAndProjects() async throws {
        let content = try await sample("home-normal", route: "home", state: Self.studio(), prepare: addThird)
        let values = try values(content)
        XCTAssertEqual(values["memberCount"] as? Int, 3)
        XCTAssertEqual(values["workingCount"] as? Int, 0)
        XCTAssertEqual(values["attentionCount"] as? Int, 1)
        XCTAssertEqual(values["projectCount"] as? Int, 2)
        XCTAssertEqual(try list(content, "cards").count, 3)
        XCTAssertEqual(try list(content, "checks").compactMap { $0["state"] as? String }, ["ready", "ready", "ready"])
        let projects = try list(content, "projects")
        XCTAssertEqual(projects.compactMap { $0["status"] as? String }, ["方案", "完成"])
        XCTAssertEqual(projects.compactMap { $0["tone"] as? String }, ["orange", "moss"])
    }

    func testEmptyAndSignedOut() async throws {
        let content = try await sample("home-empty", route: "home")
        XCTAssertEqual(try values(content)["projectCount"] as? Int, 0)
        XCTAssertEqual(try list(content, "projects").count, 0)
        let signedOut = try await sample("home-signed-out", route: "home", ready: false)
        XCTAssertEqual(try list(signedOut, "checks").compactMap { $0["state"] as? String }, ["signIn", "signIn"])
    }

    func testWorkingAndDisabledMembersAreSaidSo() async throws {
        var state = Self.studio()
        state.members[1].enabled = false
        state.members[0].motto = "先弄懂你要什麼，再動手。"
        state.projects = [ProjectRecord(id: Self.id(4), title: "舊版的匯出工具", originalFolder: "C:/Projects/export", phase: .reviewing)]
        let content = try await sample("home-working", route: "home", state: state) { host in
            host.activity.busyAgents = [.claude]
        }
        XCTAssertEqual(try values(content)["workingCount"] as? Int, 1)
        let cards = try list(content, "cards")
        XCTAssertEqual(cards.compactMap { $0["isBusy"] as? Bool }, [true, false])
        XCTAssertEqual(cards.compactMap { $0["isEnabled"] as? Bool }, [true, false])
        XCTAssertEqual(cards.first?["motto"] as? String, "「先弄懂你要什麼，再動手。」")
        let older = try list(content, "projects").last
        XCTAssertEqual(older?["status"] as? String, "待驗收")
        XCTAssertEqual(older?["canOpen"] as? Bool, false)
    }

    private func page(_ configure: (inout SavedState) -> Void = { _ in }) async throws -> (WorkstationHost, HostCommands, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-home-\(UUID())", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var state = Self.empty()
        configure(&state)
        try HostBench.store(root).save(state)
        let host = try HostBench.workstation(root)
        try await wait { host.isLoaded }
        let commands = HostCommands()
        HomePage(host: host, loginFolder: root.appendingPathComponent("login", isDirectory: true))
            .add(to: HostViews(output: HostOutput { _ in }), commands)
        return (host, commands, root)
    }

    @discardableResult
    private func call(_ commands: HostCommands, _ name: String, _ program: String) throws -> any Encodable {
        guard case .now(let body)? = commands.handler(for: name) else { throw HostError("unknownCall") }
        return try body(JSONSerialization.data(withJSONObject: ["id": 1, "call": name, "with": ["program": program]]))
    }

    private func code(_ work: () throws -> any Encodable) -> String? {
        do { _ = try work(); return nil } catch { return (error as? HostError)?.code }
    }

    func testCheckingAgainAndItsRefusals() async throws {
        let (host, commands, _) = try await page()
        XCTAssertEqual(code { try call(commands, "home.check", "nothing") }, "noSuchProgram")
        XCTAssertEqual(code { try call(commands, "home.check", Executor.zcode.rawValue) }, "noSuchProgram")
        try call(commands, "home.check", Executor.claude.rawValue)
        XCTAssertEqual(host.cliAccounts.statuses[.claude], .checking)
        XCTAssertEqual(code { try call(commands, "home.check", Executor.claude.rawValue) }, "busy")
        try await wait { host.cliAccounts.statuses[.claude] == .notLoggedIn }
    }

    func testSignInWritesACommandForTheOwnerToRun() async throws {
        // Any real program will do: it is only named in the file, never run.
        #if os(Windows)
        let program = "C:/Windows/System32/where.exe"
        #else
        // Not one of the system's: a Mac has those as arm64e, which is refused for a CLI.
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-program-\(UUID())")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: script) }
        let program = script.path
        #endif
        let (_, commands, _) = try await page { $0.settings.claudePath = program }
        let path = try XCTUnwrap(try call(commands, "home.signIn", Executor.claude.rawValue) as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("auth login"))
    }

    func testSignInRefusals() async throws {
        let (_, commands, _) = try await page {
            $0.settings.claudePath = "Z:/nothing/claude.exe"
            $0.members[1].executor = .zcode
        }
        XCTAssertEqual(code { try call(commands, "home.signIn", Executor.claude.rawValue) }, "signIn")
        XCTAssertEqual(code { try call(commands, "home.signIn", Executor.zcode.rawValue) }, "desktopSignIn")
        XCTAssertEqual(code { try call(commands, "home.signIn", Executor.codex.rawValue) }, "noSuchProgram")
    }
}
