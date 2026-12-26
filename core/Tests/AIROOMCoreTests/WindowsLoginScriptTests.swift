#if os(Windows)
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

    func testOnlyTheCurrentAccountCanAccessTheScriptAndItsPrivateFolders() throws {
        let base = try scratch()
        let before = try WindowsFileFixture.rules(of: base)
        let login = base.appendingPathComponent("本機登入", isDirectory: true)
        let executable = base.appendingPathComponent("claude.exe")
        let script = try LoginScript.write(agent: .claude, executable: executable, in: login)
        let expected = "D:P(A;;FA;;;\(try user()))"
        for part in [login, script.deletingLastPathComponent(), script] {
            // Keep account identifiers out of failure output.
            XCTAssertTrue(try WindowsFileFixture.rules(of: part) == expected, "Expected a single protected user grant")
        }
        XCTAssertEqual(try String(contentsOf: script, encoding: .utf8),
                       try LoginScript.contents(agent: .claude, executable: executable))
        XCTAssertTrue(try WindowsFileFixture.rules(of: base) == before, "Parent permissions changed")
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
