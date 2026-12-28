#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import AIROOMTransport

/// The local link of the command and body tools, over a named pipe.
final class WindowsLinePipeTests: XCTestCase {
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Data] = []
        private let arrived = DispatchSemaphore(value: 0)
        func add(_ line: Data) { lock.withLock { items.append(line) }; arrived.signal() }
        func wait(_ count: Int, seconds: Double = 5) -> [Data] {
            let deadline = DispatchTime.now() + seconds
            for _ in 0..<count { guard arrived.wait(timeout: deadline) == .success else { break } }
            return lock.withLock { items }
        }
    }

    private func path() -> String { FileManager.default.temporaryDirectory.path + "/airoom-test-\(Foundation.UUID().uuidString).sock" }

    private func read(_ socket: LineSocket, limit: Int = 1_000_000) -> (lines: Lines, ended: DispatchSemaphore) {
        let lines = Lines(), ended = DispatchSemaphore(value: 0)
        Thread { socket.readLines(limit: limit) { lines.add($0) }; ended.signal() }.start()
        return (lines, ended)
    }

    private func echo(at path: String, ended: DispatchSemaphore? = nil) throws -> any LineSocketListening {
        let listener = try LocalListener.open(path)
        listener.acceptLoop { socket in
            Thread {
                socket.readLines { line in _ = socket.send(line) }
                ended?.signal()
            }.start()
        }
        return listener
    }

    func testLinesTravelBothWaysAtTheSameTime() throws {
        let path = path(), listener = try echo(at: path)
        defer { listener.close() }
        XCTAssertEqual(listener.path, path)
        let client = try XCTUnwrap(LineSocket.connect(to: path.uppercased()), "Either spelling of the path names the pipe.")
        defer { client.close() }
        let answers = read(client).lines
        Thread.sleep(forTimeInterval: 0.2) // a slow first line must not end the connection
        // Larger than the pipe's buffer, while the answers come back.
        let sent = (0..<30).map { Data(repeating: UInt8(48 + $0), count: 40_000) } + [Data("空白 🍵".utf8), Data()]
        for line in sent { XCTAssertTrue(client.send(line)) }
        XCTAssertEqual(answers.wait(sent.count), sent)
    }

    func testManyClientsAreServedAtOnce() throws {
        let path = path(), listener = try echo(at: path)
        defer { listener.close() }
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            guard let client = LineSocket.connect(to: path) else { return XCTFail("client \(index)") }
            let lines = read(client).lines
            XCTAssertTrue(client.send(Data("\(index)".utf8)))
            XCTAssertEqual(lines.wait(1), [Data("\(index)".utf8)])
            client.close()
        }
    }

    func testWhatWasSentBeforeClosingStillArrives() throws {
        let path = path(), listener = try LocalListener.open(path)
        defer { listener.close() }
        listener.acceptLoop { $0.send(Data("last words".utf8)); $0.close() }
        for _ in 0..<20 {
            let client = try XCTUnwrap(LineSocket.connect(to: path))
            let reading = read(client)
            XCTAssertEqual(reading.ended.wait(timeout: .now() + 3), .success)
            XCTAssertEqual(reading.lines.wait(1, seconds: 0), [Data("last words".utf8)])
        }
    }

    func testAnEndlessLineAndAStalledReaderAreCutOff() throws {
        let path = path(), listener = try LocalListener.open(path)
        defer { listener.close() }
        let held = Holder()
        listener.acceptLoop { held.keep($0) } // accepted, and never read
        let client = try XCTUnwrap(LineSocket.connect(to: path)), started = Date()
        XCTAssertFalse(client.send(Data(repeating: 1, count: 4_000_000)))
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        XCTAssertFalse(client.send(Data([1])), "The connection was given up.")

        let other = try XCTUnwrap(LineSocket.connect(to: path)), server = held.next()
        let reading = read(server, limit: 1_000)
        XCTAssertTrue(other.send(Data(repeating: 2, count: 1_000)))
        _ = other.send(Data(repeating: 3, count: 1_001))
        XCTAssertEqual(reading.ended.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(reading.lines.wait(1, seconds: 0).map(\.count), [1_000])
    }

    func testClosingWakesEveryoneAndFreesTheName() throws {
        let path = path()
        for _ in 0..<20 {
            let serverEnded = DispatchSemaphore(value: 0)
            let listener = try echo(at: path, ended: serverEnded)
            let client = try XCTUnwrap(LineSocket.connect(to: path)), reading = read(client)
            XCTAssertTrue(client.send(Data("x".utf8)))
            XCTAssertEqual(reading.lines.wait(1), [Data("x".utf8)])
            listener.close()
            listener.close()
            client.close()
            XCTAssertEqual(reading.ended.wait(timeout: .now() + 2), .success)
            // Accepted sockets have their own lifetime. Both ends must release
            // their handles before Windows can reuse a first-instance name.
            XCTAssertEqual(serverEnded.wait(timeout: .now() + 2), .success)
        }
        XCTAssertNil(LineSocket.connect(to: path))
    }

    func testIdleAcceptReleasesTheNameBeforeCloseReturns() throws {
        let path = path()
        for _ in 0..<20 {
            let listener = try LocalListener.open(path)
            listener.acceptLoop { _ in XCTFail("No client is expected.") }
            // Let the accept thread reach ConnectNamedPipe. No sleep or retry
            // between close and opening the next first instance.
            Sleep(2)
            listener.close()
        }
        try LocalListener.open(path).close()
    }

    func testListenerCanBeReleasedDuringIdleAccept() throws {
        let path = path()
        var listener: WindowsPipeListener? = try WindowsPipeListener(path: path)
        let previous = { [weak listener] in listener }
        listener?.acceptLoop { _ in XCTFail("No client is expected.") }
        Sleep(20)
        listener = nil
        defer { previous()?.close() }
        XCTAssertNil(previous(), "The idle accept thread must not retain its owner.")
        try LocalListener.open(path).close()
    }

    func testClosingFromAcceptCallbackDoesNotCloseTheAcceptedSocket() throws {
        let path = path(), listener = try LocalListener.open(path)
        let complete = DispatchSemaphore(value: 0)
        listener.acceptLoop { client in
            listener.close()
            XCTAssertTrue(client.send(Data("last".utf8)))
            client.close()
            complete.signal()
        }
        let client = try XCTUnwrap(LineSocket.connect(to: path))
        defer { client.close() }
        let reading = read(client)
        XCTAssertEqual(complete.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(reading.ended.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(reading.lines.wait(1, seconds: 0), [Data("last".utf8)])
        try LocalListener.open(path).close()
    }

    func testHandlesAreGivenBack() throws {
        func handles() -> DWORD { var count: DWORD = 0; GetProcessHandleCount(GetCurrentProcess(), &count); return count }
        func round() throws {
            let path = path()
            let listener = try echo(at: path)
            let client = try XCTUnwrap(LineSocket.connect(to: path)), reading = read(client)
            client.send(Data("x".utf8)); _ = reading.lines.wait(1)
            client.close(); listener.close()
            _ = reading.ended.wait(timeout: .now() + 2)
        }
        for _ in 0..<5 { try round() }
        Sleep(200)
        let before = handles()
        for _ in 0..<40 { try round() }
        // Swift 6.4's Thread keeps one handle for every thread that ever ran, and
        // a round has three. Only what comes on top of that is ours.
        let allowed = before + 40 * 3 + 10
        for _ in 0..<50 where handles() > allowed { Sleep(40) }
        XCTAssertLessThanOrEqual(handles(), allowed)
    }

    /// Compare the binary trustee with TokenUser. A local administrator may
    /// appear in SDDL as LA, and no account prefix can identify our own user.
    private func grantsCurrentAccount(_ acl: PACL) throws -> Bool {
        var raw: LPVOID?
        guard acl.pointee.AceCount == 1, GetAce(acl, 0, &raw), let raw,
              raw.assumingMemoryBound(to: ACE_HEADER.self).pointee.AceType == BYTE(ACCESS_ALLOWED_ACE_TYPE)
        else { return false }
        let offset = try XCTUnwrap(MemoryLayout<ACCESS_ALLOWED_ACE>.offset(of: \.SidStart))
        let trustee = raw.advanced(by: offset)
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        let info = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<TOKEN_USER>.alignment)
        defer { info.deallocate() }
        guard GetTokenInformation(token, TokenUser, info, size, &size) else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        return EqualSid(trustee, info.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid)
    }

    func testAGroupIsNeverThePipeOwnersSID() throws {
        var descriptor: PSECURITY_DESCRIPTOR?
        guard "D:P(A;;FA;;;BA)".withCString(encodedAs: UTF16.self, {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }), let descriptor else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { LocalFree(descriptor) }
        var present = WindowsBool(false), defaulted = WindowsBool(false), acl: PACL?
        XCTAssertTrue(GetSecurityDescriptorDacl(descriptor, &present, &acl, &defaulted))
        XCTAssertFalse(try grantsCurrentAccount(XCTUnwrap(acl)))
    }

    func testOnlyThisAccountOnThisComputerMayConnect() throws {
        let path = path(), listener = try echo(at: path)
        defer { listener.close() }
        XCTAssertThrowsError(try LocalListener.open(path), "Another program cannot stand in for a pipe that is there.")

        let name = "airoom-" + path.lowercased().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_").suffix(200)
        let handle = "\\\\.\\pipe\\\(name)".withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(READ_CONTROL), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        let pipe = try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle)
        defer { CloseHandle(pipe) }
        var descriptor: PSECURITY_DESCRIPTOR?, text: LPWSTR?, acl: PACL?
        XCTAssertEqual(GetSecurityInfo(pipe, SE_KERNEL_OBJECT, DWORD(DACL_SECURITY_INFORMATION), nil, nil, &acl, nil, &descriptor), DWORD(ERROR_SUCCESS))
        defer { LocalFree(descriptor) }
        XCTAssertTrue(ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, DWORD(SDDL_REVISION_1), DWORD(DACL_SECURITY_INFORMATION), &text, nil))
        defer { LocalFree(text) }
        let rules = String(decodingCString: try XCTUnwrap(text), as: UTF16.self)
        XCTAssertTrue(rules.hasPrefix("D:P(A;;FA;;;"), "Expected one protected full-access grant")
        XCTAssertTrue(try grantsCurrentAccount(XCTUnwrap(acl)), "Only the current user's SID may connect")

        // The same pipe asked for as if from the network.
        let remote = "\\\\localhost\\pipe\\\(name)".withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        XCTAssertEqual(remote, INVALID_HANDLE_VALUE)
        if let remote, remote != INVALID_HANDLE_VALUE { CloseHandle(remote) }
    }

    private final class Holder: @unchecked Sendable {
        private let lock = NSLock(), arrived = DispatchSemaphore(value: 0)
        private var sockets: [LineSocket] = []
        func keep(_ socket: LineSocket) { lock.withLock { sockets.append(socket) }; arrived.signal() }
        /// The most recent connection.
        func next() -> LineSocket { arrived.wait(); arrived.wait(); return lock.withLock { sockets.last! } }
    }
}
#endif
