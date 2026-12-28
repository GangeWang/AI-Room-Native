#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// Forced errors after a real NTFS deletion. All handles and paths are test-owned.
final class WindowsRemovalTests: XCTestCase {
    private enum Stop: Error { case requested }
    private let files = FileManager.default
    private var base: URL!
    private var project: URL { base.appendingPathComponent("project", isDirectory: true) }
    private var side: URL { base.appendingPathComponent("side", isDirectory: true) }
    private var journal: URL { side.appendingPathComponent("record.json") }
    private var original: URL { project.appendingPathComponent("delete.txt") }
    private var before: URL { base.appendingPathComponent("expected.txt") }
    private var deletion: WorkspaceDirectory.Edit { .init(path: "delete.txt", before: before, after: nil) }

    override func setUpWithError() throws {
        base = files.temporaryDirectory.appendingPathComponent("airoom-deletion-\(UUID())", isDirectory: true)
        try files.createDirectory(at: project, withIntermediateDirectories: true)
        try files.createDirectory(at: side, withIntermediateDirectories: true)
        for file in [original, before] { try Data("old".utf8).write(to: file) }
        _ = try stream(original, write: true)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: original)
        try WindowsFileFixture.setAttributes(original, readOnly: false, hidden: true)
    }

    override func tearDownWithError() throws { if let base { try WorkspaceCopies().remove(base) } }

    /// Foundation treats a colon specially. Exercise the actual second stream.
    private func stream(_ file: URL, write: Bool = false) throws -> UInt8 {
        let name = PathRules.windows.native(file.path) + ":sample"
        let raw = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, write ? DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ), 0, nil,
                        write ? DWORD(CREATE_NEW) : DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let raw, raw != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { CloseHandle(raw) }
        var byte: UInt8 = write ? 42 : 0
        var count: DWORD = 0
        let ok = write ? WriteFile(raw, &byte, 1, &count, nil) : ReadFile(raw, &byte, 1, &count, nil)
        guard ok, count == 1 else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return byte
    }

    private func checkOriginal(_ url: URL, id: WorkspaceIdentity, created: Date, rules: String) throws {
        let kept = try WorkspaceRoot.readRegularFile(url)
        XCTAssertEqual(kept.data, Data("old".utf8))
        XCTAssertEqual(kept.identity, id)
        XCTAssertEqual(try WindowsFileFixture.rules(of: url), rules)
        XCTAssertTrue(try WindowsFileFixture.isHidden(url))
        XCTAssertEqual(try files.attributesOfItem(atPath: url.path)[.creationDate] as? Date, created)
        XCTAssertEqual(try stream(url), 42)
    }

    func testSecondFileInUseRollsBackTheExactDeletedEntry() throws {
        let id = try WorkspaceRoot.readRegularFile(original).identity
        let created = try XCTUnwrap(files.attributesOfItem(atPath: original.path)[.creationDate] as? Date)
        let rules = try WindowsFileFixture.rules(of: original)
        let last = project.appendingPathComponent("z.txt")
        let replacement = base.appendingPathComponent("after.txt")
        try Data("old".utf8).write(to: last)
        try Data("new".utf8).write(to: replacement)
        let release = try WindowsFileFixture.denyDeletion(of: last)
        defer { release() }
        let directory = try WorkspaceDirectory(project)
        XCTAssertThrowsError(try directory.transact([deletion, .init(path: "z.txt", before: before, after: replacement)], journal: journal))
        try checkOriginal(original, id: id, created: created, rules: rules)
        XCTAssertEqual(try Data(contentsOf: last), Data("old".utf8))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: side.path), [])
    }

    func testNewerFileWinsAndTheOldEntryIsReportedIntact() throws {
        let id = try WorkspaceRoot.readRegularFile(original).identity
        let created = try XCTUnwrap(files.attributesOfItem(atPath: original.path)[.creationDate] as? Date)
        let rules = try WindowsFileFixture.rules(of: original)
        let directory = try WorkspaceDirectory(project)
        var retained: URL?
        XCTAssertThrowsError(try directory.transact([deletion], journal: journal) {
            XCTAssertEqual(try self.files.contentsOfDirectory(atPath: self.project.path), [])
            try Data("newer".utf8).write(to: self.original, options: .withoutOverwriting)
            throw Stop.requested
        }) {
            guard case WorkspaceError.recoveryRequired(let path) = $0 else { return XCTFail("\($0)") }
            retained = URL(fileURLWithPath: path)
        }
        XCTAssertEqual(try Data(contentsOf: original), Data("newer".utf8))
        XCTAssertTrue(files.fileExists(atPath: journal.path))
        try checkOriginal(XCTUnwrap(retained), id: id, created: created, rules: rules)
    }

    func testCleanupLeavesAChangedOriginalAndItsExactLocation() throws {
        let directory = try WorkspaceDirectory(project)
        let id = try WorkspaceRoot.readRegularFile(original).identity
        var retained: URL?
        XCTAssertThrowsError(try directory.transact([deletion], journal: journal) {
            let names = try self.files.contentsOfDirectory(atPath: self.side.path).filter { $0 != self.journal.lastPathComponent }
            let file = self.side.appendingPathComponent(try XCTUnwrap(names.first))
            try WindowsFileFixture.setAttributes(file, readOnly: false, hidden: false)
            retained = file
        }) {
            guard case WorkspaceError.recoveryRequired(let path) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(retained?.path, path)
        }
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(XCTUnwrap(retained)).identity, id)
        XCTAssertTrue(files.fileExists(atPath: journal.path))
    }

    func testSuccessfulDeletionRemovesOnlyTheRetainedFile() throws {
        let directory = try WorkspaceDirectory(project)
        let other = side.appendingPathComponent(".airoom-retained-\(UUID())")
        try Data("other".utf8).write(to: other)
        try directory.transact([deletion], journal: journal) {
            XCTAssertFalse(self.files.fileExists(atPath: self.original.path))
        }
        XCTAssertFalse(files.fileExists(atPath: original.path))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: side.path), [other.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: other), Data("other".utf8))
    }
}
#endif
