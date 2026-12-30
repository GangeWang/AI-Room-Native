import Foundation
import XCTest
@testable import AIROOMCore

final class ProjectReportCompatibilityTests: XCTestCase {
    /// One portable report for CryptoKit and Swift Crypto. Its two changes are
    /// deliberately out of order. The last byte starts a second read.
    func testPortableReportNeedsTheExactContentsToSkipConfirmation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID())", isDirectory: true)
        let folder = root.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("tea"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = folder.appendingPathComponent("tea/空白.txt")
        let notes = folder.appendingPathComponent("notes.txt")
        try Data().write(to: empty)
        var content = Data(repeating: 0x78, count: 256 * 1024)
        content.append(0x21)
        try content.write(to: notes)

        let report = """
        {"id":"554E5470-915A-43BD-9E7D-FDE03B151EB6","key":"one","title":"Tea","goal":"Edit",
         "status":"awaitingAcceptance","report":"Done","startNote":"","userOpinion":"",
         "changes":[{"path":"tea/空白.txt","kind":"modified"},{"path":"notes.txt","kind":"modified"}],
         "reportedEdits":"aqqhpD97WD9uDL7hm8fHF2GZmMv/KB3OFK3rN9g5L+k="}
        """
        let round = try JSONDecoder().decode(FlowRound.self, from: Data(report.utf8))
        var flow = ProjectFlow(title: "Tea", folder: folder.path, members: [.codex])
        flow.plan = FlowPlan(objective: "Edit", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [])
        let workspace = try ProjectWorkspace(root: root, flowID: flow.id)
        let written = try ReportedEdits(round.changes, in: folder, staging: workspace.rounds, original: false)
        XCTAssertEqual(written, try XCTUnwrap(round.reportedEdits))
        let check = ProjectRoundReopening(flow: flow, workspace: workspace, action: .revise)
        XCTAssertNil(try check.question())

        content[content.count - 1] = 0x3f
        try content.write(to: notes)
        XCTAssertNotNil(try check.question())
        content[content.count - 1] = 0x21
        try content.write(to: notes)
        try FileManager.default.removeItem(at: empty)
        XCTAssertNotNil(try check.question(), "A missing file must not match a reported empty file.")
    }
}
