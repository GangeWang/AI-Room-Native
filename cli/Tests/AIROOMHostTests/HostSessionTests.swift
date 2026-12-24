import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

@MainActor
final class HostSessionTests: XCTestCase {
    /// The client's end: every line the host wrote, as plain JSON.
    private final class Client: @unchecked Sendable {
        private let lock = NSCondition()
        private var received: [[String: Any]] = []
        private var isReading = true, isGone = false

        func take(_ data: Data) throws {
            try lock.withLock {
                while !isReading && !isGone { lock.wait() }
                if isGone { throw CocoaError(.fileWriteUnknown) }
                received.append(try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
            }
        }
        var lines: [[String: Any]] { lock.withLock { received } }
        func forget() { lock.withLock { received = [] } }
        func read(_ reads: Bool) { lock.withLock { isReading = reads; lock.broadcast() } }
        func leave() { lock.withLock { isGone = true; lock.broadcast() } }
        func views(_ name: String) -> [[String: Any]] { lines.filter { $0["view"] as? String == name } }
        func answer(_ id: Int) -> [String: Any]? { lines.first { $0["id"] as? Int == id } }
    }

    private final class Runner: CLIRunning {
        var observer: (@Sendable (MemberID, CallEvent) -> Void)?
        func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String) {}
        func executor(for agent: MemberID) -> Executor { .claude }
        func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
        func reserve(_ id: UUID) {}
        func cancel(id: UUID) -> Bool { false }
        func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings, fallbackWorkspace: URL, access: ExecutionAccess,
                         options: CLIRunOptions, onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult { throw CancellationError() }
        func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
        func codexModels(settings: NativeSettings) async throws -> [ModelChoice] { [] }
        func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
    }
    @MainActor private final class Quiet: LiveStagePerforming, LiveBroadcasting {
        let showInProgress = false
        func drivesRig(_ agent: MemberID) -> Bool { false }
        func handOver(_ agent: MemberID) {}
        func takeBack(_ agent: MemberID) {}
        func stop() {}
        func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async {}
        func resetAvatars() async {}
        func showStarted(_ settings: OBSSettings, topic: String) {}
        func showEnded() {}
        func caption(speaker: String, line: String) async {}
        func note(_ who: String, _ text: String) async {}
    }
    private struct Plain: StateProtector {
        func seal(_ plaintext: Data) throws -> Data { plaintext }
        func open(_ ciphertext: Data) throws -> Data { ciphertext }
    }

    private var root: URL!
    private var client: Client!
    private var session: HostSession!
    private var launches = 0

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-host-\(UUID())", isDirectory: true)
        connect()
    }
    override func tearDown() async throws {
        client.leave()
        session = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func store() throws -> LocalStateStore { try LocalStateStore(root: root, protector: Plain(), exportCrypto: nil) }

    private func connect() {
        let client = Client()
        self.client = client
        session = HostSession(output: HostOutput { try client.take($0) }, version: "test") { [self] _, outlets in
            launches += 1
            var services = WorkstationServices(stage: { Quiet() }, broadcast: Quiet(), home: root, environment: [:])
            services.accountProbe = { _, _ in .notLoggedIn }
            return WorkstationHost(store: try store(), runner: Runner(), services: services, startsBackgroundWork: false, outlets: outlets)
        }
    }

    @discardableResult
    private func call(_ id: Int, _ name: String, _ with: [String: Any] = [:]) throws -> Bool {
        session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
    }

    private func wait(_ what: String, line: UInt = #line, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never: \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func start() async throws {
        try call(1, "start", ["protocol": 1, "root": root.path])
        try call(2, "open", ["view": "shell", "key": ""])
        try await wait("loaded") { client.views("shell").contains { ($0["set"] as? [String: Any])?["isLoaded"] as? Bool == true } }
    }

    private func saved(_ messages: Int) throws -> SavedState {
        let list = (0..<messages).map { ChatMessage(role: $0 % 2 == 0 ? .user : .assistant, body: "第 \($0) 則") }
        let state = SavedState(conversations: [Conversation(agent: .claude, title: "舊話題", messages: list)])
        try store().save(state)
        return state
    }

    func testNothingIsOpenedBeforeTheVersionsAgree() async throws {
        try await wait("hello") { !client.lines.isEmpty }
        XCTAssertEqual((client.lines[0]["hello"] as? [String: Any])?["protocol"] as? Int, 1)
        try call(1, "desk.submit", ["agent": MemberID.claude.rawValue])
        try call(2, "start", ["protocol": 2, "root": root.path])
        XCTAssertTrue(session.receive(Data("not json".utf8)))
        try await wait("answers") { client.lines.count == 4 }
        let codes = client.lines.compactMap { ($0["error"] as? [String: Any])?["code"] as? String }
        XCTAssertEqual(codes, ["notStarted", "protocol", "badCall"])
        XCTAssertEqual(launches, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testOnlyWhatChangedIsSent() async throws {
        let state = try saved(300)
        try await start()
        try call(3, "open", ["view": "desk", "key": MemberID.claude.rawValue])
        try await wait("desk") { !client.views("desk").isEmpty }
        let first = client.views("desk")[0], messages = (first["lists"] as? [String: [String: Any]])?["messages"]
        XCTAssertEqual(first["reset"] as? Bool, true)
        XCTAssertEqual(messages?["order"] as? [String], state.conversations[0].messages.map(\.id.uuidString))
        XCTAssertEqual((messages?["put"] as? [String: Any])?.count, 300)
        client.forget()
        try call(4, "desk.draft", ["agent": MemberID.claude.rawValue, "text": "打字中", "edit": 7])
        try await wait("draft") { !client.views("desk").isEmpty }
        let line = client.views("desk")[0], draft = (line["set"] as? [String: Any])?["draft"] as? [String: Any]
        XCTAssertEqual(draft?["text"] as? String, "打字中")
        XCTAssertEqual(draft?["edit"] as? Int, 7)
        XCTAssertNil((line["lists"] as? [String: Any])?["messages"], "Not one of the 300 messages again.")
        XCTAssertNil(line["reset"])
    }

    /// A client that stops reading gets one line with the latest state, not one per change.
    func testASlowClientIsNotSentEveryStepInBetween() async throws {
        _ = try saved(2)
        try await start()
        try call(3, "open", ["view": "desk", "key": MemberID.claude.rawValue])
        try await wait("desk") { !client.views("desk").isEmpty }
        client.forget()
        client.read(false)
        for edit in 1...200 {
            try call(100 + edit, "desk.draft", ["agent": MemberID.claude.rawValue, "text": "\(edit)", "edit": edit])
            if edit % 20 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
        client.read(true)
        func edits() -> [Int] {
            client.views("desk").compactMap { (($0["set"] as? [String: Any])?["draft"] as? [String: Any])?["edit"] as? Int }
        }
        try await wait("the last draft") { edits().last == 200 }
        XCTAssertLessThanOrEqual(edits().count, 4)
        XCTAssertNotNil(client.answer(300), "Every call is still answered.")
    }

    func testAClosedViewStaysQuietAndOneThatDoesNotExistSaysSo() async throws {
        _ = try saved(1)
        try await start()
        try call(3, "open", ["view": "desk", "key": "nobody"])
        try await wait("gone") { client.views("desk").first?["gone"] as? Bool == true }
        try call(4, "open", ["view": "nothing", "key": ""])
        try call(5, "nothing.at.all")
        try call(6, "desk.draft", ["agent": 3])
        try call(10, "desk.draft", ["agent": "nobody", "text": "x", "edit": 1])
        try await wait("errors") { client.answer(10) != nil }
        XCTAssertEqual([4, 5, 6, 10].map { ((client.answer($0)?["error"] as? [String: Any])?["code"] as? String) },
                       ["unknownView", "unknownCall", "badCall", "noSuchMember"])
        try call(7, "open", ["view": "desk", "key": MemberID.claude.rawValue])
        try await wait("desk") { client.views("desk").count == 2 }
        try call(8, "close", ["view": "desk", "key": MemberID.claude.rawValue])
        try call(9, "desk.draft", ["agent": MemberID.claude.rawValue, "text": "x", "edit": 1])
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(client.views("desk").count, 2)
    }

    func testWhatWasTypedIsKeptWhenTheClientQuitsOrDisappears() async throws {
        _ = try saved(1)
        try await start()
        try call(3, "desk.draft", ["agent": MemberID.claude.rawValue, "text": "第一次", "edit": 1])
        XCTAssertFalse(try call(4, "quit", ["force": false]), "Everything is saved, so there is nothing to ask.")
        XCTAssertEqual(try store().load().conversations.first?.draft, "第一次")

        connect()
        try await start()
        try call(3, "desk.draft", ["agent": MemberID.claude.rawValue, "text": "第二次", "edit": 1])
        client.leave()
        session.clientLeft()
        XCTAssertEqual(try store().load().conversations.first?.draft, "第二次")
    }
}
