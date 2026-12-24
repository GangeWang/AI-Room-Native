import Foundation
import XCTest
@testable import AIROOMCore

final class CommandWorktreeReaderTests: XCTestCase {
    private struct DirectoryPage: Decodable {
        let entries: [String]
        let nextAfter: String?
    }

    private struct FilePage: Decodable {
        let text: String
        let nextOffset: Int?
    }

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-page-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    func testListsEveryEntryAcrossPagesInStableOrder() throws {
        let names = (0..<407).map { String(format: "file-%04d.txt", $0) }
        for name in names.reversed() { try Data().write(to: folder.appendingPathComponent(name)) }
        let reader = try CommandWorktreeReader(root: folder)

        let first = try page(DirectoryPage.self, from: reader, tool: "list_worktree_directory", arguments: [:])
        XCTAssertEqual(first.entries, Array(names.prefix(200)))
        let second = try page(DirectoryPage.self, from: reader, tool: "list_worktree_directory",
                              arguments: ["after": try XCTUnwrap(first.nextAfter)])
        XCTAssertEqual(second.entries, Array(names[200..<400]))
        let last = try page(DirectoryPage.self, from: reader, tool: "list_worktree_directory",
                            arguments: ["after": try XCTUnwrap(second.nextAfter)])
        XCTAssertEqual(last.entries, Array(names.suffix(7)))
        XCTAssertNil(last.nextAfter)
    }

    func testResumesReadingAcrossUTF8PageBoundaries() throws {
        let fixture = String(repeating: "a", count: 65_535) + "龍🫖\n" + String(repeating: "b", count: 65_545)
        let path = "large.txt"
        try Data(fixture.utf8).write(to: folder.appendingPathComponent(path))
        let reader = try CommandWorktreeReader(root: folder)

        let first = try page(FilePage.self, from: reader, tool: "read_worktree_file", arguments: ["path": path])
        XCTAssertEqual(first.nextOffset, 65_535)
        let second = try page(FilePage.self, from: reader, tool: "read_worktree_file",
                              arguments: ["path": path, "offset": try XCTUnwrap(first.nextOffset)])
        XCTAssertTrue(second.text.hasPrefix("龍🫖\n"))
        let last = try page(FilePage.self, from: reader, tool: "read_worktree_file",
                            arguments: ["path": path, "offset": try XCTUnwrap(second.nextOffset)])
        XCTAssertEqual(first.text + second.text + last.text, fixture)
        XCTAssertNil(last.nextOffset)
    }

    private func page<Page: Decodable>(_ type: Page.Type, from reader: CommandWorktreeReader,
                                       tool: String, arguments: [String: Any]) throws -> Page {
        let result = reader.reply(to: ["tool": tool, "arguments": arguments])
        XCTAssertEqual(result["success"] as? Bool, true)
        let content = try XCTUnwrap(result["contentItems"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        return try JSONDecoder().decode(type, from: Data(text.utf8))
    }
}
