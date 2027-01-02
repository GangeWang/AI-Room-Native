import Foundation
import XCTest
@testable import AIROOMProcesses

/// What the tests' own wait for a child does when the child does not get there.
final class ReadyChildrenTests: XCTestCase {
    /// Says each of `parts` by itself, then sleeps, or leaves with 3. With `file` it first waits for that one.
    /// The path goes in as a value: in the command itself a quote in it, as in the name O'Brien, would end the text.
    private func child(says parts: [String], stays: Bool = true, after file: URL? = nil) -> ChildProcess {
        var environment = ProcessInfo.processInfo.environment
        environment["AIROOM_TEST_MARKER"] = file?.path
        #if os(Windows)
        let system = URL(fileURLWithPath: (environment["SystemRoot"] ?? "C:/Windows") + "/System32", isDirectory: true)
        let wait = file == nil ? "" : "while (-not (Test-Path -LiteralPath $env:AIROOM_TEST_MARKER)) { Start-Sleep -Milliseconds 20 }; "
        let said = wait + parts.map { "[Console]::Out.Write('\($0)'); [Console]::Out.Flush(); Start-Sleep -Milliseconds 200; " }.joined()
        return ChildProcess(executable: system.appendingPathComponent("WindowsPowerShell/v1.0/powershell.exe"),
                            arguments: ["-NoProfile", "-NonInteractive", "-Command", said + (stays ? "Start-Sleep 60" : "exit 3")],
                            environment: environment)
        #else
        let wait = file == nil ? "" : "while [ ! -e \"$AIROOM_TEST_MARKER\" ]; do sleep 0.02; done; "
        let said = wait + parts.map { "printf '\($0)'; sleep 0.2; " }.joined()
        return ChildProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", said + (stays ? "exec sleep 60" : "exit 3")],
                            environment: environment)
        #endif
    }

    /// Why the children were not ready. None of them may be left running.
    private func failure(of children: [ChildProcess], within limit: Duration = .seconds(60), line: UInt = #line) -> ReadyChildren.Failure? {
        defer { XCTAssertFalse(children.contains { $0.isRunning }, "A child was left behind.", line: line) }
        do {
            try ReadyChildren.run(children, within: limit) { XCTFail("They count as ready.", line: line) }
        } catch let failure as ReadyChildren.Failure { return failure } catch { XCTFail("\(error)", line: line) }
        return nil
    }

    func testAWordInPartsIsReadToItsEnd() throws {
        let children = [child(says: ["ready"]), child(says: ["re", "ad", "y"])]
        var wasRun = false
        try ReadyChildren.run(children) {
            wasRun = true
            XCTAssertTrue(children.allSatisfy(\.isRunning))
        }
        XCTAssertTrue(wasRun)
        XCTAssertFalse(children.contains { $0.isRunning })
    }

    func testASilentChildEndsTheWait() {
        guard case .silent = failure(of: [child(says: ["ready"]), child(says: [])], within: .milliseconds(500)) else { return XCTFail("not silent") }
    }

    func testAnotherWordIsNotReady() {
        for parts in [["error"], ["rea", "lly"]] {
            guard case .unexpected = failure(of: [child(says: ["ready"]), child(says: parts)]) else { return XCTFail("\(parts) counts as ready") }
        }
    }

    func testAChildThatLeavesFirstIsNotReady() {
        for parts in [[], ["rea"]] {
            guard case .ended = failure(of: [child(says: ["ready"]), child(says: parts, stays: false)]) else { return XCTFail("\(parts) counts as ready") }
        }
    }

    /// The first one is ready and alive when it is looked at, and gone before the second one is ready.
    func testAChildThatLeavesWhileAnotherStartsIsNotReady() {
        let gone = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-it's-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: gone) }
        let first = child(says: ["ready", ""], stays: false)
        first.onExit { _ in try? Data().write(to: gone) }
        guard case .ended("ready") = failure(of: [first, child(says: ["ready"], after: gone)]) else { return XCTFail("counts as ready") }
    }

    func testAChildThatSaidItAndLeftIsNotReady() throws {
        let child = child(says: ["ready"], stays: false), output = child.output()
        try child.run()
        child.waitUntilExit()
        XCTAssertThrowsError(try ReadyChildren.wait(for: child, output: output, until: .now + .seconds(60))) {
            guard case ReadyChildren.Failure.ended("ready") = $0 else { return XCTFail("\($0)") }
        }
    }
}
