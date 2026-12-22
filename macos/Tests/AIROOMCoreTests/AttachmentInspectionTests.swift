import Foundation
import XCTest
@testable import AIROOMCore

/// The host inspects bytes, the caller enforces metadata and error policy.
final class AttachmentInspectionTests: XCTestCase {
    private struct Inspection: AttachmentInspecting {
        let document: PDFDocumentState
        let image: AttachedImageState
        func pdfState(_ data: Data) -> PDFDocumentState {
            XCTAssertEqual(data, Data("%PDF-synthetic".utf8))
            return document
        }
        func imageState(_ data: Data) -> AttachedImageState {
            XCTAssertEqual(data, Data([1, 2, 3]))
            return image
        }
    }

    private func file(_ name: String, _ data: Data) throws -> PreparedAttachment {
        PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: name, data: data),
                           file: FileManager.default.temporaryDirectory.appendingPathComponent(name))
    }

    func testEveryPDFStateIsHandledBeforeParametersAreCreated() throws {
        let data = Data("%PDF-synthetic".utf8)
        let item = try file("input.pdf", data)
        for (state, error) in [(PDFDocumentState.unreadable, PDFInputError.unreadable), (.locked, .locked)] {
            let inspector = Inspection(document: state, image: .unreadable)
            XCTAssertThrowsError(try ZCodeTurnInput(attachments: [item], inspector: inspector,
                                                    check: {}, read: { _ in data })) {
                XCTAssertEqual($0 as? PDFInputError, error)
            }
        }
        let input = try ZCodeTurnInput(attachments: [item], inspector: Inspection(document: .readable, image: .unreadable),
                                       check: {}, read: { _ in data })
        let files = input.parameters(sessionID: "0", prompt: "qa")["attachments"] as? [[String: Any]]
        XCTAssertEqual(files?.first?["localPath"] as? String, item.file.path)
    }

    func testInvalidSignatureNeverCallsTheHostDecoder() throws {
        let data = Data("invalid header".utf8)
        let item = try file("input.pdf", data)
        XCTAssertThrowsError(try ZCodeTurnInput(attachments: [item], inspector: UnexpectedInspector(),
                                                check: {}, read: { _ in data })) {
            XCTAssertEqual($0 as? PDFInputError, .unreadable)
        }
    }

    func testHostMustConfirmImageTypeEvenWhenTheExtensionMatches() throws {
        let data = Data([1, 2, 3])
        let item = try file("input.png", data)
        // Each reason reaches the owner: a damaged or oversized picture is not a wrong file type.
        let states: [(AttachedImageState, AttachmentError)] = [
            (.unreadable, .unreadableImage("input.png")), (.tooManyPixels, .tooManyPixels("input.png")),
            (.readable(mimeType: "image/jpeg"), .unsupported("input.png"))]
        for (state, error) in states {
            XCTAssertThrowsError(try ZCodeTurnInput(attachments: [item], inspector: Inspection(document: .unreadable, image: state),
                                                    check: {}, read: { _ in data })) {
                XCTAssertEqual($0 as? AttachmentError, error)
            }
        }
        XCTAssertEqual(Set(states.map(\.1.localizedDescription)).count, 3)
        XCTAssertTrue(AttachmentError.tooManyPixels("x").localizedDescription.contains("6400 萬"))
        let input = try ZCodeTurnInput(attachments: [item], inspector: Inspection(document: .unreadable, image: .readable(mimeType: "image/png")),
                                       check: {}, read: { _ in data })
        let files = input.parameters(sessionID: "0", prompt: "qa")["attachments"] as? [[String: Any]]
        XCTAssertEqual(files?.first?["mimeType"] as? String, "image/png")
    }
}
