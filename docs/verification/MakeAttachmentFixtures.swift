// Rebuild the synthetic, account-free media samples on a Mac with Xcode.
// Run with swift docs/verification/MakeAttachmentFixtures.swift from the repository root.
import CoreGraphics
import CoreText
import Foundation
import ImageIO

private enum GenerationError: Error { case invalidOutput }
private func unwrap<T>(_ value: T?) throws -> T {
    guard let value else { throw GenerationError.invalidOutput }
    return value
}

/// First page with selectable text, second page a bitmap chart without a text layer.
enum FixturePDF {
    static func make(locked: Bool = false) throws -> Data {
        let output = NSMutableData()
        let sink = try unwrap(CGDataConsumer(data: output))
        var box = CGRect(x: 0, y: 0, width: 480, height: 320)
        let options: CFDictionary? = locked
            ? [kCGPDFContextOwnerPassword: "owner-fixture", kCGPDFContextUserPassword: "fixture"] as CFDictionary : nil
        let pdf = try unwrap(CGContext(consumer: sink, mediaBox: &box, options))
        pdf.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 36, nil)
        let text = NSAttributedString(string: "TULIP-431", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        pdf.textPosition = CGPoint(x: 100, y: 150)
        CTLineDraw(CTLineCreateWithAttributedString(text), pdf)
        pdf.endPDFPage()
        pdf.beginPDFPage(nil)
        let bitmap = try unwrap(CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(box)
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 80, y: 20, width: 100, height: 260))
        bitmap.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        bitmap.fill(CGRect(x: 280, y: 20, width: 100, height: 80))
        pdf.draw(try unwrap(bitmap.makeImage()), in: box)
        pdf.endPDFPage()
        pdf.closePDF()
        return output as Data
    }
}

enum FixtureImage {
    static func chart() throws -> Data {
        let context = try unwrap(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8,
                                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        context.setFillColor(red: 0, green: 0.7, blue: 0, alpha: 1)
        context.fill(CGRect(x: 65, y: 20, width: 70, height: 65))
        context.setFillColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        context.fill(CGRect(x: 185, y: 20, width: 70, height: 175))
        let bytes = NSMutableData()
        let destination = try unwrap(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try unwrap(context.makeImage()), nil)
        guard CGImageDestinationFinalize(destination) else { throw GenerationError.invalidOutput }
        return bytes as Data
    }
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
let folder = root.appendingPathComponent("macos/Tests/AIROOMCoreTests/Fixtures", isDirectory: true)
try FixturePDF.make().write(to: folder.appendingPathComponent("two-pages.pdf"))
try FixturePDF.make(locked: true).write(to: folder.appendingPathComponent("locked.pdf"))
try FixtureImage.chart().write(to: folder.appendingPathComponent("chart.png"))
