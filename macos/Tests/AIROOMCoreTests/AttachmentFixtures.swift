import Foundation
import XCTest
@testable import AIROOMCore

/// Shared by Codex and ZCode. Regenerate on macOS with docs/verification/MakeAttachmentFixtures.swift.
enum AttachmentFixtures {
    static func data(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent(name)
        return try Data(contentsOf: url)
    }
}

/// CLI tests that do not render PDFs should fail if a request unexpectedly starts doing so.
struct UnexpectedPDFRenderer: PDFPageRendering {
    func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                receive: (Int, String, Data) throws -> Void) throws {
        XCTFail("Unexpected PDF rendering in a non-PDF test")
        throw PDFInputError.unreadable
    }
}
