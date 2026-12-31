#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import AIROOMProcesses

/// Children started with the Windows calls. The programs are part of Windows.
final class WindowsProcessTests: XCTestCase {
    private let system = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:/Windows") + "/System32", isDirectory: true)
    private var folder: URL { FileManager.default.temporaryDirectory }

    private func cmd(_ line: String, environment: [String: String]? = nil, in directory: URL? = nil) -> ChildProcess {
        ChildProcess(executable: system.appendingPathComponent("cmd.exe"), arguments: ["/d", "/c", line], directory: directory, environment: environment)
    }

    private func powershell(_ script: String) -> ChildProcess {
        ChildProcess(executable: system.appendingPathComponent("WindowsPowerShell/v1.0/powershell.exe"),
                     arguments: ["-NoProfile", "-NonInteractive", "-Command", script])
    }

    private static func isAlive(_ pid: DWORD) -> Bool {
        guard let handle = OpenProcess(DWORD(SYNCHRONIZE), false, pid) else { return GetLastError() != ERROR_INVALID_PARAMETER }
        defer { CloseHandle(handle) }
        return WaitForSingleObject(handle, 0) != WAIT_OBJECT_0
    }

    func testArgumentsReachTheChildUnchanged() throws {
        let arguments = ["plain", "", "two words", "tab\there", "say \"hi\"", "back\\slash\\", "a\\\"b", "ends with \\ ", "空白 🍵 é", "%PATH%", "^&|<>", "*"]
        // Windows' own rules read the line back.
        let line = "x.exe " + arguments.map(WindowsProcess.quoted).joined(separator: " ")
        var count: Int32 = 0
        let read = try XCTUnwrap(line.withCString(encodedAs: UTF16.self) { CommandLineToArgvW($0, &count) })
        defer { LocalFree(read) }
        XCTAssertEqual((1..<Int(count)).map { String(decodingCString: read[$0]!, as: UTF16.self) }, arguments)
    }

    func testTheChildGetsExactlyTheGivenEnvironmentAndFolder() throws {
        let given = ["SystemRoot": system.deletingLastPathComponent().path.replacingOccurrences(of: "/", with: "\\"),
                     "zeta": "最後", "ALPHA": "a=b", "BAD\0NAME": "x"]
        let child = cmd("set & cd", environment: given, in: folder)
        var output = Data()
        XCTAssertEqual(try child.runReadingOutput(timeout: 10) { output.append($0) }, 0)
        // cmd writes in the console's code page, so only ASCII is compared.
        let lines = Set(String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init))
        XCTAssertTrue(lines.contains("ALPHA=a=b"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("zeta=") })
        XCTAssertFalse(lines.contains { $0.hasPrefix("USERNAME=") || $0.hasPrefix("BAD") })
        XCTAssertTrue(lines.contains { $0.caseInsensitiveCompare(folder.path.replacingOccurrences(of: "/", with: "\\")) == .orderedSame })
    }

    func testAReplyIsReadWhileTheChildIsStillRunning() throws {
        let child = powershell("[Console]::Out.Write('first'); [Console]::Out.Flush(); Start-Sleep 6")
        let output = child.output()
        try child.run()
        defer { child.stopAndWait() }
        var bytes = [UInt8](repeating: 0, count: 65_536)
        let count = ChildProcess.readAvailable(output, into: &bytes)
        XCTAssertEqual(String(decoding: bytes.prefix(max(0, count)), as: UTF8.self), "first")
        XCTAssertTrue(child.isRunning, "The text came before the child ended.")
    }

    func testLargeOutputOnBothChannelsIsDrainedAndTheStatusKept() throws {
        let child = powershell("$t = 'x' * 1048576; [Console]::Error.Write($t); [Console]::Out.Write($t); exit 7")
        let stdout = child.output(), stderr = child.errors()
        let ended = expectation(description: "exit")
        child.onExit { XCTAssertEqual($0, 7); ended.fulfill() }
        try child.run()
        var stream = ProcessOutput(stdout: stdout, stderr: stderr), output = 0, errors = 0
        let deadline = Date(timeIntervalSinceNow: 20)
        while Date() < deadline {
            guard let event = try stream.next(milliseconds: 200) else { continue }
            errors += event.errors.count
            if let data = event.output { if data.isEmpty { break }; output += data.count }
        }
        XCTAssertEqual([output, errors], [1_048_576, 1_048_576])
        wait(for: [ended], timeout: 5)
        XCTAssertEqual(child.terminationStatus, 7)
        XCTAssertFalse(child.isRunning)
    }

    func testAnExpiredDeadlineReturnsWithoutOutput() throws {
        let started = Date()
        XCTAssertNil(try powershell("Start-Sleep 20").runReadingOutput(timeout: 0.5) { _ in XCTFail("There is no output.") })
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    /// Foundation would leave the grandchild running.
    func testStoppingEndsWhatTheChildStarted() throws {
        for stop in [{ $0.terminate() }, { $0.stopAndWait() }] as [(ChildProcess) -> Void] {
            let child = powershell("$p = Start-Process -PassThru -WindowStyle Hidden ping -ArgumentList '-n 30 127.0.0.1'; [Console]::Out.Write($p.Id); [Console]::Out.Flush(); Start-Sleep 30")
            let output = child.output()
            try child.run()
            var bytes = [UInt8](repeating: 0, count: 64)
            let count = ChildProcess.readAvailable(output, into: &bytes)
            let grandchild = try XCTUnwrap(DWORD(String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)))
            XCTAssertTrue(Self.isAlive(grandchild))
            stop(child)
            child.waitUntilExit()
            let deadline = Date(timeIntervalSinceNow: 2)
            while Self.isAlive(grandchild), Date() < deadline { Sleep(10) }
            XCTAssertFalse(Self.isAlive(grandchild))
        }
    }

    /// A stop is a request first, as SIGTERM is: the child can finish its files.
    func testAStopLetsTheChildFinishItsWork() throws {
        let marker = folder.appendingPathComponent("airoom-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: marker) }
        let child = powershell("try { [Console]::Out.Write('ready'); [Console]::Out.Flush(); Start-Sleep 30 } finally { [IO.File]::WriteAllText('\(marker.path)', 'saved') }")
        let output = child.output()
        try child.run()
        var bytes = [UInt8](repeating: 0, count: 64)
        XCTAssertGreaterThan(ChildProcess.readAvailable(output, into: &bytes), 0)
        let started = Date()
        child.terminate()
        child.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.8, "It went by itself, not when its time was up.")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "saved")
    }

    func testAChildThatDoesNotListenIsEndedAfterTwoSeconds() throws {
        let shell = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:/Program Files") + "/Git/usr/bin/sh.exe")
        let child = ChildProcess(executable: shell, arguments: ["-c", "trap '' INT; echo ready; while :; do /usr/bin/sleep 0.05; done"])
        let output = child.output()
        try child.run()
        var bytes = [UInt8](repeating: 0, count: 64)
        XCTAssertGreaterThan(ChildProcess.readAvailable(output, into: &bytes), 0)
        let started = Date()
        child.terminate()
        child.terminate()
        XCTAssertEqual(output.readDataToEndOfFile(), Data())
        child.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    /// The signal reaches everyone at the console, this process included.
    func testStoppingManyChildrenAtOnceLeavesTheAppRunning() throws {
        // How long PowerShell takes to start is not part of this, so each child says when it has.
        func start() throws -> (child: ChildProcess, output: FileHandle) {
            let child = powershell("[Console]::Out.Write('ready'); [Console]::Out.Flush(); Start-Sleep 30"), output = child.output()
            try child.run()
            return (child, output)
        }
        func waitUntilReady(_ output: FileHandle) {
            var bytes = [UInt8](repeating: 0, count: 64)
            XCTAssertGreaterThan(ChildProcess.readAvailable(output, into: &bytes), 0)
        }
        let started = try (0..<12).map { _ in try start() }, children = started.map(\.child)
        for (_, output) in started { waitUntilReady(output) }
        DispatchQueue.concurrentPerform(iterations: children.count) { children[$0].terminate() }
        for child in children { child.waitUntilExit(); XCTAssertFalse(child.isRunning) }
        // A child started afterwards still hears it.
        let (late, output) = try start()
        waitUntilReady(output)
        let asked = Date()
        late.terminate()
        late.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(asked), 1.8, "It went by itself, not when its time was up.")
    }

    func testWhatAnEndedChildLeftBehindCanStillBeStopped() throws {
        let child = powershell("$p = Start-Process -PassThru -WindowStyle Hidden ping -ArgumentList '-n 30 127.0.0.1'; [Console]::Out.Write($p.Id)")
        let output = child.output()
        try child.run()
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = ChildProcess.readAvailable(output, into: &bytes)
        let grandchild = try XCTUnwrap(DWORD(String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)))
        child.waitUntilExit()
        XCTAssertTrue(Self.isAlive(grandchild))
        child.endJob()
        let deadline = Date(timeIntervalSinceNow: 2)
        while Self.isAlive(grandchild), Date() < deadline { Sleep(10) }
        XCTAssertFalse(Self.isAlive(grandchild))
        XCTAssertEqual(child.terminationStatus, 0, "The child itself ended well.")
    }

    func testStopRequestsAlsoReachDescendantsAfterTheLauncherExits() throws {
        let stops: [(ChildProcess) -> Void] = [{ $0.terminate() }, { $0.stopInBackground() }, { $0.stopAndWait() }]
        for stop in stops {
            let child = powershell("$p = Start-Process -PassThru -WindowStyle Hidden ping -ArgumentList '-n 30 127.0.0.1'; [Console]::Out.Write($p.Id)")
            let output = child.output()
            defer { child.endJob() }
            try child.run()
            var bytes = [UInt8](repeating: 0, count: 64)
            let count = ChildProcess.readAvailable(output, into: &bytes)
            let descendant = try XCTUnwrap(DWORD(String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)))
            child.waitUntilExit()
            XCTAssertFalse(child.isRunning)
            XCTAssertTrue(Self.isAlive(descendant))
            stop(child)
            let deadline = Date(timeIntervalSinceNow: 2)
            while Self.isAlive(descendant), Date() < deadline { Sleep(10) }
            XCTAssertFalse(Self.isAlive(descendant))
            XCTAssertEqual(child.terminationStatus, 0)
        }
    }

    /// The job closes with the object, so a crash of the app leaves nothing behind either.
    func testForgettingAChildEndsWhatItLeftRunning() throws {
        var grandchild: DWORD = 0
        try autoreleasepoolIfNeeded {
            let child = powershell("$p = Start-Process -PassThru -WindowStyle Hidden ping -ArgumentList '-n 30 127.0.0.1'; [Console]::Out.Write($p.Id)")
            let output = child.output()
            try child.run()
            var bytes = [UInt8](repeating: 0, count: 64)
            let count = ChildProcess.readAvailable(output, into: &bytes)
            grandchild = try XCTUnwrap(DWORD(String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)))
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, 0)
            XCTAssertTrue(Self.isAlive(grandchild), "The child ended by itself and left it.")
        }
        let deadline = Date(timeIntervalSinceNow: 3)
        while Self.isAlive(grandchild), Date() < deadline { Sleep(10) }
        XCTAssertFalse(Self.isAlive(grandchild))
    }

    private func autoreleasepoolIfNeeded(_ body: () throws -> Void) rethrows { try body() }

    /// A second child must not keep the first one's pipe open.
    func testAnotherChildDoesNotHoldThePipeOpen() throws {
        let first = cmd("echo done"), output = first.output(), input = first.input()
        let second = powershell("Start-Sleep 5")
        try second.run()
        try first.run()
        defer { second.stopAndWait() }
        try input.close()
        let started = Date()
        XCTAssertEqual(String(decoding: output.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "done")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertTrue(second.isRunning)
    }

    func testWhatCannotStartIsReportedAndLeavesNothingWaiting() throws {
        let script = folder.appendingPathComponent("airoom-\(UUID().uuidString).cmd")
        try Data("@echo off\r\necho %1\r\n".utf8).write(to: script)
        defer { try? FileManager.default.removeItem(at: script) }
        let missing = folder.appendingPathComponent("no-such-\(UUID().uuidString).exe")
        let long = ChildProcess(executable: system.appendingPathComponent("cmd.exe"), arguments: [String(repeating: "x", count: 40_000)])
        for child in [ChildProcess(executable: script, arguments: ["\"&calc&\""]), ChildProcess(executable: missing, arguments: []), long,
                      cmd("cd", in: folder.appendingPathComponent("no-such-folder-\(UUID().uuidString)"))] {
            let output = child.output()
            XCTAssertThrowsError(try child.run())
            XCTAssertFalse(child.isRunning)
            child.waitUntilExit()
            XCTAssertEqual(output.readDataToEndOfFile(), Data())
        }
    }
}
#endif
