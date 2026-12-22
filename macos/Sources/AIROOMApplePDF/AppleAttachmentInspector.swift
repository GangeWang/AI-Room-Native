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

    package func imageState(_ data: Data) -> AttachedImageState {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source),
              let mime = UTType(type as String)?.preferredMIMEType,
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, ImageContainer.isComplete(data, mimeType: mime) else { return .unreadable }
        guard Self.acceptsDimensions(width, height) else { return .tooManyPixels }
        // A whole container can still hold pixels nothing can decode. Decode
        // from the first frame, never an embedded preview.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return .unreadable }
        return .readable(mimeType: mime)
    }

    static func acceptsDimensions(_ width: Int, _ height: Int) -> Bool {
        width > 0 && height > 0 && width <= AttachmentPolicy.maxImagePixels / height
    }
}
