import AIROOMCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Inspect the original bytes without creating a page image or asking the
/// model to open a path. An incomplete image must not pass by its extension.
package struct AppleAttachmentInspector: AttachmentInspecting {
    package init() {}

    package func pdfState(_ data: Data) -> PDFDocumentState {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else { return .unreadable }
        guard !document.isEncrypted || document.isUnlocked else { return .locked }
        return document.numberOfPages > 0 ? .readable : .unreadable
    }

    package func imageMIMEType(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source) else { return nil }
        return UTType(type as String)?.preferredMIMEType
    }
}
