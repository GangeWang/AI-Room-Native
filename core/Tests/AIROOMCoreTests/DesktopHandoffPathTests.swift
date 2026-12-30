import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class DesktopHandoffPathTests: XCTestCase {
    func testOneFolderSurvivesFormDecodingAndOrdinaryURLDecoding() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["plain", "a b", "a+b", "c++", "a%2Bb", "中文 資料夾🍵", "a&path=x", "50%25 #1", "a;b=c", "it's (1)"] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            #if os(Windows)
            let expected = PathRules.windows.native(try XCTUnwrap(WindowsLandingPath.of(folder.path)))
            #else
            let expected = folder.resolvingSymlinksInPath().path
            #endif
            for (agent, key) in [(Executor.claude, "folder"), (.codex, "path")] {
                let link = try DesktopAppHandoff.newCodeSession(agent: agent, selectedWorkspace: folder.path)
                let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
                XCTAssertEqual(parts.queryItems, [URLQueryItem(name: key, value: expected)])
                XCTAssertNil(parts.fragment)
                XCTAssertNil(parts.user)
                XCTAssertNil(parts.password)
                let query = try XCTUnwrap(parts.percentEncodedQuery)
                XCTAssertTrue(query.hasPrefix(key + "="))
                // URLSearchParams converts a raw '+' to a space *before* percent decoding.
                let value = String(query.dropFirst(key.count + 1))
                let decoded = try XCTUnwrap(value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding)
                XCTAssertEqual(decoded, expected, "\(agent) / \(name)")
            }
        }
    }
}
