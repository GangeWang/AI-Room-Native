import Foundation
import XCTest
@testable import AIROOMCore
#if os(macOS)
import AIROOMApplePDF
typealias FixtureInspector = AppleAttachmentInspector

final class AppleAttachmentInspectionTests: XCTestCase {
    func testDecoderIdentifiesPNGAndDistinguishesLockedDocuments() throws {
        let inspector = AppleAttachmentInspector()
        let png = try AttachmentFixtures.data("chart.png")
        XCTAssertEqual(inspector.imageState(png), .readable(mimeType: "image/png"))
        XCTAssertEqual(inspector.imageState(Data(png.prefix(32))), .unreadable)
        XCTAssertEqual(inspector.imageState(Data(png.prefix(8))), .unreadable)
        XCTAssertEqual(inspector.pdfState(try AttachmentFixtures.data("two-pages.pdf")), .readable)
        XCTAssertEqual(inspector.pdfState(try AttachmentFixtures.data("locked.pdf")), .locked)
        XCTAssertEqual(inspector.pdfState(Data("%PDF-broken".utf8)), .unreadable)
    }
}
#else
/// Only the named checked-in samples have a known decoding result.
struct FixtureInspector: AttachmentInspecting {
    func pdfState(_ data: Data) -> PDFDocumentState {
        if data == (try? AttachmentFixtures.data("locked.pdf")) { return .locked }
        if data == (try? AttachmentFixtures.data("two-pages.pdf")) { return .readable }
        return .unreadable
    }

    func imageState(_ data: Data) -> AttachedImageState {
        data == (try? AttachmentFixtures.data("chart.png")) ? .readable(mimeType: "image/png") : .unreadable
    }
}
#endif
