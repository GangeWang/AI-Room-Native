import Foundation
import XCTest
import ImageIO
@testable import AIROOMCore
#if MEDIA_16
import AIROOMApplePDF
#endif

/// Offline diagnostic for #285. No server, model, account, or outbound request.
final class TruncatedImageCheck: XCTestCase {
    func testTruncatedPNGShouldBeRefused() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try AttachmentFixtures.data("chart.png")
        for n in [original.count, 32, 8] {
            let data = Data(original.prefix(n))
            let url = root.appendingPathComponent("sample-\(n).png")
            try data.write(to: url)
            let item = PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: "sample.png", data: data),
                                          file: url)
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            let decoded = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } != nil
            let accepted: Bool
            do {
                #if MEDIA_16
                _ = try ZCodeTurnInput(attachments: [item], inspector: AppleAttachmentInspector(), check: {})
                #else
                _ = try ZCodeTurnInput(attachments: [item], check: {})
                #endif
                accepted = true
            } catch { accepted = false }
            print("OFFLINE_PNG bytes=\(n) decoded=\(decoded) accepted=\(accepted)")
            XCTAssertEqual(accepted, decoded, "bytes=\(n)")
        }
    }
}
