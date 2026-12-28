import AIROOMCore
import CWindowsPDF
import Foundation

/// Windows.Data.Pdf supplies a page image, but no selectable text. The common
/// Codex turn builder still labels each page and owns all temporary files.
package struct WindowsPDFRenderer: PDFPageRendering {
    package init() {}

    package func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                        receive: (Int, String, Data) throws -> Void) throws {
        try check()
        var opened: OpaquePointer?
        var count: UInt32 = 0
        let result = data.withUnsafeBytes { bytes in
            AIRPDFOpen(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &opened, &count)
        }
        if result == AIRPDFLocked { throw PDFInputError.locked }
        guard result == AIRPDFSuccess, let document = opened else { throw PDFInputError.unreadable }
        defer { AIRPDFClose(document) }
        guard count > 0 else { throw PDFInputError.unreadable }
        guard Int(count) <= pageLimit else { throw PDFInputError.tooManyPages }

        for index in 0..<count {
            try check()
            var width = 0.0, height = 0.0
            // PdfPage.Size already includes page rotation.
            guard AIRPDFSelect(document, index, &width, &height) == AIRPDFSuccess,
                  let layout = PDFPageLayout(width: width, height: height, rotation: 0) else {
                throw PDFInputError.unreadable
            }
            var bytes: UnsafePointer<UInt8>?
            var length = 0
            guard AIRPDFRender(document, UInt32(layout.width), UInt32(layout.height), &bytes, &length) == AIRPDFSuccess,
                  let bytes, length > 0 else { throw PDFInputError.unreadable }
            try check()
            try receive(Int(index) + 1, "", Data(bytes: bytes, count: length))
        }
    }
}
