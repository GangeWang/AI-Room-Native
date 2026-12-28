import AIROOMCore
import Foundation
import XCTest

/// A stop can arrive after reserve but before the first simulated reply.
final class DeskRunnerCancellationTests: XCTestCase {
    func testStoppingAReservationDoesNotStartItsEdits() async throws {
        let runner = DeskRunner(), id = UUID()
        runner.reserve(id)
        XCTAssertTrue(runner.cancel(id: id))
        runner.edits = { _ in throw NativeCLIError.invalidWorkspace("a cancelled request reached the workspace") }
        do {
            _ = try await runner.run(id: id, agent: .claude, prompt: "do not start", settings: NativeSettings(),
                                     fallbackWorkspace: FileManager.default.temporaryDirectory, onUpdate: { _ in })
            XCTFail("A stopped reservation cannot complete")
        } catch NativeCLIError.cancelled {}
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testAStopDuringPreparationIsObservedBeforeWaitingForAReply() async {
        let runner = DeskRunner(), id = UUID()
        runner.reserve(id)
        runner.edits = { [weak runner] _ in XCTAssertTrue(runner?.cancel(id: id) == true) }
        let finished = expectation(description: "stopped while preparing")
        Task {
            defer { finished.fulfill() }
            do {
                _ = try await runner.run(id: id, agent: .claude, prompt: "stop during edits", settings: NativeSettings(),
                                         fallbackWorkspace: FileManager.default.temporaryDirectory, onUpdate: { _ in })
                XCTFail("Unexpected reply")
            } catch NativeCLIError.cancelled {
                XCTAssertTrue(runner.calls.isEmpty)
            } catch { XCTFail("Unexpected error: \(error)") }
        }
        await fulfillment(of: [finished], timeout: 5)
        runner.answer(.failure(NativeCLIError.cancelled))
    }

    func testStoppingOneRequestLeavesTheEarlierReplyForItsOwner() async throws {
        let runner = DeskRunner(), first = UUID(), second = UUID()
        func start(_ id: UUID) -> XCTestExpectation {
            let finished = expectation(description: id == first ? "first reply" : "second stopped")
            runner.reserve(id)
            Task {
                defer { finished.fulfill() }
                do {
                    let reply = try await runner.run(id: id, agent: .codex, prompt: id.uuidString, settings: NativeSettings(),
                                                     fallbackWorkspace: FileManager.default.temporaryDirectory, onUpdate: { _ in })
                    XCTAssertEqual(id, first)
                    XCTAssertEqual(reply, "first")
                } catch NativeCLIError.cancelled {
                    XCTAssertEqual(id, second)
                } catch { XCTFail("Unexpected error: \(error)") }
            }
            return finished
        }
        func waitForCalls(_ count: Int) async throws {
            let limit = ContinuousClock.now + .seconds(5)
            while runner.calls.count < count {
                guard ContinuousClock.now < limit else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        defer {
            // Drain both continuations even if cancellation itself regresses.
            runner.answer(.failure(NativeCLIError.cancelled))
            runner.answer(.failure(NativeCLIError.cancelled))
        }
        let a = start(first)
        try await waitForCalls(1)
        let b = start(second)
        try await waitForCalls(2)
        XCTAssertTrue(runner.cancel(id: second))
        runner.answer(.success(CLIRunResult(text: "first")))
        await fulfillment(of: [a, b], timeout: 5)
        XCTAssertFalse(runner.cancel(id: second))
    }
}
