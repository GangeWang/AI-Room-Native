import Foundation
import XCTest
@testable import AIROOMCore

final class LoginFolderTests: XCTestCase {
    func testDefaultLoginFolderIsStableAcrossRequests() {
        let first = LoginScript.defaultFolder
        XCTAssertEqual(LoginScript.defaultFolder, first)
        #if os(Linux) || os(Windows)
        XCTAssertNotNil(UUID(uuidString: String(first.lastPathComponent.dropFirst("airoom-login-".count))))
        XCTAssertTrue(first.lastPathComponent.hasPrefix("airoom-login-"))
        #else
        XCTAssertEqual(first.lastPathComponent, "airoom-login")
        #endif
    }

    #if os(Linux)
    func testLinuxDefaultWritesReuseAnOwnerOnlyFolder() throws {
        let root = LoginScript.defaultFolder
        let fm = FileManager.default
        let tool = URL(fileURLWithPath: "/fixture/login")
        XCTAssertFalse(fm.fileExists(atPath: root.path))
        guard !fm.fileExists(atPath: root.path) else { return }
        defer { try? fm.removeItem(at: root) }
        let first = try LoginScript.write(agent: .codex, executable: tool)
        let second = try LoginScript.write(agent: .codex, executable: tool)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.deletingLastPathComponent().standardizedFileURL, root.standardizedFileURL)
        for url in [root, first] {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
        }
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8),
                       try LoginScript.contents(agent: .codex, executable: tool))
    }
    #endif
}
