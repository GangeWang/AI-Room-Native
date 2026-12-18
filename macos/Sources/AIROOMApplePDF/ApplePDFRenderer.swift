#if canImport(PDFKit) && canImport(ImageIO)
import AIROOMCore
import Foundation
import CoreGraphics
import ImageIO
import class PDFKit.PDFDocument

/// Only the platform adapter opens a PDF. Render each page once on the CLI worker,
/// including scans and charts even when the page also has selectable text.
package struct ApplePDFRenderer: PDFPageRendering {
    package init() {}

    package func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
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
        guard box.origin.x.isFinite, box.origin.y.isFinite,
              let layout = PDFPageLayout(width: box.width, height: box.height, rotation: Int(page.rotationAngle))
        else { throw PDFInputError.unreadable }
        let pageRect = CGRect(x: 0, y: 0, width: layout.pageWidth, height: layout.pageHeight)
        let width = layout.width, height = layout.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PDFInputError.unreadable
        }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(target)
        // Quartz fits large pages but does not enlarge small ones. Scale explicitly,
        // keep crop/rotation in points and center any subpixel rounding difference.
        context.translateBy(x: layout.offsetX, y: layout.offsetY)
        context.scaleBy(x: layout.scale, y: layout.scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: pageRect, rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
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

// Only clients importing this adapter compose the production runners with PDFKit.
extension CLIProcessRunner {
    public convenience init() {
        self.init(executors: CLIExecutors(pdfRenderer: ApplePDFRenderer(), inspector: AppleAttachmentInspector()))
    }
}

extension CodexAppServerRunner {
    public convenience init() { self.init(renderer: ApplePDFRenderer()) }
}
#else
#error("AIROOMApplePDF needs PDFKit and ImageIO.")
#endif
