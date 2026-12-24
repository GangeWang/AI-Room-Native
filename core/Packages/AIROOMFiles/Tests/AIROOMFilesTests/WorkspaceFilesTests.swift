import AIROOMFiles
import Foundation
import XCTest

final class WorkspaceFilesTests: XCTestCase {
    private let fm = FileManager.default
    private let parent = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-\(UUID())")
    private var folder: URL { parent.appendingPathComponent("root", isDirectory: true) }
    private var file: URL { folder.appendingPathComponent("範例 %00.txt") }

    override func setUpWithError() throws { try WorkspaceCopies().create(folder, privateRoot: true) }
    override func tearDownWithError() throws { try fm.removeItem(at: parent) }

    func testComponentsRejectAmbiguousOrEscapingPaths() throws {
        for path in ["", "/x", "x//y", "a/", "./x", "a/../b", "x\0y"] {
            XCTAssertThrowsError(try WorkspaceRoot.pathComponents(path), path)
        }
        #if os(Windows)
        for path in ["C:/a", "a\\b", "file:stream", "name.", "trailing ", "CON.txt", "dir/lpt1"] {
            XCTAssertThrowsError(try WorkspaceRoot.pathComponents(path), path)
        }
        #endif
        XCTAssertEqual(try WorkspaceRoot.pathComponents("a b/範例 %00.txt"), ["a b", "範例 %00.txt"])
    }

    func testLargeComparisonUsesLastByteAndSize() throws {
        let other = parent.appendingPathComponent("other")
        var data = Data(repeating: 1, count: 131_073)
        try data.write(to: file)
        try data.write(to: other)
        XCTAssertTrue(try WorkspaceRoot.equal(file, other, checkPermissions: false))
        data[data.count - 1] = 2
        try data.write(to: other)
        XCTAssertFalse(try WorkspaceRoot.equal(file, other, checkPermissions: false))
        try data.dropLast().write(to: other)
        XCTAssertFalse(try WorkspaceRoot.equal(file, other, checkPermissions: false))
    }

    func testReadIdentitySurvivesRenameButChangesOnReplacement() throws {
        let retained = parent.appendingPathComponent("retained")
        try Data([1]).write(to: file)
        let original = try WorkspaceRoot.readRegularFile(file)
        try fm.moveItem(at: file, to: retained)
        try Data([1]).write(to: file)
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(retained).identity, original.identity)
        XCTAssertNotEqual(try WorkspaceRoot.readRegularFile(file).identity, original.identity)
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).data, original.data)
    }

    func testRefusesRootAndFinalSymlinkAndDirectoriesAsFiles() throws {
        let linkedRoot = parent.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: folder)
        XCTAssertThrowsError(try WorkspaceRoot(linkedRoot))
        XCTAssertThrowsError(try WorkspaceRoot.readRegularFile(folder))
        let retained = parent.appendingPathComponent("retained")
        try Data([8]).write(to: retained)
        try fm.createSymbolicLink(at: file, withDestinationURL: retained)
        let root = try WorkspaceRoot(folder)
        XCTAssertThrowsError(try root.read(file.lastPathComponent, offset: 0, count: 8))
        XCTAssertThrowsError(try WorkspaceRoot.readRegularFile(file))
        XCTAssertThrowsError(try root.replace(file.lastPathComponent, expected: retained, with: nil, checkPermissions: false))
        XCTAssertEqual(try Data(contentsOf: retained), Data([8]))
    }

    func testExclusiveInstallAndSecondCheckLeaveNoTemporaryFiles() throws {
        let root = try WorkspaceRoot(folder)
        let source = parent.appendingPathComponent("source")
        let expected = parent.appendingPathComponent("expected")
        try Data([1]).write(to: source)
        try Data([2]).write(to: expected)
        try root.replace(file.lastPathComponent, expected: nil, with: source, checkPermissions: false)
        XCTAssertThrowsError(try root.replace(file.lastPathComponent, expected: nil, with: expected, checkPermissions: false))
        XCTAssertThrowsError(try root.replace(file.lastPathComponent, expected: expected, with: expected, checkPermissions: false))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [file.lastPathComponent])
    }

    func testReadOffsetAndShortFinalPage() throws {
        let root = try WorkspaceRoot(folder)
        try Data([0, 1, 2, 3]).write(to: file)
        XCTAssertEqual(try root.read(file.lastPathComponent, offset: 1, count: 2), Data([1, 2]))
        XCTAssertEqual(try root.read(file.lastPathComponent, offset: 3, count: 2), Data([3]))
        XCTAssertEqual(try root.read(file.lastPathComponent, offset: 4, count: 2), Data())
        XCTAssertThrowsError(try root.read(file.lastPathComponent, offset: -1, count: 1))
    }

    #if !os(Windows)
    func testPermissionsAreComparedOnlyOnRequestAndPreservedInCopies() throws {
        let old = parent.appendingPathComponent("old")
        let new = parent.appendingPathComponent("new")
        let snapshot = parent.appendingPathComponent("snapshot")
        for url in [file, old, new] {
            try Data([1]).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: file.path)
        XCTAssertTrue(try WorkspaceRoot.equal(file, old, checkPermissions: false))
        XCTAssertFalse(try WorkspaceRoot.equal(file, old, checkPermissions: true))
        let root = try WorkspaceRoot(folder)
        try root.saveReplacement(new, to: snapshot, expected: old, before: file)
        XCTAssertTrue(try WorkspaceRoot.equal(snapshot, file, checkPermissions: true))
    }
    #endif
}
