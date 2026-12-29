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

    func testDeletingWithALongChildReportsWhereTheProjectCopyIsInEitherLanguage() async throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            var initial = ProjectStates.state(.discussion)
            initial.settings.language = language
            let id = ProjectStates.siteID
            let bench = try await ProjectBench(initial, key: id.uuidString)
            defer { bench.close() }
            let store = try HostBench.store(bench.data)
            let copies = store.projectJournal.copies(id)
            try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
            let name = copies.path.replacingOccurrences(of: "/", with: "\\")
            // Create one long subdirectory without changing the machine's long path setting.
            let child = "\\\\?\\" + name + "\\" + String(repeating: "a", count: max(1, 248 - name.utf16.count - 1))
            guard child.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) else {
                throw NSError(domain: "Win32", code: Int(GetLastError()))
            }
            defer { _ = child.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) } }
            for _ in 0..<2 {
                let note = try await bench.refused("delete", ["project": id.uuidString], code: "failed")
                XCTAssertTrue(note.contains(name), note)
                XCTAssertTrue(note.contains(language == .english ? "too long" : "路徑太長"), note)
                XCTAssertTrue(note.contains(language == .english ? "try again" : "重試"), note)
                XCTAssertTrue(bench.host.archive.projectFlows.contains { $0.id == id })
                XCTAssertTrue(try store.load().rooms.contains { $0.projectID == id })
                XCTAssertTrue(try store.projectJournal.pending(in: bench.host.archive).isEmpty)
                XCTAssertNotEqual(child.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }, DWORD(INVALID_FILE_ATTRIBUTES))
            }
        }
    }
}
#endif
