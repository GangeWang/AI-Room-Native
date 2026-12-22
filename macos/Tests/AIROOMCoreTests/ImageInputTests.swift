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

    private func encoded(_ type: String, frames: Int = 1, _ properties: [CFString: Any] = [:]) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(try AttachmentFixtures.data("chart.png") as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let buffer = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, type as CFString, frames, nil))
        for _ in 0..<frames { CGImageDestinationAddImage(dest, image, properties as CFDictionary) }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return buffer as Data
    }

    func testCutOffImagesAreRejectedHoweverMuchIsLeft() throws {
        let thumbnail = try encoded("public.jpeg", [kCGImageDestinationEmbedThumbnail: true])
        XCTAssertGreaterThan(thumbnail.count, try encoded("public.jpeg").count, "no embedded thumbnail")
        let files = [("chart.png", try AttachmentFixtures.data("chart.png")), ("chart.jpg", try encoded("public.jpeg")),
                     ("thumbnail.jpg", thumbnail), ("chart.gif", try encoded("com.compuserve.gif")),
                     ("moving.gif", try encoded("com.compuserve.gif", frames: 3))]
        for (name, data) in files {
            _ = try prepare(data, as: name)
            _ = try prepare(data + Data([0, 0]), as: name) // padding after the end is harmless
            for percent in [10, 25, 50, 75, 90, 99] {
                XCTAssertThrowsError(try prepare(Data(data.prefix(data.count * percent / 100)), as: name), "\(name) \(percent)%") {
                    XCTAssertEqual($0 as? AttachmentError, .unreadableImage(name))
                }
            }
        }
        // Every frame is whole; only the one-byte trailer is missing.
        _ = try prepare(try encoded("com.compuserve.gif").dropLast(), as: "chart.gif")
    }

    func testWalkingAContainerNeverReadsPastTheData() throws {
        let webp = try XCTUnwrap(Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvAQAAAA+w//Mf8x8VMqL/AQA="))
        let files = [("image/png", try AttachmentFixtures.data("chart.png")), ("image/jpeg", try encoded("public.jpeg")),
                     ("image/gif", try encoded("com.compuserve.gif")), ("image/webp", webp)]
        for (type, data) in files {
            XCTAssertTrue(ImageContainer.isComplete(data, mimeType: type), type)
            for n in stride(from: 0, to: data.count - 1, by: max(1, data.count / 400)) {
                XCTAssertFalse(ImageContainer.isComplete(Data(data.prefix(n)), mimeType: type), "\(type) \(n)")
            }
            for value in [UInt8(0), 0x2C, 0x21, 0xFF] {
                _ = ImageContainer.isComplete(data.prefix(14) + Data(repeating: value, count: 40), mimeType: type)
            }
        }
    }

    func testAPictureWithTooManyPixelsIsNotCalledAnUnsupportedType() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8192, height: 8000, bitsPerComponent: 8, bytesPerRow: 8192,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let buffer = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertThrowsError(try prepare(buffer as Data, as: "huge.png")) {
            XCTAssertEqual($0 as? AttachmentError, .tooManyPixels("huge.png"))
        }
    }

    func testBoundedDecodingRejectsOverflowAndInvalidDimensions() {
        XCTAssertTrue(AppleAttachmentInspector.acceptsDimensions(8000, 8000))
        for (w, h) in [(8001, 8000), (Int.max, Int.max), (0, 1), (1, 0), (-1, 5)] {
            XCTAssertFalse(AppleAttachmentInspector.acceptsDimensions(w, h))
        }
    }
}
#endif
