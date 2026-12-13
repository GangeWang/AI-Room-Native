import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class AttachHintTests: XCTestCase {
    func testTheAttachButtonOffersOnlyWhatTheMemberCanRead() {
        XCTAssertEqual(ChatView.attachHelp(acceptsFiles: true, .zhTW), "附上圖片、PDF 或文字檔")
        XCTAssertEqual(ChatView.attachHelp(acceptsFiles: false, .zhTW), "附上文字檔")
        XCTAssertEqual(ChatView.attachHelp(acceptsFiles: Executor.deepseek.acceptsFiles, .zhTW), "附上文字檔")
        XCTAssertEqual(ChatView.attachHelp(acceptsFiles: false, .english), "Attach text files")
    }

    func testTheTextOnlyRefusalNamesEveryProgramThatReadsFiles() {
        let message = AttachmentError.filesNotSupported("p.png").localizedDescription
        XCTAssertEqual(message, "這位成員的程式目前只收文字，無法讀取圖片或 PDF：p.png。請改附文字檔，或交給 Claude、Codex、Gemini 或 GLM。")
        XCTAssertEqual(Executor.allCases.filter(\.acceptsFiles), [.claude, .codex, .antigravity, .zcode])
    }
}
