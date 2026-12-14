#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import class PDFKit.PDFDocument
import XCTest
@testable import AIROOMCore
import AIROOMApplePDF

final class PDFPageScaleTests: XCTestCase {
    private let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)

    func testA4ContentScalesUp() throws {
        try checkPage(media: a4, width: 1272, height: 1800)
    }

    func testRotationsKeepContentAndOrientation() throws {
        try checkPage(media: a4, rotation: 90, width: 1800, height: 1272)
        try checkPage(media: a4, rotation: 180, width: 1272, height: 1800)
        try checkPage(media: a4, rotation: 270, width: 1800, height: 1272)
    }

    func testLargePageStillScalesDown() throws {
        try checkPage(media: CGRect(x: 0, y: 0, width: 2000, height: 3000), width: 1200, height: 1800)
    }

    func testOffsetCropUsesOnlyVisibleArea() throws {
        let media = CGRect(x: 0, y: 0, width: 1000, height: 1200)
        let crop = CGRect(x: 113, y: 201, width: 400, height: 600)
        try checkPage(media: media, crop: crop, width: 1200, height: 1800)
        try checkPage(media: media, crop: crop, rotation: 90, width: 1800, height: 1200)
    }

    private func checkPage(media: CGRect, crop: CGRect? = nil, rotation: Int = 0,
                           width: Int, height: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try fixture(media: media, crop: crop ?? media, rotation: rotation)
        var jpeg: Data?
        try ApplePDFRenderer().render(data, pageLimit: 1, check: {}) { _, _, bytes in jpeg = bytes }
        let source = try XCTUnwrap(CGImageSourceCreateWithData(try XCTUnwrap(jpeg) as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, width, file: file, line: line)
        XCTAssertEqual(image.height, height, file: file, line: line)

        var pixels = [UInt8](repeating: 255, count: width * height)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: width,
                                                  space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        // Both center lines should be black to within two pixels of JPEG/rounding error.
        let across = (0..<width).filter { pixels[(height / 2) * width + $0] < 128 }.count
        let down = (0..<height).filter { pixels[$0 * width + width / 2] < 128 }.count
        let detail = "rotation \(rotation)°, ink \(across)×\(down), canvas \(width)×\(height)"
        XCTAssertGreaterThanOrEqual(across, width - 2, detail, file: file, line: line)
        XCTAssertGreaterThanOrEqual(down, height - 2, detail, file: file, line: line)

        // A white mark at 1/4, 1/4 distinguishes rotation and zooming past the edges.
        let corners = [(1, 1), (3, 1), (3, 3), (1, 3)]
        let white = corners.map { x, y in pixels[(y * height / 4) * width + x * width / 4] > 200 }
        XCTAssertEqual(white, corners.indices.map { $0 == rotation / 90 }, detail, file: file, line: line)
    }

    private func fixture(media: CGRect, crop: CGRect, rotation: Int) throws -> Data {
        let output = NSMutableData()
        let sink = try XCTUnwrap(CGDataConsumer(data: output))
        var box = media
        let pdf = try XCTUnwrap(CGContext(consumer: sink, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: 0, alpha: 1)
        pdf.fill(crop)
        pdf.setFillColor(gray: 1, alpha: 1)
        pdf.fill(CGRect(x: crop.minX + 0.2 * crop.width, y: crop.minY + 0.7 * crop.height,
                        width: 0.1 * crop.width, height: 0.1 * crop.height))
        pdf.endPDFPage()
        pdf.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: output as Data))
        let page = try XCTUnwrap(document.page(at: 0))
        page.setBounds(crop, for: .cropBox)
        page.rotation = rotation
        return try XCTUnwrap(document.dataRepresentation())
    }
}
#endif
