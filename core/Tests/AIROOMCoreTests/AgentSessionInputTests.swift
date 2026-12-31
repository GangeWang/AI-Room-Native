import Foundation
import XCTest
@testable import AIROOMCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Three systems, one behavior: a stalled reader never keeps a session from closing.
final class AgentSessionInputTests: XCTestCase {
    func testCloseDiscardsQueuedLinesWhileTheReaderIsStalled() async throws {
        let pipe = Pipe()
        let input = try AgentSessionInput(pipe.fileHandleForWriting)
        defer { input.close() }
        let first = expectation(description: "The blocked write was cancelled")
        let second = expectation(description: "The queued write was cancelled")
        let marker = Data("queued line\n".utf8)
        input.send(Data(repeating: 120, count: 1_048_576)) { result in
            if case .failure(let error) = result {
                XCTAssertTrue(error.underlying is CancellationError)
                XCTAssertGreaterThan(error.bytesWritten, 0)
            } else {
                XCTFail("The blocked write completed successfully.")
            }
            first.fulfill()
        }

        XCTAssertTrue(waitForData(in: pipe), "The first message entered a pipe that the test has not drained.")
        input.send(marker) { result in
            if case .failure(let error) = result {
                XCTAssertTrue(error.underlying is CancellationError)
                XCTAssertEqual(error.bytesWritten, 0)
            } else {
                XCTFail("The queued write completed successfully.")
            }
            second.fulfill()
        }
        input.close()

        // Both sends are cancelled before the reader removes any data.
        await fulfillment(of: [first, second], timeout: 2)
        let received = pipe.fileHandleForReading.readDataToEndOfFile()
        XCTAssertFalse(received.isEmpty)
        XCTAssertTrue(received.allSatisfy { $0 == 120 }, "The follow-up line must never reach the pipe.")
    }

    func testAReaderThatStopsReadingEndsTheWriteAtItsDeadline() async throws {
        let pipe = Pipe(), started = Date()
        let input = try AgentSessionInput(pipe.fileHandleForWriting, timeout: 0.4)
        defer { input.close() }
        let ended = expectation(description: "The write gave up")
        input.send(Data(repeating: 120, count: 1_048_576)) { result in
            if case .failure(let error) = result, case AgentSessionInput.WriteError.timedOut = error.underlying {
                XCTAssertGreaterThan(error.bytesWritten, 0)
                XCTAssertLessThan(error.bytesWritten, 1_048_576)
            } else { XCTFail("\(result)") }
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 3)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.3)
    }

    func testLargeLinesArriveWholeAndInOrder() async throws {
        let pipe = Pipe(), input = try AgentSessionInput(pipe.fileHandleForWriting)
        let lines = (0..<20).map { Data(repeating: UInt8(65 + $0), count: 100_000 + $0) + Data([10]) }
        for line in lines { input.send(line) { if case .failure(let error) = $0 { XCTFail("\(error)") } } }
        let read = Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }
        let written = expectation(description: "The last line was written")
        input.send(Data([33])) { _ in written.fulfill() }
        await fulfillment(of: [written], timeout: 10)
        input.close()
        let received = await read.value
        XCTAssertTrue(received == lines.reduce(Data(), +) + Data([33]))
    }

    func testAnEndedReaderIsReportedAndNotAsATimeout() async throws {
        let pipe = Pipe(), input = try AgentSessionInput(pipe.fileHandleForWriting)
        defer { input.close() }
        try pipe.fileHandleForReading.close()
        let ended = expectation(description: "The write failed")
        input.send(Data("line\n".utf8)) { result in
            guard case .failure(let error) = result, case AgentSessionInput.WriteError.pipe = error.underlying else { return XCTFail("\(result)") }
            XCTAssertEqual(error.bytesWritten, 0)
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 2)
    }

    #if !os(Windows)
    /// The signal's setting belongs to the whole process, so a test that ran earlier can hide a missing one.
    /// A handler that does nothing takes its place here: it is told apart, and a broken pipe elsewhere still ends nobody.
    func testCreatingAnInputKeepsABrokenPipeFromEndingTheProcess() throws {
        _ = signal(SIGPIPE) { _ in }
        let input = try AgentSessionInput(Pipe().fileHandleForWriting)
        defer { input.close() }
        let found = signal(SIGPIPE, SIG_IGN)
        XCTAssertEqual(unsafeBitCast(found, to: Int.self), unsafeBitCast(SIG_IGN, to: Int.self))
    }
    #endif

    private func waitForData(in pipe: Pipe) -> Bool {
        #if os(Windows)
        for _ in 0..<200 {
            var available: DWORD = 0
            if PeekNamedPipe(pipe.fileHandleForReading._handle, nil, 0, nil, &available, nil), available > 0 { return true }
            Sleep(10)
        }
        return false
        #else
        var readable = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&readable, 1, 2_000) == 1
        #endif
    }
}
