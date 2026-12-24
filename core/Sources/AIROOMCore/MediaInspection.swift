import Foundation

package enum PDFDocumentState: Equatable, Sendable {
    case unreadable, locked, readable
}

package enum AttachedImageState: Equatable, Sendable {
    case unreadable, tooManyPixels, readable(mimeType: String)
}

/// File type and PDF lock state are reported by the host decoder. The Core
/// still decides which metadata, sizes and types a particular executor accepts.
package protocol AttachmentInspecting: Sendable {
    func pdfState(_ data: Data) -> PDFDocumentState
    func imageState(_ data: Data) -> AttachedImageState
}

/// Fit the rotated crop box into 1800 pixels. Keep the scale in points
/// and center the subpixel rounding difference before drawing the page.
package struct PDFPageLayout {
    package let pageWidth, pageHeight, scale: Double
    package let width, height: Int
    package let offsetX, offsetY: Double

    package init?(width w: Double, height h: Double, rotation: Int) {
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        let swapped = rotation % 180 != 0
        pageWidth = swapped ? h : w
        pageHeight = swapped ? w : h
        scale = 1800 / max(pageWidth, pageHeight)
        guard scale.isFinite, scale > 0 else { return nil }
        let x = pageWidth * scale, y = pageHeight * scale
        width = max(1, Int(x.rounded()))
        height = max(1, Int(y.rounded()))
        offsetX = (Double(width) - x) / 2
        offsetY = (Double(height) - y) / 2
    }
}
