import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif
import XCTest
@testable import AIROOMCore

final class AccountProbeTests: XCTestCase {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock {
            #if os(Windows)
            // A timed-out launcher can still have its executable open while stopping.
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                do {
                    try FileManager.default.removeItem(at: root)
                    return
                } catch {
                    guard ContinuousClock.now < deadline else { throw error }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
            }
            #else
            try FileManager.default.removeItem(at: root)
            #endif
        }
        return root
    }

    private func fixture(in root: URL, name: String = "probe.COM", body: String) throws -> URL {
        try TestProgram.install("#!/bin/sh\n\(body)\n", at: root.appendingPathComponent(name))
    }

    // The script addresses its files as "$0.txt" and "$0.pid". On Windows only
    // the launcher has the extra .exe extension.
    private func companion(of program: URL, _ suffix: String) -> URL {
        #if os(Windows)
        return program.deletingPathExtension().appendingPathExtension(suffix)
        #else
        return program.appendingPathExtension(suffix)
        #endif
    }

    func testExplicitHomeAndEnvironmentOnlyUseTheSameLocalSignInSource() throws {
        let home = try scratch(), other = try scratch()
        #if os(Windows)
        // This probe only inspects the local sign-in file. It needs no shell.
        let executable = home.appendingPathComponent("probe.COM")
        try Data().write(to: executable)
        #else
        let executable = try fixture(in: home, body: "exit 1")
        #endif
        let settings = NativeSettings(deepseekPath: executable.path)
        let folder = home.appendingPathComponent(".dsh", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(".credentials.yaml"))
        #if os(Windows)
        let variable = "USERPROFILE"
        #else
        let variable = "HOME"
        #endif
        func status(_ environmentHome: URL, _ explicit: URL) -> OfficialCLIStatus {
            OfficialCLIProbe.check(agent: .deepseek, settings: settings,
                                   environment: [variable: environmentHome.path], home: explicit.path)
        }
        XCTAssertEqual(status(other, home), .authenticated)
        XCTAssertEqual(status(home, other), .notLoggedIn)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .deepseek, settings: settings,
                                              environment: [variable: home.path]), .authenticated)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .deepseek, settings: settings,
                                              environment: [variable: other.path]), .notLoggedIn)
    }

    func testOrdinaryCLIEnvironmentStillHonoursTheSourceHome() {
        let executable = URL(fileURLWithPath: "/fixture/bin/command")
        let env = PrivacyGuard.cliEnvironment(from: ["HOME": "/source", "UNRELATED": "ignored"],
                                              executable: executable, home: "/fallback")
        XCTAssertEqual(env["HOME"], "/source")
        XCTAssertNil(env["UNRELATED"])
        XCTAssertEqual(PrivacyGuard.cliEnvironment(from: [:], executable: executable, home: "/fallback")["HOME"], "/fallback")
    }

    func testStatusRetainsOnlyTheInterpreterPrefix() {
        var report = AccountProbeOutput(listsModels: false)
        report.append(Data("Not logged in\n".utf8))
        for _ in 0..<64 { report.append(Data(repeating: 65, count: 8_192)) }
        XCTAssertEqual(report.retainedBytes, 64_000)
        XCTAssertEqual(report.status(exitCode: 0), .notLoggedIn)
    }

    func testCarriageReturnSeparatesAModelFromAnOversizedLine() {
        var report = AccountProbeOutput(listsModels: true)
        report.append(Data("model-id\t模型".utf8))
        report.append(Data([0x0D]))
        report.append(Data(repeating: 65, count: 64_001))
        XCTAssertEqual(report.status(exitCode: 0), .authenticated)
    }

    func testModelParsingSpansChunksAndIgnoresOversizedLineTails() {
        var report = AccountProbeOutput(listsModels: true)
        report.append(Data(repeating: 65, count: 64_000))
        XCTAssertEqual(report.retainedBytes, 64_000)
        report.append(Data("B".utf8))
        XCTAssertEqual(report.retainedBytes, 0)
        report.append(Data("tail\tNot a separate model\r\n".utf8))
        XCTAssertEqual(report.status(exitCode: 0), .notConfirmed)
        for byte in "progress\r\nmodel-id\t模型".utf8 { report.append(Data([byte])) }
        XCTAssertEqual(report.status(exitCode: 0), .authenticated)
        report.append(Data("\n".utf8))
        report.append(Data(repeating: 65, count: 100_000))
        XCTAssertEqual(report.retainedBytes, 0)
        XCTAssertEqual(report.status(exitCode: 0), .authenticated)
    }

    #if os(macOS) || os(Linux)
    // Each executable reports success only when HOME points at its own directory.
    private let homeCheck = #"""
    if [ "$HOME" = "${0%/*}" ]; then
        echo '{"loggedIn":true}'
    else
        echo '{"loggedIn":false}'
    fi
    """#

    func testProbeAndExecutionResolveTheSameHome() throws {
        let home = try scratch().resolvingSymlinksInPath()
        let override = try scratch().resolvingSymlinksInPath()
        let name = "probe-\(UUID().uuidString)"
        let cli = try fixture(in: home, name: name, body: homeCheck)
        let other = try fixture(in: override, name: name, body: #"echo '{"loggedIn":false}'"#)
        let settings = NativeSettings(claudePath: "~/\(name)")
        let environment = ["HOME": home.path]

        XCTAssertEqual(OfficialCLIProbe.check(agent: .claude, settings: settings, environment: environment),
                       .authenticated)
        XCTAssertEqual(try CommandPlan.resolveExecutable(agent: .claude, settings: settings,
                                                         environment: environment).path, cli.path)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .claude, settings: settings, environment: environment,
                                              home: override.path), .notLoggedIn)
        XCTAssertEqual(try CommandPlan.resolveExecutable(agent: .claude, settings: settings,
                                                         environment: environment, home: override.path).path, other.path)
        XCTAssertEqual(CLIHost.resolvedHome(nil, in: ["HOME": "relative"]), CLIHost.homeDirectory.path)
        XCTAssertEqual(CLIHost.resolvedHome(nil, in: [:]), CLIHost.homeDirectory.path)
    }

    func testProbeChoosesOneHomeForLookupAndChild() throws {
        let home = try scratch().resolvingSymlinksInPath(), other = try scratch()
        let cli = try fixture(in: home, body: homeCheck)
        let configured = NativeSettings(claudePath: cli.path)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .claude, settings: configured, home: home.path), .authenticated)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .claude, settings: configured,
                                              environment: ["HOME": home.path]), .authenticated)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .claude, settings: configured,
                                              environment: ["HOME": home.path], home: other.path), .notLoggedIn)
        let relative = NativeSettings(claudePath: "~/probe.COM")
        XCTAssertEqual(OfficialCLIProbe.check(agent: .claude, settings: relative, environment: ["HOME": other.path],
                                              home: home.path), .authenticated)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .claude, settings: relative,
                                              environment: ["HOME": home.path]), .authenticated)
    }

    @MainActor
    func testWorkstationUsesTheInjectedHomeWithInheritedAndConflictingEnvironments() async throws {
        let home = try scratch().resolvingSymlinksInPath(), other = try scratch()
        let settings = NativeSettings(claudePath: try fixture(in: home, body: homeCheck).path)
        let runner = FakeCLIRunner([:])
        let inherited = WorkstationServices(stage: { SilentStage() },
                                            broadcast: RecordingBroadcast(), home: home)
        XCTAssertEqual(inherited.accountProbe(.claude, settings), .authenticated)
        let environmentOnly = WorkstationServices(stage: { SilentStage() },
                                                  broadcast: RecordingBroadcast(), environment: ["HOME": home.path])
        XCTAssertEqual(environmentOnly.accountProbe(.claude, settings), .authenticated)
        for source in [[:], ["HOME": home.path], ["HOME": other.path], ["HOME": ""]] {
            let services = WorkstationServices(stage: { SilentStage() }, broadcast: RecordingBroadcast(),
                                               home: home, environment: source)
            XCTAssertEqual(services.accountProbe(.claude, settings), .authenticated)
        }
        XCTAssertTrue(runner.requests.isEmpty)
    }
    #endif

    private func models(_ data: Data, timeout: TimeInterval = 2) throws -> OfficialCLIStatus {
        let root = try scratch()
        // GNU cat can transfer a large file even when the parent is not reading.
        // Use ordinary writes on every platform, including Git for Windows.
        let cli = try fixture(in: root, body: #"exec /bin/dd if="$0.txt" bs=1024"#)
        try data.write(to: companion(of: cli, "txt"))
        return OfficialCLIProbe.check(agent: .antigravity, settings: NativeSettings(antigravityPath: cli.path),
                                      environment: [:], home: root.path, timeout: timeout)
    }

    func testShortAndLargeModelListsFinishBeforeTheDeadline() throws {
        let row = "gemini-3.8-flash-high\tGemini 3.8 Flash (High)\n"
        let data = Data(String(repeating: row, count: 6_000).utf8)
        XCTAssertEqual(data.count, 276_000)
        XCTAssertEqual(try models(Data(row.utf8)), .authenticated)
        XCTAssertEqual(try models(data), .authenticated)
        XCTAssertEqual(try models(Data(row.utf8)), .authenticated)
    }

    func testModelListsAcrossPipeBoundary() throws {
        // The two original hosts stalled just above 64 KiB. Other hosts may
        // have a different pipe capacity. All three sizes must work everywhere.
        let exact = Data(String(repeating: "model\tSynthetic\n", count: 4_096).utf8)
        let row = Data("gemini-3.8-flash-high\tGemini 3.8 Flash (High)\n".utf8)
        for (data, size) in [(exact, 65_536), (exact + Data([10]), 65_537), (exact + row, 65_582)] {
            XCTAssertEqual(data.count, size)
            XCTAssertEqual(Antigravity.status(modelsOutput: data), .authenticated)
            XCTAssertEqual(try models(data), .authenticated, "\(size) bytes")
        }
    }

    func testModelAfterLongProgressAndUnterminatedFinalLine() throws {
        let header = String(repeating: "Preparing models...\n", count: 18_000)
        XCTAssertEqual(try models(Data((header + "model-1\t最後一行").utf8)), .authenticated)
        XCTAssertEqual(try models(Data(header.utf8)), .notLoggedIn)
        XCTAssertEqual(try models(Data()), .notLoggedIn)
    }

    func testEmptyStatusAndNonzeroExitRetainTheirMeanings() throws {
        let home = try scratch()
        let cli = try fixture(in: home, body: "exit 2")
        let settings = NativeSettings(codexPath: cli.path)
        XCTAssertEqual(OfficialCLIProbe.check(agent: .codex, settings: settings, environment: [:]), .notConfirmed)
        _ = try fixture(in: home, body: "echo 'Not logged in'; exit 1")
        XCTAssertEqual(OfficialCLIProbe.check(agent: .codex, settings: settings, environment: [:]), .notLoggedIn)
    }

    func testDeadlineAppliesToSilenceAndToExitAfterClosingOutput() throws {
        for prefix in ["", "exec 1>&-\n", "printf 'model-1\\tReady\\n'\n"] {
            let root = try scratch()
            let cli = try fixture(in: root, body: prefix + "exec /bin/sleep 4")
            let start = ContinuousClock.now
            let status = OfficialCLIProbe.check(agent: .antigravity, settings: NativeSettings(antigravityPath: cli.path),
                                                environment: [:], home: root.path, timeout: 0.25)
            XCTAssertEqual(status, .timedOut)
            XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        }
    }

    func testAnExitedParentDoesNotWaitForeverForAnotherWriter() throws {
        let root = try scratch()
        let cli = try fixture(in: root, body: "/bin/sleep 2 >&1 &\nexit 0")
        let status = OfficialCLIProbe.check(agent: .claude, settings: NativeSettings(claudePath: cli.path),
                                            environment: [:], home: root.path, timeout: 0.25)
        XCTAssertEqual(status, .timedOut)
    }

    func testTimeoutReapsAChildThatIgnoresTermination() async throws {
        #if os(Windows)
        // MSYS assigns its own PIDs. Keep this shell alive while it waits for
        // sleep so the Windows PID in the file still identifies the same child.
        let body = #"""
        trap '' INT TERM
        cat /proc/$$/winpid > "$0.pid"
        /bin/sleep 60
        """#
        #else
        let body = #"""
        trap '' TERM
        echo $$ > "$0.pid"
        exec /bin/sleep 60
        """#
        #endif
        // The probe's limit also covers the child's start. A child that was stopped before it ignored the signal
        // proves nothing, so another one gets more time. The first one that was ready decides.
        var ready: String?
        for limit in [0.75, 3, 12] where ready == nil {
            let root = try scratch(), cli = try fixture(in: root, body: body), start = ContinuousClock.now
            let status = OfficialCLIProbe.check(agent: .codex, settings: NativeSettings(codexPath: cli.path),
                                                environment: [:], home: root.path, timeout: limit)
            XCTAssertEqual(status, .timedOut)
            XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(limit))
            let written = try? String(contentsOf: companion(of: cli, "pid"), encoding: .utf8)
            if let written, written.hasSuffix("\n") { ready = written }
        }
        let raw = try XCTUnwrap(ready, "No child was ready before its time was up.")
        #if os(Windows)
        let pid = try XCTUnwrap(DWORD(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        guard pid > 0 else { return XCTFail("The script did not report a valid Windows PID.") }
        guard let handle = OpenProcess(DWORD(SYNCHRONIZE), false, pid) else {
            // A PID that no longer exists is fine. Access denied is not proof of exit.
            XCTAssertEqual(GetLastError(), DWORD(ERROR_INVALID_PARAMETER))
            return
        }
        defer { CloseHandle(handle) }
        XCTAssertEqual(WaitForSingleObject(handle, 5_000), DWORD(WAIT_OBJECT_0),
                       "The synthetic command should have exited before its own minute of sleep ended.")
        #else
        let pid = try XCTUnwrap(Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        let limit = ContinuousClock.now + .seconds(5)
        while kill(pid, 0) == 0 && ContinuousClock.now < limit {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let alive = kill(pid, 0) == 0
        XCTAssertFalse(alive, "The synthetic command should have exited before its own minute of sleep ended.")
        #endif
    }
}
