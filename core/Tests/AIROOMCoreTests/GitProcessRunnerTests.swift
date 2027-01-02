import Foundation
#if os(Windows)
import WinSDK
#endif
import XCTest
@testable import AIROOMCore

final class GitProcessRunnerTests: XCTestCase {
    func testTimeoutIncludesTheOutputPipesAfterTheMainProcessExits() throws {
        try assertTimeoutStopsChild("""
            /bin/sleep 15 &
            printf '%s\\n' "$!" > child-pid
            exit 0
            """)
    }

    func testTimeoutForcesAnUnresponsiveChildToExit() throws {
        try assertTimeoutStopsChild("""
            /bin/sh -c 'trap "" TERM; echo "$$" > child-pid; exec /bin/sleep 15' &
            while [ ! -s child-pid ]; do /bin/sleep 0.02; done
            exit 0
            """)
    }

    func testTimedOutCommitLetsGitCleanItsIndexLock() throws {
        let editor = try makeRunner(script: """
            test -f .git/index.lock || exit 4
            printf 'ready\\n' > editor-started
            exec /bin/sleep 15
            """).executable
        let directory = editor.deletingLastPathComponent()
        let file = directory.appendingPathComponent("notes.txt")
        let normalGit = GitProcessRunner(timeout: 5)
        let config = ["-c", "user.name=Fixture", "-c", "user.email=fixture@localhost",
                      "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"]
        XCTAssertTrue(try normalGit.run(config + ["init", "--quiet"], in: directory, input: nil).succeeded)
        try Data("Initial text\n".utf8).write(to: file)
        XCTAssertTrue(try normalGit.run(config + ["add", "notes.txt"], in: directory, input: nil).succeeded)
        XCTAssertTrue(try normalGit.run(config + ["commit", "--quiet", "-m", "Initial fixture"],
                                        in: directory, input: nil).succeeded)
        try Data("Updated text\n".utf8).write(to: file, options: .atomic)

        let commit = config + ["-c", "core.editor=./\(editor.lastPathComponent)", "commit", "--", "notes.txt"]
        XCTAssertThrowsError(try GitProcessRunner(timeout: 2).run(commit, in: directory, input: nil)) {
            XCTAssertEqual($0 as? GitRunError, .timedOut(commit))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("editor-started").path),
                      "Git must have reached the editor while it still held the lock.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git/index.lock").path))
        let retry = try normalGit.run(config + ["commit", "--quiet", "-m", "Retry fixture", "--", "notes.txt"],
                                      in: directory, input: nil)
        XCTAssertTrue(retry.succeeded, retry.stderr)
    }

    func testDrainsBothOutputsWhileSendingInput() throws {
        // Own both byte streams in one process. A diagnostic from sh, head
        // or cat would otherwise be indistinguishable from Git's own stderr.
        let runner = try installRunner("""
            #!/usr/bin/python3 -I
            import sys
            sys.stderr.buffer.write(bytes(262144))
            sys.stderr.buffer.flush()
            sys.stdout.buffer.write(sys.stdin.buffer.read())
            sys.exit(7)
            """, timeout: 5)
        let input = Data(repeating: 97, count: 512 * 1024)
        let result = try runner.run([], in: runner.executable.deletingLastPathComponent(), input: input)
        XCTAssertEqual(result.status, 7)
        XCTAssertEqual(result.stdout, input)
        XCTAssertEqual(result.stderr.utf8.count, 262_144)
        XCTAssertTrue(result.stderr.utf8.allSatisfy { $0 == 0 }, "A byte on the error pipe changed")
    }

    func testExitBeforeReadingInputKeepsTheProcessResult() throws {
        let runner = try makeRunner(script: "printf 'done'; exit 4")
        let result = try runner.run([], in: runner.executable.deletingLastPathComponent(),
                                    input: Data(count: 512 * 1024))
        XCTAssertEqual(result.status, 4)
        XCTAssertEqual(result.output, "done")
    }

    /// The timeout clock starts before the fixture launches, so it must leave room for the
    /// fixture and its child to start on a busy machine (a full test run once took over 1 s);
    /// otherwise the run times out before the child exists and the test checks nothing.
    private static let childTimeout: TimeInterval = 3

    private func assertTimeoutStopsChild(_ script: String) throws {
        let runner = try makeRunner(script: script, timeout: Self.childTimeout)
        let directory = runner.executable.deletingLastPathComponent()
        let start = ContinuousClock.now
        XCTAssertThrowsError(try runner.run([], in: directory, input: nil)) {
            XCTAssertEqual($0 as? GitRunError, .timedOut([]))
        }
        // The timeout, one second of grace before SIGKILL, and a second to spare.
        XCTAssertLessThan(start.duration(to: .now), .seconds(Self.childTimeout + 2))

        let pidFile = directory.appendingPathComponent("child-pid")
        guard FileManager.default.fileExists(atPath: pidFile.path) else {
            return XCTFail("The fixture did not start its child within \(Self.childTimeout) s, so the timeout was not tested.")
        }
        let pidText = try String(contentsOf: pidFile, encoding: .utf8)
        let child = try XCTUnwrap(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
        let deadline = ContinuousClock.now + .seconds(1)
        while Self.isAlive(child), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertFalse(Self.isAlive(child), "The run left its child alive after timing out.")
    }

    private func makeRunner(script: String, timeout: TimeInterval = 5) throws -> GitProcessRunner {
        var script = "#!/bin/sh\n" + script + "\n"
        #if os(Windows)
        // The shell numbers its processes itself, and gives a new one on exec.
        for (own, windows) in [("\"$!\"", "\"$(cat /proc/$!/winpid)\""), ("\"$$\"", "\"$(cat /proc/$$/winpid)\""), ("exec /bin/sleep", "/bin/sleep")] {
            script = script.replacingOccurrences(of: own, with: windows)
        }
        #endif
        return try installRunner(script, timeout: timeout)
    }

    private func installRunner(_ script: String, timeout: TimeInterval) throws -> GitProcessRunner {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let executable = try TestProgram.install(script, at: directory.appendingPathComponent("fixture"))
        return GitProcessRunner(executable: executable, timeout: timeout)
    }

    private static func isAlive(_ pid: Int32) -> Bool {
        #if os(Linux)
        // A container's PID 1 can leave a terminated orphan awaiting reaping.
        if let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
           let endOfName = stat.lastIndex(of: ")"), stat[stat.index(after: endOfName)...].hasPrefix(" Z ") {
            return false
        }
        #endif
        #if os(Windows)
        guard let handle = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(bitPattern: pid)) else {
            return GetLastError() != ERROR_INVALID_PARAMETER
        }
        defer { CloseHandle(handle) }
        return WaitForSingleObject(handle, 0) != WAIT_OBJECT_0
        #else
        return kill(pid, 0) == 0 || errno != ESRCH
        #endif
    }
}
