import Foundation
import XCTest
@testable import AIROOMCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class AgentSessionInputTests: XCTestCase {
    func testCloseDiscardsQueuedLinesWhileTheReaderIsStalled() async throws {
        let pipe = Pipe()
        #if os(Windows)
        // This platform cannot set non-blocking POSIX pipe mode. It must
        // reject the operation before any bytes or callbacks are queued.
        XCTAssertThrowsError(try AgentSessionInput(pipe.fileHandleForWriting)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .featureUnsupported)
        }
        #else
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

        var readable = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(poll(&readable, 1, 2_000), 1, "The first message entered a pipe that the test has not drained.")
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
        #endif
    }
}
