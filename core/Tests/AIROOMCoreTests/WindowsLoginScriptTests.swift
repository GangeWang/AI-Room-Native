#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

final class WindowsLoginScriptTests: XCTestCase {
    private let file = LoginFile(name: "claude-login.cmd", contents: "@rem fixture\r\n")
    private let fm = FileManager.default

    private func scratch() throws -> URL {
        let base = fm.temporaryDirectory.appendingPathComponent("airoom-login-test-\(Foundation.UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }

    /// The user running the test, not an assumed name, domain or group.
    private func user() throws -> String {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { buffer.deallocate() }
        var sid: LPWSTR?
        guard size > 0, GetTokenInformation(token, TokenUser, buffer, size, &size),
              ConvertSidToStringSidW(buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &sid), let sid else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        defer { LocalFree(sid) }
        return String(decodingCString: sid, as: UTF16.self)
    }

    /// Windows can abbreviate a trustee (including a local Administrator)
    /// in SDDL. Compare the numeric SID with TokenUser, never a name or prefix.
    private func protectedUser(in rules: String) throws -> String? {
        let prefix = "D:P(A;;FA;;;"
        guard rules.hasPrefix(prefix), rules.hasSuffix(")") else { return nil }
        let name = String(rules.dropFirst(prefix.count).dropLast())
        guard !name.isEmpty, !name.contains(where: { "();".contains($0) }) else { return nil }
        var sid: PSID?
        guard name.withCString(encodedAs: UTF16.self, { ConvertStringSidToSidW($0, &sid) }), let sid else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        defer { LocalFree(sid) }
        var numeric: LPWSTR?
        guard ConvertSidToStringSidW(sid, &numeric), let numeric else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        defer { LocalFree(numeric) }
        return String(decodingCString: numeric, as: UTF16.self)
    }

    func testOnlyOneProtectedFullAccessGrantToTheSameSIDCounts() throws {
        XCTAssertEqual(try protectedUser(in: "D:P(A;;FA;;;SY)"), "S-1-5-18")
        XCTAssertEqual(try protectedUser(in: "D:P(A;;FA;;;S-1-5-18)"), "S-1-5-18")
        XCTAssertNotEqual(try protectedUser(in: "D:P(A;;FA;;;BA)"), "S-1-5-18")
        XCTAssertNil(try protectedUser(in: "D:P(A;;FA;;;SY)(A;;FA;;;BA)"))
        XCTAssertNil(try protectedUser(in: "D:(A;;FA;;;SY)"))
        XCTAssertNil(try protectedUser(in: "D:P(A;;FR;;;SY)"))
    }

    func testOnlyTheCurrentAccountCanAccessTheScriptAndItsPrivateFolders() throws {
        let base = try scratch()
        let before = try WindowsFileFixture.rules(of: base)
        let login = base.appendingPathComponent("本機登入", isDirectory: true)
        let executable = base.appendingPathComponent("claude.exe")
        let script = try LoginScript.write(agent: .claude, executable: executable, in: login)
        let expected = try user()
        for part in [login, script.deletingLastPathComponent(), script] {
            // Keep account identifiers out of failure output.
            XCTAssertTrue(try protectedUser(in: WindowsFileFixture.rules(of: part)) == expected, "Expected a single protected user grant")
        }
        XCTAssertEqual(try String(contentsOf: script, encoding: .utf8),
                       try LoginScript.contents(agent: .claude, executable: executable))
        XCTAssertTrue(try WindowsFileFixture.rules(of: base) == before, "Parent permissions changed")
    }

    /// Request delete access without moving anything. A sharing violation
    /// distinguishes a live directory handle from an ACL denying access.
    private func deleteAccess(to folder: URL) -> DWORD {
        PathRules.windows.native(folder.path).withCString(encodedAs: UTF16.self) {
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
            let flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            guard let handle = CreateFileW($0, DWORD(DELETE), share, nil, DWORD(OPEN_EXISTING), flags, nil),
                  handle != INVALID_HANDLE_VALUE else { return GetLastError() }
            CloseHandle(handle)
            return DWORD(ERROR_SUCCESS)
        }
    }

    func testOnlyTheDesignatedLoginRootStaysPinnedForTheWritersLifetime() throws {
        let base = try scratch()
        let login = base.appendingPathComponent("登入", isDirectory: true)
        let other = base.appendingPathComponent("other", isDirectory: true)
        try withExtendedLifetime(WindowsPrivateFiles(retaining: login)) { files in
            _ = try WindowsLoginScript.write(file, in: other, files: files)
            XCTAssertEqual(deleteAccess(to: other), DWORD(ERROR_SUCCESS))
            for _ in 0..<2 {
                let request = Foundation.UUID()
                let url = try WindowsLoginScript.write(file, in: login, request: request, files: files)
                let directory = url.deletingLastPathComponent()
                XCTAssertEqual(directory.lastPathComponent, request.uuidString)
                XCTAssertEqual(url.lastPathComponent, file.name)
                XCTAssertEqual(try Data(contentsOf: url), Data(file.contents.utf8))
                XCTAssertEqual(deleteAccess(to: login), DWORD(ERROR_SHARING_VIOLATION))
                XCTAssertEqual(deleteAccess(to: directory), DWORD(ERROR_SUCCESS))
                XCTAssertEqual(deleteAccess(to: base), DWORD(ERROR_SUCCESS))
            }
        }
        XCTAssertEqual(deleteAccess(to: login), DWORD(ERROR_SUCCESS))
        try fm.moveItem(at: login, to: base.appendingPathComponent("released"))
    }

    func testPinnedRootPermissionsAreCheckedAgainBeforeEachRequest() throws {
        let login = try scratch().appendingPathComponent("login", isDirectory: true)
        let files = WindowsPrivateFiles(retaining: login)
        let first = try WindowsLoginScript.write(file, in: login, files: files)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;OW)", on: login)
        let changed = try WindowsFileFixture.rules(of: login)
        let next = Foundation.UUID()
        XCTAssertThrowsError(try WindowsLoginScript.write(file, in: login, request: next, files: files)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertFalse(fm.fileExists(atPath: login.appendingPathComponent(next.uuidString).path))
        XCTAssertTrue(try WindowsFileFixture.rules(of: login) == changed, "The writer must not repair an existing ACL")
        XCTAssertEqual(try Data(contentsOf: first), Data(file.contents.utf8))
    }

    func testCollidingRequestNeverReplacesAnExistingFile() throws {
        let login = try scratch().appendingPathComponent("login", isDirectory: true)
        let id = Foundation.UUID()
        let script = try WindowsLoginScript.write(file, in: login, request: id)
        let contents = try Data(contentsOf: script)
        let permissions = try WindowsFileFixture.rules(of: script)
        let other = LoginFile(name: file.name, contents: "@rem another request\r\n")
        XCTAssertThrowsError(try WindowsLoginScript.write(other, in: login, request: id))
        // Even an unused name must not be written into an earlier request.
        let anotherName = LoginFile(name: "codex-login.cmd", contents: "@rem unused name\r\n")
        XCTAssertThrowsError(try WindowsLoginScript.write(anotherName, in: login, request: id))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: script.deletingLastPathComponent().path), [file.name])
        XCTAssertEqual(try Data(contentsOf: script), contents)
        XCTAssertTrue(try WindowsFileFixture.rules(of: script) == permissions, "First script permissions changed")
        let next = try WindowsLoginScript.write(other, in: login)
        XCTAssertNotEqual(script, next)
        XCTAssertEqual(try String(contentsOf: next, encoding: .utf8), other.contents)
    }

    func testExistingFolderAndFileAreNeverRepermissioned() throws {
        let login = try scratch().appendingPathComponent("existing", isDirectory: true)
        try fm.createDirectory(at: login, withIntermediateDirectories: false)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;OW)", on: login)
        let content = Data("pre-existing".utf8)
        let existing = login.appendingPathComponent(file.name)
        try content.write(to: existing)
        let before = try WindowsFileFixture.rules(of: login)
        let beforeFile = try WindowsFileFixture.rules(of: existing)
        XCTAssertThrowsError(try WindowsLoginScript.write(file, in: login))
        XCTAssertTrue(try WindowsFileFixture.rules(of: login) == before, "Existing directory permissions changed")
        XCTAssertTrue(try WindowsFileFixture.rules(of: existing) == beforeFile, "Existing file permissions changed")
        XCTAssertEqual(try Data(contentsOf: existing), content)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: login.path), [file.name])
    }

    func testJunctionAtOrAboveTheFolderCannotRedirectLogin() throws {
        let base = try scratch()
        let target = base.appendingPathComponent("real", isDirectory: true)
        let link = base.appendingPathComponent("link", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let before = try WindowsFileFixture.rules(of: target)
        try WindowsFileFixture.junction(at: link, to: target)
        XCTAssertThrowsError(try WindowsLoginScript.write(file, in: link))
        XCTAssertThrowsError(try WindowsLoginScript.write(file, in: link.appendingPathComponent("new", isDirectory: true)))
        let login = base.appendingPathComponent("safe", isDirectory: true)
        _ = try WindowsLoginScript.write(file, in: login)
        let request = Foundation.UUID()
        try WindowsFileFixture.junction(at: login.appendingPathComponent(request.uuidString), to: target)
        XCTAssertThrowsError(try WindowsLoginScript.write(file, in: login, request: request))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: target.path), [])
        XCTAssertTrue(try WindowsFileFixture.rules(of: target) == before, "Link target permissions changed")
    }

    func testInvalidFileNamesCannotCreateAnything() throws {
        let base = try scratch()
        for name in ["../escape.cmd", "sub\\escape.cmd", "a.cmd:stream", "NUL.cmd", "a.cmd."] {
            XCTAssertThrowsError(try WindowsLoginScript.write(LoginFile(name: name, contents: "fixture"),
                                                              in: base.appendingPathComponent("login")))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path), [])
    }
}
#endif
