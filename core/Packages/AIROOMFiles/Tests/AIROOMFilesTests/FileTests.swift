import Foundation
import XCTest
@testable import AIROOMFiles

final class FileTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID())")
    private var source: URL { root.appendingPathComponent("茶 與 🍵.tmp") }
    private var destination: URL { root.appendingPathComponent("原件 1") }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var events = [String]()
        func append(_ event: String) { lock.withLock { events.append(event) } }
        var recorded: [String] { lock.withLock { events } }
    }

    func testNestedScopesReleaseOnlySuccessfulStartsInReverseOrderOnError() throws {
        let trace = Trace()
        let access = SystemFileAccess(start: { trace.append("+\($0.lastPathComponent)"); return true },
                                      stop: { trace.append("-\($0.lastPathComponent)") })
        XCTAssertThrowsError(try access.withAccess(to: source) {
            try access.withAccess(to: destination) {
                trace.append("read")
                throw CocoaError(.fileReadNoPermission)
            }
        }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoPermission) }
        XCTAssertEqual(trace.recorded, ["+茶 與 🍵.tmp", "+原件 1", "read", "-原件 1", "-茶 與 🍵.tmp"])
    }

    func testReturnValueAndScopeBalanceForNormalAndScopedURLs() {
        for granted in [true, false] {
            let trace = Trace()
            let access = SystemFileAccess(start: { _ in trace.append("start"); return granted },
                                          stop: { _ in trace.append("stop") })
            let value = access.withAccess(to: destination) { trace.append("read"); return 42 }
            XCTAssertEqual(value, 42)
            XCTAssertEqual(trace.recorded, granted ? ["start", "read", "stop"] : ["start", "read"])
        }
    }

    func testRealFileSelectionPropagatesFailureAndReadsReplacement() throws {
        let access = SystemFileAccess()
        func read() throws -> Data { try access.withAccess(to: destination) { try Data(contentsOf: destination) } }
        XCTAssertThrowsError(try read())
        try Data([1]).write(to: destination)
        XCTAssertEqual(try read(), Data([1]))
        try fm.removeItem(at: destination)
        try Data([2]).write(to: destination)
        XCTAssertEqual(try read(), Data([2]))
    }

    func testPublishCreatesAndThenReplacesUnicodeFile() throws {
        for bytes in [Data([0, 255, 1]), Data([2])] {
            try bytes.write(to: source)
            try FilePublication.publish(source, to: destination)
            XCTAssertEqual(try Data(contentsOf: destination), bytes)
            XCTAssertFalse(fm.fileExists(atPath: source.path))
        }
    }

    func testMissingSourcePreservesExistingDestination() throws {
        try Data([1]).write(to: destination)
        XCTAssertThrowsError(try FilePublication.publish(source, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), Data([1]))
    }

    func testFailedPublishPreservesStagedBytesAndUnrelatedDirectory() throws {
        try Data([1]).write(to: source)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let child = destination.appendingPathComponent("other")
        try Data([2]).write(to: child)
        XCTAssertThrowsError(try FilePublication.publish(source, to: destination))
        XCTAssertEqual(try Data(contentsOf: source), Data([1]))
        XCTAssertEqual(try Data(contentsOf: child), Data([2]))
    }

    func testRejectsNonFileURLWithoutUsingItsPath() throws {
        try Data([4]).write(to: source)
        var components = try XCTUnwrap(URLComponents(url: destination, resolvingAgainstBaseURL: false))
        components.scheme = "https"
        components.host = "example.invalid"
        let other = try XCTUnwrap(components.url)
        XCTAssertThrowsError(try FilePublication.publish(source, to: other))
        XCTAssertEqual(try Data(contentsOf: source), Data([4]))
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
    }

    func testInvalidSchemeTakesPrecedenceOverInvalidFileName() throws {
        let invalidName = try XCTUnwrap(URL(string: source.absoluteString + "%00x"))
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/file"))
        XCTAssertThrowsError(try FilePublication.publish(invalidName, to: remote)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteUnsupportedScheme)
        }
    }

    func testEmbeddedZeroCannotSelectADifferentFile() throws {
        try Data([1]).write(to: destination)
        try Data([2]).write(to: source)
        let invalid = root.appendingPathComponent("a\0b")
        let literal = root.appendingPathComponent("a%00b")
        try Data([3]).write(to: literal)
        XCTAssertThrowsError(try FilePublication.publish(source, to: invalid)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteInvalidFileName)
        }
        XCTAssertThrowsError(try FilePublication.publish(invalid, to: destination)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteInvalidFileName)
        }
        XCTAssertEqual(try Data(contentsOf: destination), Data([1]))
        XCTAssertEqual(try Data(contentsOf: source), Data([2]))
        XCTAssertEqual(try Data(contentsOf: literal), Data([3]))
        try FilePublication.publish(source, to: literal)
        XCTAssertEqual(try Data(contentsOf: literal), Data([2]))
    }

    func testUsesUserApplicationSupportDirectory() throws {
        let path = try UserDirectories.applicationSupport()
        XCTAssertTrue(path.isFileURL)
        XCTAssertFalse(path.path.isEmpty)
        #if os(macOS)
        XCTAssertEqual(path, fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        #endif
    }

    func testReplacingLinkLeavesOriginalTargetAlone() throws {
        let other = root.appendingPathComponent("other")
        try Data([1]).write(to: other)
        try fm.createSymbolicLink(at: destination, withDestinationURL: other)
        try Data([2]).write(to: source)
        try FilePublication.publish(source, to: destination)
        XCTAssertEqual(try Data(contentsOf: other), Data([1]))
        XCTAssertEqual(try Data(contentsOf: destination), Data([2]))
        XCTAssertFalse(try destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }
}
