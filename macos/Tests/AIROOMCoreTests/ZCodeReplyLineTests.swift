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

    func testEscapedSlashesPreserveTextAndFileMetadataAtEverySplit() throws {
        for type in ["png", "jpeg", "gif", "webp"] {
            let line = Data(#"{"url":"data:image\/\#(type);base64,\/w==","filename":"view","next":{"url":"data:image/png;base64,QQ=="},"text":"回覆"}"#.utf8)
            let expected = Data(#"{"url":"","filename":"view","next":{"url":""},"text":"回覆"}"#.utf8)
            for split in 0...line.count {
                var reader = ZCodeReplyLine()
                XCTAssertNil(try reader.append(line.prefix(split), endOfLine: false))
                let result = try reader.append(line.dropFirst(split), endOfLine: true)
                guard result == expected else { return XCTFail("Unexpected \(type) reply at split \(split)") }
            }
        }
    }

    func testEscapedSlashesInOrdinaryContentStayIntact() throws {
        let line = Data(#"{"text":"\"url\":\"data:image\/png;base64,QQ==\"","url":"https:\/\/example.invalid\/x","file":{"url":"data:application\/pdf;base64,QQ=="},"other":{"url":"data:image\/svg+xml,example"}}"#.utf8)
        var reader = ZCodeReplyLine()
        for byte in line {
            _ = try reader.append(Data([byte]), endOfLine: false)
        }
        XCTAssertEqual(try reader.append(Data(), endOfLine: true), line)
    }

    // Each pair contains the original JSON through the opening quote of the
    // URL, and the wire representation of its data URL header.
    private let variants: [(field: String, header: String)] = [
        (#"{"url": ""#, "data:image/png;base64,"),
        (#"{"url" :""#, #"data:image\/jpeg;base64,"#),
        ("{\"url\"\t:\t\"", #"data:image\u002fgif;base64,"#),
        ("{\"url\"\r\n:\n \"", #"data:image\u002Fwebp;base64,"#),
        (#"{"\u0075r\u006c":""#, #"\u0064ata:image\u002Fp\u006eg;base64\u002c"#)
    ]

    private func checkSplits(_ input: String, expected: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let bytes = Data(input.utf8)
        let wanted = Data(expected.utf8)
        for split in 0...bytes.count {
            var reader = ZCodeReplyLine()
            XCTAssertNil(try reader.append(bytes.prefix(split), endOfLine: false), file: file, line: line)
            let result = try reader.append(bytes.dropFirst(split), endOfLine: true)
            guard result == wanted else { return XCTFail("Mismatch at byte \(split)", file: file, line: line) }
        }
        var reader = ZCodeReplyLine()
        for byte in bytes { _ = try reader.append(Data([byte]), endOfLine: false) }
        XCTAssertEqual(try reader.append(Data(), endOfLine: true), wanted, file: file, line: line)
    }

    func testWhitespaceAroundColonAtEverySplit() throws {
        let tail = #"","filename":"圖表","text":"reply"}"#
        for type in ["png", "jpeg", "gif", "webp"] {
            for ws in [" ", "\t", "\r", "\n"] {
                for field in ["{\"url\"\(ws):\"", "{\"url\":\(ws)\""] {
                    try checkSplits(field + "data:image/\(type);base64,QQ==" + tail, expected: field + tail)
                }
            }
        }
    }

    func testEscapedKeysAndMixedUnicodeHeadersAtEverySplit() throws {
        let fields = variants.map { $0.field + $0.header + #"\/w=="}"# }
        let empty = variants.map { $0.field + #""}"# }
        try checkSplits("[" + fields.joined(separator: ",") + "]",
                        expected: "[" + empty.joined(separator: ",") + "]")
    }

    func testOnlyImageURLValuesAreEditedAndEscapedQuotesDoNotEndStrings() throws {
        let ordinary = #"{"text":"\"url\": \"data:image/png;base64,QQ==\"","url": "https:\/\/example.invalid","other":[{"url":"data:image\/svg+xml;base64,x"},{"url":"data:application/pdf;base64,x"},{"URL":"data:image/png;base64,x"},{"urlx":"data:image/png;base64,x"},{"url":null},"data:image/png;base64,QQ=="],"last":{"url":""#
        let tail = #"","text":"仍在"}} "#
        try checkSplits(ordinary + #"data:image/png;base64,AA\"BB\\\"CC\\"# + tail, expected: ordinary + tail)
    }

    func testNewlinesAroundColonAcrossWireLinesKeepOneReply() throws {
        var reader = ZCodeReplyLine()
        let spaces = String(repeating: " ", count: 8192)
        let field = #"{"url""# + spaces
        XCTAssertNil(try reader.append(Data(field.utf8), endOfLine: true))
        XCTAssertNil(try reader.append(Data("\t:\r".utf8), endOfLine: true))
        let reply = try reader.append(Data(#" "data:image\u002Fpng;base64,QQ==","id":2}"#.utf8), endOfLine: true)
        XCTAssertEqual(reply, Data((field + "\n\t:\r\n " + #""","id":2}"#).utf8))
        XCTAssertEqual(try reader.append(Data("{}".utf8), endOfLine: true), Data("{}".utf8))
    }

    func testUnicodeEscapedSlashesInOtherURLsStayIntact() throws {
        // Only the four image headers are removed, however the slash is written.
        let line = #"{"url": "https:\u002F\u002Fexample.invalid","a":{"url":"data:image\u002Fsvg+xml;base64,x"},"b":{"url":"data:application\u002fpdf;base64,x"},"text":"\"url\": \"data:image\u002Fpng;base64,QQ==\""}"#
        try checkSplits(line, expected: line)
    }

    func testStandaloneURLStringDoesNotAbsorbTheNextReply() throws {
        var reader = ZCodeReplyLine()
        for input in [#""url""#, #"{"text":"url"}"#, #"{"url":false,"next":{"url":"other"}}"#] {
            let line = Data(input.utf8)
            XCTAssertEqual(try reader.append(line, endOfLine: true), line)
        }
    }

    func testHeaderSplitNearJSONLimitDoesNotChargeOmittedBytes() throws {
        let head = Data(#"{"url":""#.utf8)
        let tail = Data(#""}"#.utf8)
        let padding = Data(repeating: 32, count: 16 * 1024 * 1024 - head.count - tail.count)
        var reader = ZCodeReplyLine()
        _ = try reader.append(padding, endOfLine: false)
        _ = try reader.append(head + Data(#"data:image\u00"#.utf8), endOfLine: false)
        let result = try reader.append(Data("2Fpng;base64,QQ==".utf8) + tail, endOfLine: true)
        XCTAssertEqual(result?.count, 16 * 1024 * 1024)
        XCTAssertEqual(result?.suffix(head.count + tail.count), head + tail)

        _ = try reader.append(padding, endOfLine: false)
        _ = try reader.append(head, endOfLine: false)
        XCTAssertThrowsError(try reader.append(Data("data:image/svg+xml,example".utf8) + tail, endOfLine: true))
    }

    func testEightImagesWithWhitespaceOrUnicodeEscapesFitTheBudget() throws {
        for (field, header) in variants { try checkEightImages(prefix: field + header) }
    }

    func testSingleImageLimitCountsWireBytesForEveryVariant() throws {
        for (field, header) in variants { try checkImageLimit(field: field, header: header) }
    }

    func testEightEscapedImagesDoNotExhaustTheJSONBudget() throws {
        try checkEightImages(prefix: #"{"url":"data:image\/png;base64,"#)
    }

    func testEightImagesDoNotExhaustTheJSONBudget() throws {
        try checkEightImages(prefix: #"{"url":"data:image/png;base64,"#)
    }

    private func checkEightImages(prefix: String) throws {
        var reader = ZCodeReplyLine()
        let chunk = Data(repeating: 65, count: 64 * 1024)
        _ = try reader.append(Data(#"{"files":["#.utf8), endOfLine: false)
        for index in 0..<8 {
            if index > 0 { _ = try reader.append(Data(",".utf8), endOfLine: false) }
            _ = try reader.append(Data(prefix.utf8), endOfLine: false)
            for _ in 0..<64 { _ = try reader.append(chunk, endOfLine: false) }
            _ = try reader.append(Data(#""}"#.utf8), endOfLine: false)
        }
        let json = try XCTUnwrap(reader.append(Data(#"],"text":"answer"}"#.utf8), endOfLine: true))
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(result["text"] as? String, "answer")
        XCTAssertEqual(result["files"] as? [[String: String]], Array(repeating: ["url": ""], count: 8))
    }

    func testEscapedImageStillEnforcesTheSingleURLLimit() throws {
        try checkImageLimit(field: #"{"url":""#, header: #"data:image\/webp;base64,"#)
    }

    private func checkImageLimit(field: String, header: String) throws {
        var reader = ZCodeReplyLine()
        let header = Data(header.utf8)
        _ = try reader.append(Data(field.utf8) + header, endOfLine: false)
        let chunk = Data(repeating: 65, count: 1024 * 1024)
        for _ in 0..<19 { _ = try reader.append(chunk, endOfLine: false) }
        _ = try reader.append(chunk.dropLast(header.count), endOfLine: false)
        XCTAssertThrowsError(try reader.append(Data([65]), endOfLine: false))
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

    func testTruncatedURLMemberDoesNotConsumeNextReplyAtAnySplit() throws {
        let reply = Data(#"  {"id":27,"result":{"url":"data:image\u002Fpng;base64,QQ==","text":"到了"}}"#.utf8)
        let expected = Data(#"  {"id":27,"result":{"url":"","text":"到了"}}"#.utf8)
        for prefix in [#"{"url""#, #"{"url":"#, #"{"result":{"\u0075rl" : "#] {
            for split in 0...reply.count {
                var reader = ZCodeReplyLine()
                XCTAssertNil(try reader.append(Data(prefix.utf8), endOfLine: true))
                XCTAssertNil(try reader.append(reply.prefix(split), endOfLine: false))
                let actual = try reader.append(reply.dropFirst(split), endOfLine: true)
                guard actual == expected else { return XCTFail("Lost reply after \(prefix) at split \(split)") }
                XCTAssertEqual(try reader.append(Data("{}".utf8), endOfLine: true), Data("{}".utf8))
            }
        }
    }

    func testRepeatedBrokenLinesDoNotHideAnEvent() throws {
        var reader = ZCodeReplyLine()
        for line in [#"{"url":"#, " \t\r", #"{"url""#, "\t:\r"] {
            XCTAssertNil(try reader.append(Data(line.utf8), endOfLine: true))
        }
        let event = Data("\t{\"method\":\"state.updated\",\"params\":{}}\r".utf8)
        for byte in event { _ = try reader.append(Data([byte]), endOfLine: false) }
        XCTAssertEqual(try reader.append(Data(), endOfLine: true), event)
    }

    func testObjectValuedURLAfterNewlineRemainsInParentReply() throws {
        let prefix = #"{"id":9,"result":{"url":"#
        let rest = #" {"id":10,"other":"}"},"text":"keep"}}"#
        var reader = ZCodeReplyLine()
        XCTAssertNil(try reader.append(Data(prefix.utf8), endOfLine: true))
        let reply = try reader.append(Data(rest.utf8), endOfLine: true)
        XCTAssertEqual(reply, Data((prefix + "\n" + rest).utf8))
    }

    func testRecoveredReplyCanContainItsOwnMultilineImage() throws {
        var reader = ZCodeReplyLine()
        XCTAssertNil(try reader.append(Data(#"{"url":"#.utf8), endOfLine: true))
        let field = #"{"id":3,"result":{"url""#
        XCTAssertNil(try reader.append(Data(field.utf8), endOfLine: true))
        XCTAssertNil(try reader.append(Data(":".utf8), endOfLine: true))
        let last = try reader.append(Data(#""data:image/png;base64,QQ==","text":"ok"}}"#.utf8), endOfLine: true)
        XCTAssertEqual(last, Data((field + "\n:\n" + #""","text":"ok"}}"#).utf8))
    }

    func testRecoveredReplyCannotExceedItsOwnJSONLimit() throws {
        var reader = ZCodeReplyLine()
        XCTAssertNil(try reader.append(Data(#"{"url":"#.utf8), endOfLine: true))
        _ = try reader.append(Data("{".utf8), endOfLine: false)
        let chunk = Data(repeating: 32, count: 1024 * 1024)
        for _ in 0..<15 { _ = try reader.append(chunk, endOfLine: false) }
        _ = try reader.append(chunk.dropLast(), endOfLine: false)
        XCTAssertThrowsError(try reader.append(Data("}".utf8), endOfLine: true))
    }

    func testNextReplyGetsItsOwnBudgetAfterBrokenURL() throws {
        var reader = ZCodeReplyLine()
        let padding = Data(repeating: 32, count: 16 * 1024 * 1024 - 32)
        let prefix = Data(#"{"url":"#.utf8)
        XCTAssertNil(try reader.append(padding + prefix, endOfLine: true))
        let next = Data(#"{"id":27,"result":{"text":"the whole answer"}}"#.utf8)
        XCTAssertNil(try reader.append(next.dropLast(), endOfLine: false))
        XCTAssertEqual(try reader.append(next.suffix(1), endOfLine: true), next)
    }

    func testMultilineURLCannotBypassNormalMessageLimit() throws {
        var reader = ZCodeReplyLine()
        let padding = Data(repeating: 32, count: 16 * 1024 * 1024 - 32)
        XCTAssertNil(try reader.append(padding + Data(#"{"url":"#.utf8), endOfLine: true))
        let rest = Data(#"{"external":"https://example.invalid/keep"}}"#.utf8)
        XCTAssertThrowsError(try reader.append(rest, endOfLine: true))
    }
}
