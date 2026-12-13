import Foundation
import XCTest
@testable import AIROOMCore

final class ZCodeReplyLineTests: XCTestCase {
    func testEverySplitPreservesMetadataAndTextButOmitsImageEchoes() throws {
        let line = Data(#"{"url":"data:image/png;base64,aGVsbG8=","nested":{"url":"data:image/jpeg;base64,QQ=="},"text":"\"url\":\"data:image/png;base64,QQ==\"","file":"two.pdf","link":{"url":"https://example.invalid"}}"#.utf8)
        let expected = Data(#"{"url":"","nested":{"url":""},"text":"\"url\":\"data:image/png;base64,QQ==\"","file":"two.pdf","link":{"url":"https://example.invalid"}}"#.utf8)
        for split in 0...line.count {
            var reader = ZCodeReplyLine()
            XCTAssertNil(try reader.append(line.prefix(split), endOfLine: false))
            XCTAssertEqual(try reader.append(line.dropFirst(split), endOfLine: true), expected, "split \(split)")
            XCTAssertEqual(try reader.append(Data("{}".utf8), endOfLine: true), Data("{}".utf8))
        }
    }

    func testNonBase64URLsStayIntact() throws {
        var reader = ZCodeReplyLine()
        let line = Data(#"{"url":"data:image/svg+xml,example","text":"keep this"}"#.utf8)
        XCTAssertEqual(try reader.append(line, endOfLine: true), line)
    }

    func testEightImagesDoNotExhaustTheJSONBudget() throws {
        var reader = ZCodeReplyLine()
        let chunk = Data(repeating: 65, count: 64 * 1024)
        _ = try reader.append(Data(#"{"files":["#.utf8), endOfLine: false)
        for index in 0..<8 {
            if index > 0 { _ = try reader.append(Data(",".utf8), endOfLine: false) }
            _ = try reader.append(Data(#"{"url":"data:image/png;base64,"#.utf8), endOfLine: false)
            for _ in 0..<64 { _ = try reader.append(chunk, endOfLine: false) }
            _ = try reader.append(Data(#""}"#.utf8), endOfLine: false)
        }
        let json = try XCTUnwrap(reader.append(Data(#"],"text":"answer"}"#.utf8), endOfLine: true))
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(result["text"] as? String, "answer")
        XCTAssertEqual((result["files"] as? [[String: String]])?.count, 8)
    }

    func testUnterminatedRepliesStillHaveFiniteLimits() throws {
        var reader = ZCodeReplyLine()
        let chunk = Data(repeating: 65, count: 1024 * 1024)
        for _ in 0..<16 { _ = try reader.append(chunk, endOfLine: false) }
        XCTAssertThrowsError(try reader.append(chunk, endOfLine: false))
        var image = ZCodeReplyLine()
        _ = try image.append(Data(#"{"url":"data:image/png;base64,"#.utf8), endOfLine: false)
        for _ in 0..<19 { _ = try image.append(chunk, endOfLine: false) }
        XCTAssertThrowsError(try image.append(chunk, endOfLine: false))
    }
}
