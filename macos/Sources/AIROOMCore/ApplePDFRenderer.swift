#if canImport(PDFKit) && canImport(ImageIO)
import Foundation
import CoreGraphics
import ImageIO
import class PDFKit.PDFDocument

/// Only the platform adapter opens a PDF. Render each page once on the CLI worker,
/// including scans and charts even when the page also has selectable text.
struct ApplePDFRenderer: PDFPageRendering {
    func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                receive: (Int, String, Data) throws -> Void) throws {
        try check()
        guard let document = PDFDocument(data: data) else { throw PDFInputError.unreadable }
        guard !document.isLocked else { throw PDFInputError.locked }
        guard document.pageCount > 0 else { throw PDFInputError.unreadable }
        guard document.pageCount <= pageLimit else { throw PDFInputError.tooManyPages }
        for index in 0..<document.pageCount {
            try check()
            try autoreleasepool {
                guard let page = document.page(at: index), let ref = page.pageRef else {
                    throw PDFInputError.unreadable
                }
                let jpeg = try image(of: ref)
                try check()
                let text = document.allowsCopying ? page.string ?? "" : ""
                try receive(index + 1, text, jpeg)
            }
        }
    }

    private func image(of page: CGPDFPage) throws -> Data {
        let box = page.getBoxRect(.cropBox).standardized
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else {
            throw PDFInputError.unreadable
        }
        let swapped = page.rotationAngle % 180 != 0
        let longest = max(box.width, box.height)
        let width = max(1, Int(((swapped ? box.height : box.width) / longest * 1800).rounded()))
        let height = max(1, Int(((swapped ? box.width : box.height) / longest * 1800).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PDFInputError.unreadable
        }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(target)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        let bytes = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil) else {
            throw PDFInputError.unreadable
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PDFInputError.unreadable }
        return bytes as Data
    }
}
#endif
