#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// What Windows cannot answer now is neither free nor refused for good.
final class WindowsUnclearPathTests: XCTestCase {
    private let fm = FileManager.default
    private let task = UUID()
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("airoom-unclear-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    /// Nobody may open the file, so nobody can say whether it is a link. The owner can allow it again.
    func testAFileThatMayNotBeOpenedCanBeClaimedOnceItMay() throws {
        let file = root.appendingPathComponent("src/locked.md")
        try Data("text".utf8).write(to: file)
        let before = try WindowsFileFixture.rules(of: file)
        // Every way of opening a file asks for the right to wait for it, so denying that one denies them all.
        try WindowsFileFixture.setRules("D:P(D;;0x100000;;;WD)(A;;FA;;;WD)", on: file)
        var isDenied = true
        defer { if isDenied { try? WindowsFileFixture.setRules(before, on: file) } }

        var table = FileLockTable(root: root)
        XCTAssertEqual(table.claim(["src/locked.md", "src/other.md"], for: task), .undetermined(["src/locked.md"]))
        XCTAssertTrue(table.isEmpty)
        try WindowsFileFixture.setRules(before, on: file)
        isDenied = false
        XCTAssertEqual(table.claim(["src/locked.md", "src/other.md"], for: task), .granted(["src/locked.md", "src/other.md"]))
    }

    /// A name that leads nowhere is either free or a dangling link. Only the entry itself tells which.
    func testANewFileIsNotFreeWhileItsEntryCannotBeRead() {
        var fails = true
        var table = FileLockTable(root: root, read: { question in
            fails && question.subject == .entry ? .unknown : WindowsLandingPath.answer(question)
        })
        XCTAssertEqual(table.claim(["src/new.md"], for: task), .undetermined(["src/new.md"]))
        XCTAssertTrue(table.isEmpty)
        fails = false
        XCTAssertEqual(table.claim(["src/new.md"], for: task), .granted(["src/new.md"]))
    }
}
#endif
