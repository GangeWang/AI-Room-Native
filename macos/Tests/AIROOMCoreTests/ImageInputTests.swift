#if os(macOS)
import Foundation
import ImageIO
import XCTest
@testable import AIROOMApplePDF
@testable import AIROOMCore

final class ImageInputTests: XCTestCase {
    private func prepare(_ data: Data, as name: String) throws -> ZCodeTurnInput {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let item = PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: name, data: data), file: file)
        return try ZCodeTurnInput(attachments: [item], inspector: AppleAttachmentInspector(),
                                  check: {}, read: { _ in data })
    }

    func testRejectsUndecodableImagesBeforeBuildingTurnParameters() throws {
        let png = try AttachmentFixtures.data("chart.png")
        for n in [0, 8, 32] {
            XCTAssertThrowsError(try prepare(Data(png.prefix(n)), as: "chart.png"), "prefix \(n)")
        }
        XCTAssertThrowsError(try prepare(png, as: "wrong.jpg"))
        XCTAssertThrowsError(try prepare(Data("broken".utf8), as: "broken.gif"))
        XCTAssertThrowsError(try prepare(Data("broken".utf8), as: "broken.webp"))
        _ = try prepare(png, as: "chart.PNG")
    }

    func testJPEGAndGIFAndWebPRemainSupported() throws {
        let bytes = try AttachmentFixtures.data("chart.png")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        for (name, type) in [("chart.jpg", "public.jpeg"), ("chart.gif", "com.compuserve.gif")] {
            let buffer = NSMutableData()
            let dest = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, type as CFString, 1, nil))
            CGImageDestinationAddImage(dest, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            _ = try prepare(buffer as Data, as: name)
        }
        // A 2 x 1 lossless WebP with a red and a green pixel.
        let webp = try XCTUnwrap(Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvAQAAAA+w//Mf8x8VMqL/AQA="))
        _ = try prepare(webp, as: "sample.webp")
    }

    func testBoundedDecodingRejectsOverflowAndInvalidDimensions() {
        XCTAssertTrue(AppleAttachmentInspector.acceptsDimensions(8000, 8000))
        for (w, h) in [(8001, 8000), (Int.max, Int.max), (0, 1), (1, 0), (-1, 5)] {
            XCTAssertFalse(AppleAttachmentInspector.acceptsDimensions(w, h))
        }
    }
}
#endif
