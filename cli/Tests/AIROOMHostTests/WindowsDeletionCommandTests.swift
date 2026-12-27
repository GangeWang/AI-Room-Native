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
        let round = try XCTUnwrap(bench.host.archive.projectFlows[0].plan?.rounds.first)
        XCTAssertEqual(round.status, .accepted)
        XCTAssertEqual(round.changes.map(\.path), ["index.html", "menu.json"])
        XCTAssertEqual(try Data(contentsOf: old), Data("body {}".utf8))
        XCTAssertEqual(try Data(contentsOf: link), Data("body {}".utf8))
        XCTAssertEqual(try Data(contentsOf: index), Data("<h1>暖色</h1>".utf8))
        XCTAssertEqual(try Data(contentsOf: bench.site.appendingPathComponent("menu.json")), Data("[]".utf8))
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
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
        XCTAssertEqual(try Data(contentsOf: bench.site.appendingPathComponent("old.css")), Data("body {}".utf8))
    }
}
#endif
