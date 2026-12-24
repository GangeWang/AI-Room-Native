import Foundation
import XCTest
@testable import AIROOMCore

/// Both apps are released from one repository; each must only be offered its own.
final class WindowsReleaseTests: XCTestCase {
    private func release(_ tag: String, _ file: String) -> [String: Any] {
        let base = "https://github.com/\(UpdateCheck.repository)/releases"
        return ["tag_name": tag, "html_url": "\(base)/tag/\(tag)", "assets": [["browser_download_url": "\(base)/download/\(tag)/\(file)"]]]
    }

    func testEachAppReadsOnlyItsOwnReleases() throws {
        let list = try JSONSerialization.data(withJSONObject: [
            release("macos-v1.0.0", "AI-Room.dmg"), release("windows-v0.9.0", "AI-Room-windows-x64.zip"),
            release("windows-v0.10.0", "AI-Room-windows-x64.zip"), release("windows-v2.0.0", "notes.txt"),
        ])
        XCTAssertEqual(UpdateCheck.newest(list)?.version, "1.0.0")
        let windows = try XCTUnwrap(UpdateCheck.newest(list, kind: .windows))
        XCTAssertEqual(windows.version, "0.10.0", "one without a file to install is skipped")
        XCTAssertTrue(windows.page.path.hasSuffix("/tag/windows-v0.10.0"))
    }

    func testAForeignPageFallsBackToTheWholeList() throws {
        var one = release("windows-v0.9.0", "AI-Room-windows-x64.zip")
        one["html_url"] = "https://example.com/download"
        let release = UpdateCheck.parse(try JSONSerialization.data(withJSONObject: one), kind: .windows)
        XCTAssertEqual(release?.page.absoluteString, "https://github.com/\(UpdateCheck.repository)/releases")
    }
}
