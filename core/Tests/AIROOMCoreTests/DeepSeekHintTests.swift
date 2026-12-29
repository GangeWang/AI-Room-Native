import Foundation
import XCTest
@testable import AIROOMCore

/// Exercise the page format and bounded expiry independently of Windows I/O.
final class DeepSeekHintTests: XCTestCase {
    private final class Storage {
        var bytes: [String: Data] = [:]
        var writes = 0
        var replaceWhileSaving = false

        func opened(day: Int) -> DeepSeekCopyHints {
            DeepSeekCopyHints(now: Date(timeIntervalSince1970: Double(day * 86_400))) { [self] name in
                let original = bytes[name]
                return .init(bytes: original) { [self] data in
                    if replaceWhileSaving { bytes[name] = Data("another writer".utf8) }
                    guard original == bytes[name] else { throw CocoaError(.fileWriteFileExists) }
                    bytes[name] = data
                    writes += 1
                }
            }
        }
    }

    func testFourHundredSessionHintsSurviveReopeningWithoutRewriting() throws {
        let storage = Storage()
        let writer = storage.opened(day: 100)
        for i in 1...400 {
            let slot = UInt32.max - UInt32(i)
            XCTAssertEqual(try writer.route("turn-\(i)", scope: "folder", save: slot), slot)
        }
        let reader = storage.opened(day: 100)
        for i in 1...400 {
            let slot = UInt32.max - UInt32(i)
            XCTAssertEqual(try reader.route("turn-\(i)", scope: "folder"), slot)
            XCTAssertEqual(try reader.route("turn-\(i)", scope: "folder", save: slot), slot)
        }
        XCTAssertEqual(storage.writes, 400)
        XCTAssertLessThanOrEqual(storage.bytes.count, 64)
        XCTAssertTrue(storage.bytes.values.allSatisfy { (1...4096).contains($0.count) })
        XCTAssertThrowsError(try reader.route("turn-1", scope: "other"))
    }

    func testExpiredRowsAreReclaimedWithoutLosingAYoungerOverflowPage() throws {
        let storage = Storage()
        let sessions = (0..<4096).lazy.map { "cluster-\($0)" }.filter {
            ContentHash.sha256(Data($0.utf8))[0] % 64 == 0
        }.prefix(18)
        let group = Array(sessions)
        guard group.count == 18 else { return XCTFail("Expected a deterministic cluster") }
        for i in 0..<16 { _ = try storage.opened(day: 0).route(group[i], scope: "folder", save: UInt32(i + 1)) }
        XCTAssertEqual(storage.bytes.count, 1)
        _ = try storage.opened(day: 10).route(group[16], scope: "folder", save: 17)
        XCTAssertEqual(storage.bytes.count, 2)
        let before = storage.bytes
        XCTAssertEqual(try storage.opened(day: 29).route(group[0], scope: "folder"), 1)
        XCTAssertEqual(storage.bytes, before)
        _ = try storage.opened(day: 29).route(group[0], scope: "folder", save: 1)
        let later = storage.opened(day: 30)
        XCTAssertThrowsError(try later.route(group[1], scope: "folder"))
        XCTAssertEqual(try later.route(group[17], scope: "folder", save: 18), 18)
        XCTAssertEqual(try later.route(group[0], scope: "folder"), 1)
        XCTAssertEqual(try later.route(group[1], scope: "folder"), 0)
        XCTAssertEqual(try later.route(group[16], scope: "folder"), 17)
        XCTAssertEqual(try later.route(group[17], scope: "folder"), 18)
        XCTAssertEqual(storage.bytes.count, 2)
        XCTAssertEqual(storage.writes, 19)
    }

    func testFullPagesDoNotEvictRecentSessionsOrUnboundedlyIncreaseWriteCount() throws {
        let storage = Storage()
        let routes = storage.opened(day: 1)
        for i in 0..<1024 { _ = try routes.route("full-\(i)", scope: "folder", save: 42) }
        XCTAssertEqual(storage.bytes.count, 64)
        XCTAssertEqual(storage.writes, 1024)
        XCTAssertThrowsError(try routes.route("extra", scope: "folder", save: 41))
        XCTAssertEqual(try routes.route("full-0", scope: "folder"), 42)
        XCTAssertEqual(try routes.route("full-1023", scope: "folder"), 42)
        XCTAssertEqual(storage.writes, 1024)
        XCTAssertEqual(try storage.opened(day: 31).route("extra", scope: "folder", save: 41), 41)
        XCTAssertEqual(storage.writes, 1025)
        XCTAssertEqual(storage.bytes.count, 64)
    }

    func testInvalidOrConcurrentlyReplacedHintPagesStayUntouched() throws {
        let storage = Storage()
        let begin = storage.opened(day: 1)
        _ = try begin.route("saved", scope: "folder", save: 7)
        let (name, good) = try XCTUnwrap(storage.bytes.first)
        let next = storage.opened(day: 2)
        for invalid in [Data("other".utf8), good + Data([32]), Data(repeating: 1, count: 4097)] {
            storage.bytes[name] = invalid
            XCTAssertThrowsError(try next.route("saved", scope: "folder", save: 7))
            XCTAssertEqual(storage.bytes[name], invalid)
        }
        storage.bytes[name] = good
        storage.replaceWhileSaving = true
        XCTAssertThrowsError(try next.route("saved", scope: "folder", save: 7))
        XCTAssertEqual(storage.bytes[name], Data("another writer".utf8))
        XCTAssertEqual(storage.writes, 1)
    }
}
