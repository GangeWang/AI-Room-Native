@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor final class ProjectRoundRefreshTests: XCTestCase {
    func testAddingATaskRefreshesTheAcceptanceListForTheSameRound() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let previous = try XCTUnwrap(bench.host.archive.projectFlows.first?.activeRound)
        XCTAssertEqual(bench.object("acceptance")["count"] as? Int, 3)
        bench.host.state.archive.projectFlows[0].reviewLevel = .fast
        let project = try XCTUnwrap(bench.host.archive.projectFlows.first?.id)
        let workspace = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: project)
        let tasks = workspace.tasks.storage.standardizedFileURL.path
        bench.runner.edits = { folder in
            guard folder.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == tasks else { return }
            try Data("新成果".utf8).write(to: folder.appendingPathComponent("extra.txt"))
        }
        try await bench.project("send", ["text": "@Codex 再新增 extra.txt", "purpose": "task"])
        try await bench.wait("back at work") { bench.step == "executing" && bench.runner.calls.count == 1 }
        try await bench.answer("已加檔案", call: 1)
        try await bench.answer("第二份報告", call: 2)
        try await bench.wait("second acceptance") { bench.step == "acceptance" && bench.value("isRunning") as? Bool == false }
        let current = try XCTUnwrap(bench.host.archive.projectFlows.first?.activeRound)
        XCTAssertEqual(current.id, previous.id)
        XCTAssertEqual(current.changes.count, 4)
        let result = bench.object("acceptance")
        XCTAssertEqual(result["report"] as? String, "第二份報告")
        XCTAssertEqual(result["count"] as? Int, 4)
        let files = try XCTUnwrap(result["files"] as? [[String: Any]])
        XCTAssertTrue(files.contains { $0["path"] as? String == "extra.txt" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("extra.txt").path))
    }

    private func work(_ bench: ProjectBench, _ flow: ProjectFlow) throws -> URL {
        let ws = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: flow.id)
        return ws.rounds.workingDirectory(try XCTUnwrap(flow.activeRound).id)
    }

    func testAChangedFileListInvalidatesThePreviousReportEvenWhenNoIntermediateViewWasRendered() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let page = ProjectAcceptance(door: ProjectDoor(host: bench.host, reports: HostReports()))
        var flow = try XCTUnwrap(bench.host.archive.projectFlows.first)
        let copy = try work(bench, flow)
        XCTAssertEqual(page.content(flow, blocked: false)?.count, 3)
        try FileManager.default.moveItem(at: copy.appendingPathComponent("menu.json"),
                                         to: copy.appendingPathComponent("new.json"))
        flow.plan!.rounds[0].changes[1] = FileChange(path: "new.json", kind: .added)
        bench.host.state.archive.projectFlows[0] = flow
        let files = try XCTUnwrap(page.content(flow, blocked: false)?.files)
        XCTAssertEqual(files.count, 3)
        XCTAssertTrue(files.contains { $0.path == "new.json" })
        XCTAssertFalse(files.contains { $0.path == "menu.json" })
    }

    func testLeavingAcceptanceRereadsTheCopyEvenWhenTheReportIsUnchanged() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let page = ProjectAcceptance(door: ProjectDoor(host: bench.host, reports: HostReports()))
        var flow = try XCTUnwrap(bench.host.archive.projectFlows.first)
        XCTAssertEqual(page.content(flow, blocked: false)?.count, 3)
        flow.step = .executing
        XCTAssertNil(page.content(flow, blocked: false))
        try Data().write(to: work(bench, flow).appendingPathComponent(".env"))
        flow.step = .acceptance
        let listing = try XCTUnwrap(page.content(flow, blocked: false))
        XCTAssertNil(listing.count)
        XCTAssertNotNil(listing.readError)
    }

    func testReopeningTheProjectPageRechecksAnUnreadableCopy() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let flow = try XCTUnwrap(bench.host.archive.projectFlows.first)
        XCTAssertEqual(bench.object("acceptance")["count"] as? Int, 3)
        try Data().write(to: work(bench, flow).appendingPathComponent(".env"))
        try await bench.open(bench.key)
        XCTAssertNil(bench.object("acceptance")["count"] as? Int)
        XCTAssertNotNil(bench.object("acceptance")["readError"] as? String)
    }

    func testTwoProjectsWithTheSameSavedRoundDoNotShareTheirFileList() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let page = ProjectAcceptance(door: ProjectDoor(host: bench.host, reports: HostReports()))
        var flow = try XCTUnwrap(bench.host.archive.projectFlows.first)
        XCTAssertEqual(page.content(flow, blocked: false)?.count, 3)
        flow.id = UUID()
        bench.host.state.archive.projectFlows.append(flow)
        let workspace = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: flow.id)
        _ = try workspace.roundFolder(XCTUnwrap(flow.activeRound).id, original: flow.folder)
        XCTAssertEqual(page.content(flow, blocked: false)?.count, 0)
    }
}
