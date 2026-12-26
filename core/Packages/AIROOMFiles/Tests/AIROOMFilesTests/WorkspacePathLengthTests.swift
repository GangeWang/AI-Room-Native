import Foundation
import XCTest
@testable import AIROOMFiles

final class WorkspacePathLengthTests: XCTestCase {
    #if os(Windows)
    func testExtendedNamesRequireOrdinaryAbsolutePaths() throws {
        let folder = String(repeating: "測", count: 120)
        let file = String(repeating: "x", count: 125) + "🗂.txt"
        let tail = folder + "\\" + file
        XCTAssertEqual(try windowsFilePath("C:/\(folder)/\(file)"), "\\\\?\\C:\\" + tail)
        XCTAssertEqual(try windowsFilePath("\\\\server\\share\\" + tail), "\\\\?\\UNC\\server\\share\\" + tail)
        XCTAssertEqual(try windowsFilePath("C:\\short\\file"), "C:\\short\\file")
        for root in ["relative/", "C:relative/", "//?/", "//./", "C:/../", "C:/./", "C:/end./", "C:/CON/"] {
            XCTAssertThrowsError(try windowsFilePath(root + tail))
        }
    }
    #endif

    /// An ordinary destination below MAX_PATH still needs a longer neighbour during replacement.
    func testLongSiblingCanBePublishedAndDiscardedOnConflict() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tx-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let one = root.appendingPathComponent("one"), two = root.appendingPathComponent("two")
        try Data("one".utf8).write(to: one)
        try Data("two".utf8).write(to: two)
        let workspace = try WorkspaceRoot(root)
        for length in [259, 260, 262] {
            let marker = ".airoom-\(UUID())"
            let units = length - root.appendingPathComponent(marker).path.utf16.count - 1
            let prefix = "測🗂"
            let dir = prefix + String(repeating: "d", count: max(0, units - prefix.utf16.count))
            let folder = root.appendingPathComponent(dir, isDirectory: true)
            let name = dir + "/x.txt"
            let sibling = folder.appendingPathComponent(marker)
            XCTAssertEqual(sibling.path.utf16.count, max(length, root.path.utf16.count + 2 + prefix.utf16.count + marker.count))
            try workspace.replace(name, expected: nil, with: one, checkPermissions: false)
            XCTAssertThrowsError(try workspace.replace(name, expected: two, with: two, checkPermissions: false)) {
                guard case WorkspaceFileError.conflict = $0 else { return XCTFail("Unexpected error \($0)") }
            }
            XCTAssertEqual(try workspace.read(name, offset: 0, count: 8), Data("one".utf8))
            try workspace.replace(name, expected: one, with: two, checkPermissions: false)
            XCTAssertEqual(try workspace.read(name, offset: 0, count: 8), Data("two".utf8))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["x.txt"])
        }
    }
}
