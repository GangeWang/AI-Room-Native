import AIROOMCore
import AIROOMIdentity
import Foundation
import XCTest

@MainActor
final class ProjectDeletionNoticeTests: XCTestCase {
    private let fm = FileManager.default

    private struct Archive {
        let folder: URL
        let files: [String: Data]
        var size: Int { files.values.reduce(0) { $0 + $1.count } }
        var path: String {
            #if os(Windows)
            folder.path.replacingOccurrences(of: "/", with: "\\")
            #else
            folder.path
            #endif
        }

        func check() throws {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), files.keys.sorted())
            for (name, bytes) in files {
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), bytes)
            }
        }
    }

    private func save(_ project: UUID, in bench: ProjectBench, complete: Bool = true) throws -> Archive {
        let folder = bench.data.appendingPathComponent("round-recovery/\(UUID())", isDirectory: true)
        let index = """
        {"project":"\(project)","round":"\(UUID())","files":[{"path":"private.txt","saved":"before-0"}]}
        """
        var files = ["files.json": Data(index.utf8), "before-0": Data("draft 🍵".utf8)]
        if complete { files["complete"] = Data(repeating: 7, count: 32) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, bytes) in files { try bytes.write(to: folder.appendingPathComponent(name)) }
        return Archive(folder: folder, files: files)
    }

    private func notice(_ bench: ProjectBench, _ id: UUID) async throws -> String {
        let reply = try await bench.call("projects.deletionNotice", ["project": id.uuidString])
        let text = try XCTUnwrap(reply as? String)
        // The private temporary directory may be addressed through /var
        // on one side and /private/var on the other.
        #if os(macOS)
        return text.replacingOccurrences(of: try HostBench.canonicalTestPath(bench.data.path), with: bench.data.path)
        #else
        return text
        #endif
    }

    func testOnlyTheRequestedProjectIsListedAndCancellationAndDeletionKeepEveryBackup() async throws {
        let id = ProjectStates.siteID, otherID = ProjectStates.menuID
        let bench = try await ProjectBench(ProjectStates.state(.discussion), key: otherID.uuidString)
        defer { bench.close() }
        let foreign = try save(otherID, in: bench)
        let none = try await notice(bench, id)
        XCTAssertEqual(none, "")
        let first = try save(id, in: bench)
        let second = try save(id, in: bench, complete: false)
        let total = first.size + second.size
        for language in [InterfaceLanguage.zhTW, .english] {
            try await bench.call("settings.setLanguage", ["value": language.rawValue])
            let text = try await notice(bench, id)
            let english = language == .english
            XCTAssertTrue(text.contains(english ? "will remain after deletion" : "刪除後仍會保留"), text)
            XCTAssertTrue(text.contains(english ? "Total file size is \(total) bytes" : "檔案合計 \(total) 位元組"), text)
            let parts = text.components(separatedBy: "\n\n")
            XCTAssertTrue(parts.contains("\(first.path)\n\(first.size) " + (english ? "bytes" : "位元組")), text)
            let unfinished = english ? "bytes · Backup may be incomplete" : "位元組 · 無法確認備份是否完成"
            XCTAssertTrue(parts.contains("\(second.path)\n\(second.size) " + unfinished), text)
            XCTAssertFalse(text.contains(foreign.folder.lastPathComponent), text)
            XCTAssertFalse(text.contains("private.txt"), text)
            XCTAssertFalse(text.contains("draft"), text)
            // Cancel does not send a second command.
            XCTAssertEqual(bench.host.archive.projectFlows.map(\.id), [id, otherID])
            for item in [first, second, foreign] { try item.check() }
        }
        try await bench.call("projects.delete", ["project": id.uuidString])
        XCTAssertEqual(bench.host.archive.projectFlows.map(\.id), [otherID])
        for item in [first, second, foreign] { try item.check() }
        let other = try await notice(bench, otherID)
        XCTAssertTrue(other.contains(foreign.path))
        XCTAssertFalse(other.contains(first.folder.lastPathComponent))
        XCTAssertFalse(other.contains(second.folder.lastPathComponent))
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }

    func testUnknownOwnershipAndUnreadableSizesNeverDisplayAnExactTotalOrForeignPath() async throws {
        let id = ProjectStates.siteID
        let bench = try await ProjectBench(ProjectStates.state(.discussion), key: id.uuidString)
        defer { bench.close() }
        try await bench.call("settings.setLanguage", ["value": "en"])
        let invalid = try save(ProjectStates.menuID, in: bench)
        try Data("{".utf8).write(to: invalid.folder.appendingPathComponent("files.json"))
        let unverified = try await notice(bench, id)
        XCTAssertTrue(unverified.contains("Could not verify"), unverified)
        XCTAssertTrue(unverified.contains("round-recovery"), unverified)
        XCTAssertFalse(unverified.contains(invalid.folder.lastPathComponent))
        XCTAssertFalse(unverified.contains("0 bytes"))
        let known = try save(id, in: bench)
        let incomplete = try await notice(bench, id)
        XCTAssertTrue(incomplete.contains("The list may be incomplete"), incomplete)
        XCTAssertTrue(incomplete.contains("Total file size is unknown"), incomplete)
        XCTAssertTrue(incomplete.contains("\(known.path)\n\(known.size) bytes"), incomplete)
        XCTAssertFalse(incomplete.contains(invalid.folder.lastPathComponent))
        try invalid.files["files.json"]?.write(to: invalid.folder.appendingPathComponent("files.json"))
        let unmeasurable = try save(id, in: bench)
        try fm.createDirectory(at: unmeasurable.folder.appendingPathComponent("unexpected"), withIntermediateDirectories: false)
        let partial = try await notice(bench, id)
        XCTAssertTrue(partial.contains("Total file size is unknown"), partial)
        XCTAssertTrue(partial.contains("\(unmeasurable.path)\nFile size unknown"), partial)
        XCTAssertTrue(partial.contains("\(known.path)\n\(known.size) bytes"), partial)
        XCTAssertFalse(partial.contains("The list may be incomplete"))
        XCTAssertFalse(partial.contains(invalid.folder.lastPathComponent))
        try known.check()
        try invalid.check()
    }

    func testTheQueryRejectsUnknownProjectsAndPendingWrites() async throws {
        let fixture = try await ProjectWriteFixture()
        defer { fixture.close() }
        let before = try Data(contentsOf: fixture.journal)
        try await fixture.bench.refused("deletionNotice", ["project": UUID().uuidString], code: "noSuchProject")
        try await fixture.bench.refused("deletionNotice", code: "pendingWrite")
        XCTAssertEqual(try Data(contentsOf: fixture.journal), before)
    }
}
