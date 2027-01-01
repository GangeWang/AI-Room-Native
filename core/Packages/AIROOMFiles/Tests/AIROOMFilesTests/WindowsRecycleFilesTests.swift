#if os(Windows)
import Foundation
import XCTest
@testable import AIROOMFiles

/// What the callers rely on last: the identity is compared on the very handle
/// that is moved or deleted, whatever the name led to when they decided.
final class WindowsRecycleFilesTests: XCTestCase {
    private let files = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("recycle-\(UUID())", isDirectory: true)

    override func setUpWithError() throws { try files.createPrivateDirectory(root) }
    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func folder(_ name: String, holding text: String? = nil) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try files.createPrivateDirectory(folder)
        if let text { try files.writeNew(Data(text.utf8), to: folder.appendingPathComponent("note")) }
        return folder
    }

    private func expectUnsafe(line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual(WindowsRecycleFiles.failure($0), .unsafe, "\($0)", line: line) }
    }

    func testAnotherIdentityNeitherMovesNorErasesAFolder() throws {
        let mine = try folder("mine", holding: "mine"), theirs = try folder("theirs", holding: "theirs")
        let own = try WindowsRecycleFiles.identity(of: mine), other = try WindowsRecycleFiles.identity(of: theirs)
        let target = root.appendingPathComponent("target", isDirectory: true), note = theirs.appendingPathComponent("note")
        expectUnsafe { try WindowsRecycleFiles.move(theirs, to: target, matching: own) }
        expectUnsafe { try WindowsRecycleFiles.erase(theirs, matching: own) }
        XCTAssertNil(try files.entry(at: target))
        XCTAssertEqual(try? WindowsRecycleFiles.identity(of: theirs), other)
        XCTAssertEqual(try? files.read(note), Data("theirs".utf8))
        // The right one does both, so nothing else refused it.
        try WindowsRecycleFiles.move(mine, to: target, matching: own)
        XCTAssertEqual(try WindowsRecycleFiles.identity(of: target), own)
        try WindowsRecycleFiles.erase(target, matching: own)
        XCTAssertNil(try files.entry(at: target))
    }

    func testAnotherIdentityDoesNotRemoveAnEmptyFolder() throws {
        let mine = try folder("mine"), theirs = try folder("theirs")
        let own = try WindowsRecycleFiles.identity(of: mine)
        expectUnsafe { try WindowsRecycleFiles.removeEmptyDirectory(theirs, matching: own) }
        XCTAssertNotNil(try files.entry(at: theirs))
        try WindowsRecycleFiles.removeEmptyDirectory(mine, matching: own)
        XCTAssertNil(try files.entry(at: mine))
    }
}
#endif
