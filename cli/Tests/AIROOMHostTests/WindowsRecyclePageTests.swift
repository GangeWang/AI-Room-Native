#if os(Windows)
@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import WinSDK
import XCTest

@MainActor
final class WindowsRecyclePageTests: XCTestCase {
    static func watch(_ folder: URL) throws -> () -> Void {
        let handle = folder.path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return { CloseHandle(handle) }
    }

    static func addOversizedOutput(in work: URL) throws -> () -> Void {
        let build = work.appendingPathComponent(".build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        let name = build.path.replacingOccurrences(of: "/", with: "\\")
        let child = "\\\\?\\" + name + "\\" + String(repeating: "x", count: max(1, 262 - name.utf16.count - 1))
        guard child.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        return { _ = child.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) } }
    }

    static func hold(_ file: URL) throws -> () -> Void {
        let name = file.path.replacingOccurrences(of: "/", with: "\\")
        let handle = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return { CloseHandle(handle) }
    }

    func testBusyProjectWithALongChildCanBeRetriedAndRecoveredInEitherLanguage() async throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            var initial = ProjectStates.state(.discussion)
            initial.settings.language = language
            let id = ProjectStates.siteID
            let bench = try await ProjectBench(initial, key: id.uuidString)
            defer { bench.close() }
            let store = try HostBench.store(bench.data)
            let copies = try WorkspacePaths.project(store.root, id, create: true)
            try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
            let name = copies.path.replacingOccurrences(of: "/", with: "\\")
            let noteFile = copies.appendingPathComponent("z-note")
            try Data([1, 2, 3]).write(to: noteFile)
            // A long child must neither mask a reader nor block a later retry.
            let child = "\\\\?\\" + name + "\\" + String(repeating: "a", count: max(1, 262 - name.utf16.count - 1))
            guard child.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) else {
                throw NSError(domain: "Win32", code: Int(GetLastError()))
            }
            defer { _ = child.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) } }
            for _ in 0..<2 {
                let release = try Self.hold(noteFile)
                defer { release() }
                let note = try await bench.refused("delete", ["project": id.uuidString], code: "failed")
                XCTAssertTrue(note.contains(name), note)
                XCTAssertTrue(note.contains(language == .english ? "in use" : "使用"), note)
                XCTAssertTrue(note.contains(language == .english ? "try again" : "重試"), note)
                XCTAssertTrue(bench.host.archive.projectFlows.contains { $0.id == id })
                XCTAssertTrue(try store.load().rooms.contains { $0.projectID == id })
                XCTAssertTrue(try store.projectJournal.pending(in: bench.host.archive).isEmpty)
                XCTAssertNotEqual(child.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }, DWORD(INVALID_FILE_ATTRIBUTES))
            }
            try await bench.project("delete", ["project": id.uuidString])
            XCTAssertFalse(try store.load().projectFlows.contains { $0.id == id })
            XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path))
            XCTAssertTrue(try store.projectJournal.pending(in: bench.host.archive).isEmpty)
            let reply = try await bench.call("settings.recycleList")
            let items = try XCTUnwrap(reply as? [[String: Any]])
            let project = try XCTUnwrap(items.first { $0["path"] as? String == name })
            let token = try XCTUnwrap(project["id"] as? String)
            try await bench.call("settings.recycleRestore", ["id": token])
            try await bench.call("projects.lookForInterrupted")
            XCTAssertEqual(try store.projectJournal.pending(in: bench.host.archive).first?.copies?.path, copies.path)
            try await bench.call("projects.recover", ["project": id.uuidString])
            let restored = try store.load()
            XCTAssertTrue(restored.projectFlows.contains { $0.id == id && $0.paused })
            XCTAssertTrue(restored.rooms.contains { $0.projectID == id })
            XCTAssertTrue(restored.projectFlows.contains { $0.id == ProjectStates.menuID })
            XCTAssertEqual(try Data(contentsOf: noteFile), Data([1, 2, 3]))
            XCTAssertNotEqual(child.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }, DWORD(INVALID_FILE_ATTRIBUTES))
        }
    }
}
#endif
