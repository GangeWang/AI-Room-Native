#if os(Windows)
@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import WinSDK
import XCTest

func protectWithHardLink(_ url: URL) throws -> URL {
    let sibling = url.deletingLastPathComponent().appendingPathComponent("linked.txt")
    let ok = sibling.path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) { link in
        url.path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) { CreateHardLinkW(link, $0, nil) }
    }
    guard ok else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
    return sibling
}

@MainActor
final class WindowsDeletionCommandTests: XCTestCase {
    func testProjectRequiresOneApprovalAndRecordsOnlyTheFilesWritten() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let old = bench.site.appendingPathComponent("old.css"), index = bench.site.appendingPathComponent("index.html")
        let link = try protectWithHardLink(old)
        let files = try await bench.project("changes")
        try await bench.refused("accept", ["files": files], code: "failed")
        let result = try await bench.project("acceptReviewed", ["files": files]) as? [String: Any]
        XCTAssertEqual(result?["applied"] as? Bool, false)
        let ask = try XCTUnwrap(result?["question"] as? [String: Any])
        let number = try XCTUnwrap(ask["number"] as? String)
        XCTAssertEqual((ask["kept"] as? [[String: String]])?.first?["path"], old.path)
        XCTAssertEqual((ask["remaining"] as? [[String: String]])?.compactMap { $0["path"] }, ["index.html", "menu.json"])
        XCTAssertEqual(bench.step, "acceptance")
        XCTAssertEqual(try Data(contentsOf: index), Data("<h1>舊</h1>".utf8))
        let reply = try await bench.project("acceptReviewed", ["files": files, "confirmation": number]) as? [String: Any]
        XCTAssertEqual(reply?["applied"] as? Bool, true)
        XCTAssertNil(reply?["notice"] as? String)
        let round = try XCTUnwrap(bench.host.archive.projectFlows[0].plan?.rounds.first)
        XCTAssertEqual(round.status, .accepted)
        XCTAssertEqual(round.changes.map(\.path), ["index.html", "menu.json"])
        XCTAssertEqual(try Data(contentsOf: old), Data("body {}".utf8))
        XCTAssertEqual(try Data(contentsOf: link), Data("body {}".utf8))
        XCTAssertEqual(try Data(contentsOf: index), Data("<h1>暖色</h1>".utf8))
        XCTAssertEqual(try Data(contentsOf: bench.site.appendingPathComponent("menu.json")), Data("[]".utf8))
    }

    func testProjectOnlyKeptFileReportsNoWriteAndRecordsTheDecision() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let flow = bench.host.archive.projectFlows[0]
        let workspace = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: flow.id)
        let copy = workspace.rounds.workingDirectory(try XCTUnwrap(flow.activeRound?.id))
        try FileManager.default.removeItem(at: copy.appendingPathComponent("menu.json"))
        try Data("<h1>舊</h1>".utf8).write(to: copy.appendingPathComponent("index.html"))
        bench.host.state.archive.projectFlows[0].plan!.rounds[0].changes = [FileChange(path: "old.css", kind: .deleted)]
        let old = bench.site.appendingPathComponent("old.css")
        _ = try protectWithHardLink(old)
        let files = try await bench.project("changes")
        let result = try await bench.project("acceptReviewed", ["files": files]) as? [String: Any]
        let ask = try XCTUnwrap(result?["question"] as? [String: Any])
        XCTAssertTrue(try XCTUnwrap(ask["remaining"] as? [Any]).isEmpty)
        let ticket = try XCTUnwrap(ask["number"] as? String)
        let reply = try await bench.project("acceptReviewed", ["files": files, "confirmation": ticket]) as? [String: Any]
        XCTAssertEqual(reply?["applied"] as? Bool, true)
        XCTAssertEqual(reply?["notice"] as? String, "已保留 1 個檔案，沒有其他變更。")
        let accepted = try XCTUnwrap(bench.host.archive.projectFlows[0].plan?.rounds.first)
        XCTAssertEqual(accepted.status, .accepted)
        XCTAssertTrue(accepted.changes.isEmpty)
        let card = ProjectFlowEngine.acceptanceCard(accepted, accepted: true)
        XCTAssertTrue(card.contains("old.css"))
        XCTAssertFalse(card.contains("已寫回"))
        XCTAssertEqual(try Data(contentsOf: old), Data("body {}".utf8))
    }

    func testProjectSameListButChangedContentsConsumesTicketWithoutAccepting() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        _ = try protectWithHardLink(bench.site.appendingPathComponent("old.css"))
        let files = try await bench.project("changes")
        let result = try await bench.project("acceptReviewed", ["files": files]) as? [String: Any]
        let question = try XCTUnwrap(result?["question"] as? [String: Any])
        let ticket = try XCTUnwrap(question["number"] as? String)
        let params: [String: Any] = ["files": files, "confirmation": ticket]
        let rounds = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: ProjectStates.siteID).rounds
        let copy = rounds.workingDirectory(ProjectStates.plan().rounds[0].id)
        try Data("unseen".utf8).write(to: copy.appendingPathComponent("menu.json"))
        try await bench.refused("acceptReviewed", params, code: "failed")
        try await bench.refused("acceptReviewed", params, code: "filesChanged")
        XCTAssertEqual(bench.step, "acceptance")
        XCTAssertFalse(bench.host.archive.rooms[0].entries.contains { $0.body.contains("硬連結") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
        XCTAssertEqual(try Data(contentsOf: bench.site.appendingPathComponent("old.css")), Data("body {}".utf8))
    }

    func testAcceptedProjectRecordsKeptFileAndReasonEvenWithLongReport() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let report = "舊樣式表已刪除" + String(repeating: "。", count: 4_000)
        bench.host.state.archive.projectFlows[0].plan!.rounds[0].report = report
        _ = try protectWithHardLink(bench.site.appendingPathComponent("old.css"))
        let files = try await bench.project("changes")
        let result = try await bench.project("acceptReviewed", ["files": files]) as? [String: Any]
        let ask = try XCTUnwrap(result?["question"] as? [String: Any])
        let ticket = try XCTUnwrap(ask["number"] as? String)
        let response = try await bench.project("acceptReviewed", ["files": files, "confirmation": ticket]) as? [String: Any]
        XCTAssertEqual(response?["applied"] as? Bool, true)
        let saved = try JSONDecoder().decode(ProjectFlow.self, from: JSONEncoder().encode(bench.host.archive.projectFlows[0]))
        let meeting = try XCTUnwrap(bench.host.archive.rooms.first { $0.id == saved.roomID })
        let card = try XCTUnwrap(meeting.entries.last?.body)
        let prompt = ProjectFlowEngine.completionPrompt(saved, names: [:])
        XCTAssertEqual(saved.plan?.rounds.first?.report, report)
        let displayed = try XCTUnwrap(saved.plan?.rounds.first?.acceptanceReport)
        XCTAssertTrue(displayed.hasSuffix(report))
        for text in [card, prompt, displayed] {
            XCTAssertTrue(text.contains("old.css"))
            XCTAssertTrue(text.contains("硬連結"))
            XCTAssertTrue(text.contains("保留"))
            XCTAssertFalse(text.contains(bench.site.path))
        }
    }
}
#endif
