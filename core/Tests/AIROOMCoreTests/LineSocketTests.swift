#if os(macOS)
import Foundation
import XCTest
@testable import AIROOMCore

final class LineSocketTests: XCTestCase {
    private func socketPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("airoom-test-\(UUID().uuidString.prefix(8)).sock").path
    }

    private func openDescriptors() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    /// On macOS, shutting down a listening socket does not wake a thread
    /// blocked in accept; closing the listener must still end that thread and
    /// give its descriptors back.
    func testClosingAListenerEndsItsAcceptThreadAndFreesItsDescriptors() throws {
        let before = openDescriptors()
        for _ in 0..<20 {
            let listener = try LineSocketListener(path: socketPath())
            listener.acceptLoop { $0.close() }
            Thread.sleep(forTimeInterval: 0.02) // the thread is waiting for a connection
            listener.close()
        }
        var after = openDescriptors()
        for _ in 0..<100 where after > before {
            Thread.sleep(forTimeInterval: 0.02)
            after = openDescriptors()
        }
        XCTAssertLessThanOrEqual(after, before, "Every closed listener gave its descriptors back.")
    }

    func testAnAcceptedConnectionReadsAndWritesNormally() throws {
        let path = socketPath()
        let listener = try LineSocketListener(path: path)
        defer { listener.close() }
        let echoed = DispatchSemaphore(value: 0)
        listener.acceptLoop { socket in
            Thread {
                socket.readLines { line in _ = socket.send(line) }
            }.start()
        }
        let client = try XCTUnwrap(LineSocket.connect(to: path))
        defer { client.close() }
        let box = Received()
        Thread {
            client.readLines { line in box.add(line); echoed.signal() }
        }.start()
        Thread.sleep(forTimeInterval: 0.2) // a slow first line must not end the connection
        XCTAssertTrue(client.send(Data("hello".utf8)))
        XCTAssertEqual(echoed.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(box.lines, [Data("hello".utf8)])
    }

    func testClosingAListenerRemovesItsPath() throws {
        let path = socketPath()
        let listener = try LineSocketListener(path: path)
        listener.acceptLoop { $0.close() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        listener.close()
        listener.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(LineSocket.connect(to: path))
    }
}

private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Data] = []
    func add(_ line: Data) { lock.lock(); items.append(line); lock.unlock() }
    var lines: [Data] { lock.lock(); defer { lock.unlock() }; return items }
}
#endif
