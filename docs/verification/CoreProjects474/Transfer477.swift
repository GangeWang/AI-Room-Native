import Foundation
import XCTest
@testable import AIROOMCore

/// Against an unchanged main and the proposed change. Only the synthetic
/// member and the synthetic project are used. The user has not answered yet.
@MainActor
final class Transfer477: ProjectFlowBenchCase {
    func testARevisionMustNotSilentlyAbandonTheOnlyEdit() async throws {
        let b = try await atAcceptance()
        let original = b.runner.script
        let note = "Revise other.txt only (fixture 477)"
        b.runner.script = { request in
            guard request.access == .stagedWrite, request.prompt.contains("目標：\(note)") else {
                return try await original(request)
            }
            let folder = URL(fileURLWithPath: request.settings.workspacePath)
            try Data("Second".utf8).write(to: folder.appendingPathComponent("other.txt"))
            return "Other file updated."
        }
        XCTAssertEqual(b.flow.activeRound?.changes, [FileChange(path: "sample.txt", kind: .modified)])
        let copy = try roundCopy(b)
        XCTAssertTrue(copy.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"))
        try FileManager.default.moveItem(at: copy, to: root.appendingPathComponent("transferred-out"))
        let prior = b.flow
        let allowed = b.flows.returnRound(b.id, opinion: note)
        if allowed {
            try await waitUntil { !running && b.flow.step == .acceptance }
            try await acceptAll(b)
        }
        let writes = b.runner.requests.filter { $0.access == .stagedWrite }.count
        print("QA477 continued=\(allowed) writes=\(writes) completed=\(b.flow.step == .completed) original=\(b.text("sample.txt") == "Original fixture") other=\(b.text("other.txt") == "Second")")
        XCTAssertFalse(allowed)
        XCTAssertEqual(writes, 1)
        XCTAssertTrue(b.flow == prior)
        XCTAssertNil(b.text("other.txt"))
    }
}
