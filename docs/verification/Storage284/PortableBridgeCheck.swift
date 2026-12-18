import XCTest
@testable import AIROOMCore
#if canImport(AIROOMAppleStorage)
import AIROOMAppleStorage
#endif

final class PortableBridgeCheck: XCTestCase {
    func testBridge() throws {
        let folder = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["BRIDGE_DIR"]))
        let filename = try XCTUnwrap(ProcessInfo.processInfo.environment["WRITE_FILE"])
        let source = try XCTUnwrap(ProcessInfo.processInfo.environment["READ_FILE"])
        let id = "5C8376FB-28D2-4D04-881E-836DEA96C013"
        var state = SavedState(members: [], rooms: [])
        state.settings.userName = "B2 茶"
        let bytes = Data([0, 1, 255, 130])
        let export = PortableExport(state: state, attachments: [id: bytes], createdAt: Date(timeIntervalSinceReferenceDate: 412))
        let password = "café-驗收-284"
        if !filename.isEmpty {
            try PortableExportCodec.seal(export, password: password, rounds: 10_000).write(to: folder.appendingPathComponent(filename))
        }
        if !source.isEmpty {
            let file = try Data(contentsOf: folder.appendingPathComponent(source))
            let read = try PortableExportCodec.open(file, password: password.decomposedStringWithCanonicalMapping)
            XCTAssertEqual(read.state.settings.userName, "B2 茶")
            XCTAssertEqual(read.attachments, [id: bytes])
            XCTAssertEqual(read.version, 1)
            XCTAssertEqual(read.createdAt, export.createdAt)
            XCTAssertThrowsError(try PortableExportCodec.open(file, password: "wrong password"))
        }
    }
}
