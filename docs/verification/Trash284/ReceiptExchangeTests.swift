import Foundation
import XCTest
@testable import AIROOMCore

/// A script supplies the *new* temporary sandbox for this run. Test data only.
final class ReceiptExchangeTests: XCTestCase {
    private let id = UUID(uuidString: "281E3360-025C-43DD-A6FA-9E3A9BCFA445")!
    private let room = UUID(uuidString: "E8860478-BFB7-4850-97C2-359283DDC800")!

    func testExchange() throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: try XCTUnwrap(env["AIROOM_RECEIPT_FIXTURE"]), isDirectory: true)
        guard root.lastPathComponent.hasPrefix("airoom-14d-") else { return XCTFail("Bad test root") }
        let journal = try LocalStateStore(root: root, protector: BackupTestProtector()).projectJournal
        let copies = journal.copies(id)
        switch env["AIROOM_RECEIPT_ACTION"] {
        case "write":
            try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
            var flow = ProjectFlow(id: id, title: "QA", folder: "/synthetic", members: [])
            flow.roomID = room
            flow.paused = false
            XCTAssertTrue(try journal.begin(flow, room: TeamRoom(id: room, title: "QA room", projectID: id)))
        case "read":
            XCTAssertEqual(try journal.verifiedCopies(id), copies)
            let state = try journal.restoring(id, into: SavedState())
            XCTAssertEqual(state.projectFlows.first?.title, "QA")
            XCTAssertEqual(state.projectFlows.first?.paused, true)
            XCTAssertEqual(state.rooms.first(where: { $0.projectID == id })?.id, room)
            XCTAssertTrue(try journal.pending(in: state).isEmpty)
        default: XCTFail("Bad test action")
        }
    }
}
