import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor final class ArchiveQuitReadTests: XCTestCase {
    private final class CountedDevice: StateProtector {
        private let device = TestStateProtector()
        var opens = 0, seals = 0
        func open(_ bytes: Data) throws -> Data {
            opens += 1
            return try device.open(bytes)
        }
        func seal(_ bytes: Data) throws -> Data {
            seals += 1
            return try device.seal(bytes)
        }
    }

    func testQuitIOWithFortyMillionBytesOfHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = CountedDevice()
        let disk = try LocalStateStore(root: root, protector: key)
        let old = ChatMessage(role: .assistant, body: String(repeating: "a", count: 40_000_000), delivery: .completed)
        try disk.save(SavedState(conversations: [Conversation(agent: .claude, messages: [old])]))
        let runner = FakeCLIRunner([:])
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner,
                                   quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let host = model.lifecycle.host
        let deadline = ContinuousClock.now + .seconds(45)
        while !host.isLoaded {
            guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(host.initialLoadError)
        for run in 1...3 {
            let draft = "last change \(run)"
            host.setDraft(draft, for: .claude)
            host.draftChanged(.claude)
            let reads = key.opens, writes = key.seals
            let start = ContinuousClock.now
            XCTAssertNil(host.prepareToQuit())
            let elapsed = start.duration(to: .now)
            let opens = key.opens - reads, seals = key.seals - writes
            let length = try root.appendingPathComponent("state.aesgcm").resourceValues(forKeys: [.fileSizeKey]).fileSize
            print("QUIT-IO run=\(run) bytes=\(try XCTUnwrap(length)) opens=\(opens) seals=\(seals) time=\(elapsed)")
            XCTAssertEqual(seals, 1)
            let state = try disk.load()
            let topic = try XCTUnwrap(state.conversations.first { $0.agent == .claude })
            XCTAssertEqual(topic.draft, draft)
            XCTAssertTrue(topic.messages.first?.body == old.body)
        }
        XCTAssertTrue(runner.requests.isEmpty)
    }
}
