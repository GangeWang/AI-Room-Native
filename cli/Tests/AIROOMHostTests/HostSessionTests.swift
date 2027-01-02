@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

@MainActor
final class HostSessionTests: XCTestCase {
    private var root: URL!
    private var client: HostClientDouble!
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

    private func store() throws -> LocalStateStore { try HostBench.store(root) }

    private func connect() {
        let client = HostClientDouble()
        self.client = client
        session = HostSession(output: HostOutput { try client.take($0) }, version: "test") { [self] _, outlets in
            launches += 1
            return try HostBench.workstation(root, outlets: outlets)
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

    func testAnIdentifierCannotBeUsedTwiceToChangeTheArchive() async throws {
        _ = try saved(1)
        try await start()
        let agent = MemberID.claude.rawValue
        try call(4, "desk.draft", ["agent": agent, "text": "first", "edit": 1])
        try call(3, "desk.draft", ["agent": agent, "text": "second", "edit": 2])
        try call(4, "desk.draft", ["agent": agent, "text": "replayed", "edit": 3])
        try await wait("refusal") { client.lines.contains { ($0["error"] as? [String: Any])?["code"] as? String == "invalidCallID" } }
        XCTAssertFalse(try call(5, "quit", ["force": false]))
        XCTAssertEqual(try store().load().conversations.first?.draft, "second")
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
    func testBlockedWriterDoesNotKeepAbandonedViewsAlive() async throws {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let output = HostOutput { _ in
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
        }
        defer { release.signal(); output.close() }
        var views: HostViews? = HostViews(output: output)
        let retained = { [weak views] in views != nil }
        views?.add("fixture") { _ in ViewContent(values: ["title": "sample"]) }
        try views?.open("fixture", key: "old")
        try await wait("writer has the line") { entered.wait(timeout: .now()) == .success }
        views = nil
        XCTAssertFalse(retained(), "The writer only needs the encoded line, not the entire abandoned page graph.")
    }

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

    func testOwnerActionsReachDiskBeforeQuitOrEndOfInput() async throws {
        for quit in [true, false] {
            if !quit { connect() }
            var archive = SavedState()
            let room = CommandRoom(title: "Offline", goal: "Review", folder: root.path,
                                   commander: .claude, members: [.codex], budget: CommandBudget(limit: 6))
            archive.commandRooms.rooms = [room]
            try store().save(archive)
            try await start()
            try call(3, "commandRooms.setBudget", ["room": room.id.uuidString, "limit": 10])
            try call(4, "commandRooms.send", ["room": room.id.uuidString, "text": "queue-1707"])
            // No pause for the ordinary save timer.
            if quit { XCTAssertFalse(try call(5, "quit", ["force": false])) }
            else { await session.clientLeft() }
            let saved = try XCTUnwrap(store().load().commandRooms.rooms.first)
            XCTAssertEqual(saved.budget.limit, 10)
            XCTAssertEqual(saved.entries.last?.body, "queue-1707")
            client.leave()
        }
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
        await session.clientLeft()
        XCTAssertEqual(try store().load().conversations.first?.draft, "第二次")
    }

    private func holdLock(at location: URL? = nil, seconds: Int = 3) throws -> DispatchSemaphore {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let root = try location ?? store().root
        DispatchQueue(label: "AIROOM busy host archive").async {
            do {
                try MaterialTransaction(root: root).locked {
                    entered.signal()
                    _ = release.wait(timeout: .now() + .seconds(seconds))
                }
            } catch { XCTFail("Lock failed: \(error)") }
        }
        guard entered.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
        return release
    }

    func testTwoSecondExportWaitStillLetsTheOwnerChangePagesAndStopAnActiveReply() async throws {
        var initial = SampleTestCase.empty()
        initial.conversations = [Conversation(agent: .claude)]
        let bench = try await DeskBench(initial, exportCrypto: PlainExportCrypto())
        defer { bench.close() }
        try await bench.desk("draft", ["text": "開始", "edit": 1])
        try await bench.desk("submit")
        try await bench.wait("active request") { bench.runner.calls.count == 1 }
        let file = bench.root.appendingPathComponent("queued.airoomexport")
        let password = "synthetic-only"
        let start = ContinuousClock.now
        let release = try holdLock(at: bench.data, seconds: 2)
        defer { release.signal() }
        let export = Task { try await bench.call("settings.export", ["path": file.path, "password": password]) }
        try await wait("export queued") { bench.host.writesPending }
        try await bench.call("open", ["view": "settings", "key": ""])
        try await bench.desk("stop")
        try await bench.wait("stopped") { bench.list("messages").last?["state"] as? String == "failed" }
        try await bench.desk("draft", ["text": "最新", "edit": 2])
        try await bench.wait("draft") { bench.object("draft")["text"] as? String == "最新" }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let result = try await export.value
        XCTAssertNotNil(result["words"])
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(2))
        let disk = try XCTUnwrap(bench.host.state.persistence)
        let copy = try disk.openPortable(file, password: password)
        XCTAssertEqual(copy.state.conversations.first?.draft, "")
        try await bench.call("quit", ["force": false])
        XCTAssertEqual(try disk.load().conversations.first?.draft, "最新")
    }

    func testAWaitingBackupLeavesDraftPageAndStopCallsAvailableAndDefersQuit() async throws {
        _ = try saved(1)
        try await start()
        let release = try holdLock()
        defer { release.signal() }
        let start = ContinuousClock.now
        try call(3, "settings.setOwnerName", ["value": "first"])
        try call(4, "settings.backUp")
        try call(5, "desk.draft", ["agent": MemberID.claude.rawValue, "text": "最後的草稿", "edit": 1])
        try call(6, "open", ["view": "desk", "key": MemberID.claude.rawValue])
        try call(7, "stopAll")
        try call(8, "settings.setOwnerName", ["value": "last"])
        XCTAssertTrue(try call(9, "quit", ["force": false]))
        try await wait("editing and stop") { [3, 5, 6, 7, 8].allSatisfy { client.answer($0)?["ok"] != nil } }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        XCTAssertNil(client.answer(4))
        XCTAssertNil(client.answer(9))
        release.signal()
        try await wait("backup and quit") { client.answer(4) != nil && client.answer(9) != nil }
        XCTAssertNotNil((client.answer(4)?["ok"] as? [String: Any])?["words"])
        let answer = try XCTUnwrap(client.answer(9)?["ok"] as? [String: Any])
        XCTAssertNil(answer["reason"])
        let disk = try store()
        XCTAssertEqual(try disk.load().settings.userName, "last")
        XCTAssertEqual(try disk.load().conversations.first?.draft, "最後的草稿")
        let backup = try XCTUnwrap(disk.backups().first)
        XCTAssertEqual(try disk.preview(backup.url).ownerName, "first")
        await session.finishAfterEOF()
    }

    func testEOFWaitsForTheLastAcceptedDraftWhenTheArchiveIsBusy() async throws {
        _ = try saved(1)
        try await start()
        let release = try holdLock(seconds: 9)
        defer { release.signal() }
        try call(3, "settings.setOwnerName", ["value": "queued"])
        try call(4, "settings.backUp")
        try call(5, "desk.draft", ["agent": MemberID.claude.rawValue, "text": "斷線前", "edit": 1])
        var ended = false
        let end = Task { await session.finishAfterEOF(); ended = true }
        // Past the six-second visible timeout there is no owner to consent
        // to abandoning the last edit. A manual copy gets no such extension.
        try await Task.sleep(for: .milliseconds(6300))
        XCTAssertFalse(ended)
        release.signal()
        await end.value
        let disk = try store()
        XCTAssertEqual(try disk.load().conversations.first?.draft, "斷線前")
        XCTAssertEqual(try disk.load().settings.userName, "queued")
        XCTAssertTrue(disk.backups().isEmpty)
    }
}
