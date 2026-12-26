import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The roundtable open in a client, on made-up topics. With AIROOM_SAMPLES what it holds is written down.
@MainActor
final class RoundBench {
    let root: URL, runner = DeskRunner(), client = HostClientDouble()
    private(set) var host: WorkstationHost!
    private var session: HostSession!
    private var lastID = 10
    private let key: String

    init(_ state: SavedState, key: String = "") async throws {
        self.key = key
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-round-\(UUID())", isDirectory: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        try HostBench.store(data).save(state)
        let output = HostOutput { [client] in try client.take($0) }
        session = HostSession(output: output, version: "test") { [self] _, outlets in
            var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: root, environment: [:])
            services.accountProbe = { _, _ in .authenticated }
            services.quotaReader = NoQuotas()
            host = WorkstationHost(store: try HostBench.store(data), runner: runner, services: services, startsBackgroundWork: false, outlets: outlets)
            return host
        }
        try await call("start", ["protocol": 1, "root": data.path])
        try await wait("loaded") { [self] in host.isLoaded }
        for executor in Set(host.archive.members.map(\.executor)) { host.cliAccounts.check(executor, settings: host.archive.settings) }
        try await wait("accounts") { [self] in host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        try await call("open", ["view": "roundtable", "key": key])
        try await wait("view") { [self] in !client.views("roundtable").isEmpty }
    }

    func close() {
        host?.roundtable.stop()
        client.leave()
        session = nil
        host = nil
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func call(_ name: String, _ with: [String: Any] = [:]) async throws -> [String: Any] {
        lastID += 1
        let id = lastID
        _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
        try await wait("answer to \(name)") { [self] in client.answer(id) != nil }
        let answer = client.answer(id)!
        if let error = answer["error"] as? [String: Any] { throw HostError(error["code"] as? String ?? "", error["message"] as? String ?? "") }
        return answer["ok"] as? [String: Any] ?? [:]
    }

    func refused(_ name: String, _ with: [String: Any] = [:], code: String, line: UInt = #line) async {
        do {
            let answer = try await call(name, with)
            XCTFail("\(name) was carried out: \(answer)", line: line)
        } catch let error as HostError {
            XCTAssertEqual(error.code, code, error.message, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }

    func wait(_ what: String, line: UInt = #line, until ready: @escaping () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never: \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// The line that holds everything. One sent before the view was closed may still arrive after `forget`.
    private func whole(_ view: String) -> [String: Any]? { client.views(view).first { $0["reset"] as? Bool == true } }

    var topic: [String: Any] {
        client.views("roundtable").reversed().lazy.compactMap { ($0["set"] as? [String: Any])?["topic"] }.first as? [String: Any] ?? [:]
    }

    func list(_ name: String) -> [[String: Any]] {
        var order: [String] = [], items: [String: [String: Any]] = [:]
        for line in client.views("roundtable") {
            guard let list = (line["lists"] as? [String: [String: Any]])?[name] else { continue }
            if let new = list["order"] as? [String] { order = new }
            for (id, item) in list["put"] as? [String: [String: Any]] ?? [:] { items[id] = item }
        }
        return order.compactMap { items[$0] }
    }

    /// The view as it is after the lines sent so far have caught up with the host.
    func current() async throws {
        client.forget()
        try await call("close", ["view": "roundtable", "key": key])
        try await call("open", ["view": "roundtable", "key": key])
        try await wait("fresh view") { [self] in whole("roundtable") != nil }
    }

    func sample(_ name: String, key sampleKey: String? = nil) async throws {
        guard let folder = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] else { return }
        let shown = sampleKey ?? key
        client.forget()
        for (view, key) in [("shell", ""), ("roundtable", shown)] {
            try await call("close", ["view": view, "key": key])
            try await call("open", ["view": view, "key": key])
        }
        try await wait("sample") { [self] in whole("shell") != nil && whole("roundtable") != nil }
        let text = try JSONSerialization.data(withJSONObject: ["route": "roundtable", "key": shown,
                                                              "lines": [whole("shell")!, whole("roundtable")!]],
                                              options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        XCTAssertFalse(String(decoding: text, as: UTF8.self).contains(root.lastPathComponent), "A sample must not say where it was made.")
        try text.write(to: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".json"))
    }
}

/// Topics in the states of the reference pictures.
@MainActor
enum RoundSamples {
    static func id(_ number: Int) -> UUID { SampleTestCase.id(number) }
    private static func at(_ minute: Double) -> Date { SampleTestCase.now.addingTimeInterval(3_600 + minute * 60) }

    static let versions = [
        RoundtableSubmission(id: id(21), agent: .claude, text: "**暖色主視覺**：首頁放夜景照片，菜單用卡片排。\n- 優點：和店面一致\n- 風險：照片要重拍"),
        RoundtableSubmission(id: id(22), agent: .codex, text: "**極簡文字**：大量留白，菜單用表格。\n- 優點：載入快\n- 風險：少了氣氛")
    ]

    static func topic(_ number: Int, _ title: String, kind: RoundtableKind = .proposals, status: RoundtableStatus) -> RoundtableTopic {
        var topic = RoundtableTopic(id: id(number), title: title, kind: kind,
                                    material: "茶館官網要改版，請各提一個首頁方向，說明優點和風險。",
                                    members: [.claude, .codex], lead: .claude, createdAt: at(0))
        topic.status = status
        return topic
    }

    static func revealed(_ status: RoundtableStatus) -> RoundtableTopic {
        var topic = topic(1, "官網首頁要走哪個方向", status: status)
        topic.submissions = versions
        topic.peerReviews = [RoundtableSubmission(id: id(23), agent: .claude, text: "表格在手機上會太寬。"),
                             RoundtableSubmission(id: id(24), agent: .codex, text: "照片沒有替代方案。")]
        topic.findings = "1. 照片重拍的時間沒有估\n2. 表格在手機上的排法沒說明\n3. 兩個方案都沒提到營業時間放哪裡"
        topic.roomID = id(9)
        topic.calls = 7
        return topic
    }

    static var room: TeamRoom {
        var lounge = LoungeState(style: .meeting)
        lounge.phase = .waitingUser
        let entries = [
            RoomEntry(id: id(31), speaker: .assistant, agent: .claude, displayName: "Claude Code", body: "第 1 點我估兩天，可以先用現有照片。", createdAt: at(10)),
            RoomEntry(id: id(32), speaker: .assistant, agent: .codex, displayName: "Codex", body: "第 2 點改成手機用卡片、桌機用表格。", createdAt: at(11)),
            RoomEntry(id: id(33), speaker: .user, displayName: "你", body: "營業時間放頁首。", createdAt: at(12))
        ]
        return TeamRoom(id: id(9), title: "圓桌", entries: entries, participants: [.claude, .codex], lounge: lounge, roundtableID: id(1))
    }

    /// The topic on screen first, two others behind it in the list.
    static func state(_ first: RoundtableTopic, room: TeamRoom? = nil) -> SavedState {
        var state = SampleTestCase.empty()
        state.roundtableTopics = [first, topic(2, "檢查新菜單的文案", kind: .review, status: .confirmed),
                                  topic(3, "開幕活動名稱", kind: .candidates, status: .discussing)]
        state.rooms = room.map { [$0] } ?? []
        return state
    }
}

@MainActor
final class RoundtablePageTests: XCTestCase {
    private var bench: RoundBench!
    override func tearDown() async throws { bench?.close() }

    private func new(_ extra: [String: Any] = [:]) -> [String: Any] {
        ["title": "", "kind": "proposals", "material": "請各提一個首頁方向。", "files": [String](), "folder": "",
         "members": [MemberID.claude.rawValue, MemberID.codex.rawValue], "lead": MemberID.codex.rawValue, "peerReview": false].merging(extra) { _, given in given }
    }

    private func answer(_ text: String) { bench.runner.answer(.success(CLIRunResult(text: text))) }

    func testEmptyAndTheForm() async throws {
        bench = try await RoundBench(SampleTestCase.empty())
        XCTAssertTrue(bench.topic.isEmpty)
        XCTAssertTrue(bench.list("topics").isEmpty)
        XCTAssertEqual(bench.list("members").count, 2)
        try await bench.sample("roundtable-empty")
        try await bench.sample("roundtable-form", key: "new")
    }

    func testOpeningRefusals() async throws {
        bench = try await RoundBench(SampleTestCase.empty())
        await bench.refused("roundtable.open", new(["material": "  "]), code: "failed")
        await bench.refused("roundtable.open", new(["members": [MemberID.claude.rawValue]]), code: "failed")
        await bench.refused("roundtable.open", new(["folder": bench.root.appendingPathComponent("nothing").path]), code: "failed")
        await bench.refused("roundtable.open", new(["files": [bench.root.appendingPathComponent("gone.txt").path]]), code: "failed")
        XCTAssertTrue(bench.host.archive.roundtableTopics.isEmpty)
    }

    #if os(Windows)
    func testSuggestsTheFirstExistingWindowsFolderInTheMaterial() async throws {
        bench = try await RoundBench(SampleTestCase.empty())
        let folder = bench.root.appendingPathComponent("測試 專案", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.path.replacingOccurrences(of: "/", with: "\\")
        let material = "先讀「\(path)\\missing」，再讀「\(path)」。"
        let result = try await bench.call("roundtable.folderIn", ["material": material])
        XCTAssertEqual(result["folder"] as? String, folder.path)
    }
    #endif

    func testFilesAreLookedAtWhenChosen() async throws {
        bench = try await RoundBench(SampleTestCase.empty())
        let note = bench.root.appendingPathComponent("note.txt")
        try Data("菜單".utf8).write(to: note)
        let checked = try await bench.call("roundtable.checkFiles", ["files": [note.path, bench.root.appendingPathComponent("gone.txt").path], "count": 0])
        XCTAssertEqual(checked["accepted"] as? [String], [note.path])
        XCTAssertNotNil(checked["problem"] as? String)
        let found = try await bench.call("roundtable.folderIn", ["material": "沒有路徑"])
        XCTAssertNil(found["folder"] as? String)
    }

    func testATopicFromOpeningToTheDeliberation() async throws {
        bench = try await RoundBench(SampleTestCase.empty())
        let opened = try await bench.call("roundtable.open", new())
        let id = try XCTUnwrap(opened["topic"] as? String)
        try await bench.wait("two calls") { [self] in bench.runner.calls.count == 2 }
        try await bench.current()
        XCTAssertEqual(bench.topic["status"] as? String, "preparing")
        XCTAssertNil(bench.topic["canContinuePreparing"] as? Bool, "nothing to continue while members work")
        XCTAssertTrue(bench.list("versions").isEmpty)
        await bench.refused("roundtable.prepare", ["topic": id], code: "busy")
        await bench.refused("roundtable.delete", ["topic": id], code: "busy")
        await bench.refused("roundtable.open", new(), code: "busy")
        answer("暖色"); answer("極簡")
        try await bench.wait("prepared") { [self] in bench.host.archive.roundtableTopics[0].status == .prepared && !bench.host.roundtable.isRunning }
        try await bench.current()
        XCTAssertEqual(bench.topic["canReveal"] as? Bool, true)
        XCTAssertTrue(bench.list("versions").isEmpty, "sealed until revealed")
        await bench.refused("roundtable.stop", code: "notRunning")
        await bench.refused("roundtable.confirm", ["topic": id], code: "notNow")

        try await bench.call("roundtable.reveal", ["topic": id, "skipPendingReviews": false])
        try await bench.wait("issue list") { [self] in bench.runner.calls.count == 3 }
        answer("- 照片要重拍")
        try await bench.wait("first turn") { [self] in bench.runner.calls.count == 4 }
        try await bench.current()
        XCTAssertEqual(bench.list("versions").count, 2)
        XCTAssertEqual(bench.topic["status"] as? String, "discussing")
        XCTAssertEqual(bench.topic["isTalking"] as? Bool, true)
        await bench.refused("roundtable.say", ["topic": id, "text": "等一下"], code: "meetingInProgress")
        await bench.refused("roundtable.delete", ["topic": id], code: "meetingInProgress")
        try await bench.call("roundtable.stopTalking")
        try await bench.wait("quiet") { [self] in !bench.host.roomRunning }
    }

    func testAPreparationCanBeStopped() async throws {
        bench = try await RoundBench(SampleTestCase.empty())
        try await bench.call("roundtable.open", new())
        try await bench.wait("two calls") { [self] in bench.runner.calls.count == 2 }
        try await bench.call("roundtable.stop")
        answer("晚到"); answer("晚到")
        try await bench.wait("stopped") { [self] in !bench.host.roundtable.isRunning }
        try await bench.current()
        XCTAssertEqual(bench.topic["canContinuePreparing"] as? Bool, true)
        XCTAssertEqual(bench.topic["completed"] as? Int, 0)
    }

    func testCompareMinutesConfirmAndHandOff() async throws {
        var state = RoundSamples.state(RoundSamples.revealed(.discussing), room: RoundSamples.room)
        state.projectFlows = [ProjectFlow(id: RoundSamples.id(40), title: "茶館官網改版", folder: "C:/範例/tea-shop-site", members: [.claude, .codex])]
        bench = try await RoundBench(state)
        let id = RoundSamples.id(1).uuidString
        XCTAssertEqual(bench.topic["canWriteMinutes"] as? Bool, true)
        XCTAssertEqual(bench.list("entries").count, 3)
        try await bench.sample("roundtable-discussing")
        try await bench.sample("roundtable-compare", key: id + "#compare")
        await bench.refused("roundtable.adopt", ["topic": RoundSamples.id(2).uuidString, "agent": MemberID.claude.rawValue], code: "notNow")
        try await bench.call("roundtable.adopt", ["topic": id, "agent": MemberID.claude.rawValue])
        XCTAssertEqual(bench.host.archive.roundtableTopics[0].adopted, .claude)
        await bench.refused("roundtable.handoff", ["topic": id, "project": RoundSamples.id(40).uuidString], code: "notNow")

        try await bench.call("roundtable.minutes", ["topic": id, "agent": MemberID.claude.rawValue])
        try await bench.wait("minutes asked") { [self] in bench.runner.calls.count == 1 }
        answer("採用**暖色主視覺**，先用現有照片。\n- 手機用卡片排菜單\n- 營業時間放頁首")
        try await bench.wait("conclusion") { [self] in bench.host.archive.roundtableTopics[0].status == .conclusion && !bench.host.roomRunning }
        try await bench.current()
        XCTAssertEqual(bench.topic["canConfirm"] as? Bool, true)
        try await bench.call("roundtable.confirm", ["topic": id])
        await bench.refused("roundtable.handoff", ["topic": id, "project": UUID().uuidString], code: "noSuchProject")
        try await bench.call("roundtable.handoff", ["topic": id, "project": RoundSamples.id(40).uuidString])
        XCTAssertEqual(bench.host.archive.projectFlows[0].materials.count, 1)
        try await bench.current()
        XCTAssertEqual(bench.topic["handedTo"] as? String, "茶館官網改版")
    }

    func testPausedRoomAndRaisedHands() async throws {
        var room = RoundSamples.room
        room.lounge.phase = .awaitingHost
        room.lounge.hands = [MemberID.codex.rawValue: HandVote(want: 2, why: "")]
        bench = try await RoundBench(RoundSamples.state(RoundSamples.revealed(.discussing), room: room))
        let id = RoundSamples.id(1).uuidString
        XCTAssertEqual((bench.topic["hands"] as? [[String: Any]])?.count, 1)
        await bench.refused("roundtable.pickHand", ["topic": id, "agent": MemberID.claude.rawValue], code: "notNow")
        await bench.refused("roundtable.resume", ["topic": id], code: "notNow")
        try await bench.call("roundtable.pickHand", ["topic": id])
        XCTAssertEqual(bench.host.archive.rooms[0].lounge.phase, .waitingUser)
    }

    func testChoosingAndDeleting() async throws {
        bench = try await RoundBench(RoundSamples.state(RoundSamples.revealed(.discussing), room: RoundSamples.room))
        try await bench.call("roundtable.show", ["topic": RoundSamples.id(2).uuidString])
        try await bench.current()
        XCTAssertEqual(bench.topic["title"] as? String, "檢查新菜單的文案")
        try await bench.call("roundtable.delete", ["topic": RoundSamples.id(1).uuidString])
        XCTAssertEqual(bench.host.archive.roundtableTopics.count, 2)
        XCTAssertTrue(bench.host.archive.rooms.filter { $0.roundtableID != nil }.isEmpty)
        for call in ["show", "delete", "prepare", "confirm"] {
            await bench.refused("roundtable." + call, ["topic": RoundSamples.id(1).uuidString], code: "noSuchTopic")
        }
    }

    func testPictures() async throws {
        var preparing = RoundSamples.topic(1, "官網首頁要走哪個方向", status: .preparing)
        preparing.submissions = [RoundSamples.versions[0]]
        preparing.calls = 1
        try await picture("roundtable-preparing", RoundSamples.state(preparing)) { bench in
            try await bench.call("roundtable.prepare", ["topic": preparing.id.uuidString])
            try await bench.wait("working") { bench.runner.calls.count == 1 }
        }
        var ready = RoundSamples.topic(1, "官網首頁要走哪個方向", status: .prepared)
        ready.submissions = RoundSamples.versions
        ready.calls = 2
        try await picture("roundtable-reveal", RoundSamples.state(ready))
        var concluded = RoundSamples.revealed(.conclusion)
        concluded.adopted = .claude
        concluded.conclusion = "採用**暖色主視覺**，先用現有照片。\n- 手機用卡片排菜單\n- 營業時間放頁首"
        try await picture("roundtable-conclusion", RoundSamples.state(concluded, room: RoundSamples.room))
        concluded.status = .confirmed
        var confirmed = RoundSamples.state(concluded, room: RoundSamples.room)
        confirmed.projectFlows = [ProjectFlow(id: RoundSamples.id(40), title: "茶館官網改版", folder: "C:/範例/tea-shop-site", members: [.claude, .codex])]
        try await picture("roundtable-confirmed", confirmed)
    }

    private func picture(_ name: String, _ state: SavedState, prepare: (RoundBench) async throws -> Void = { _ in }) async throws {
        bench?.close()
        bench = try await RoundBench(state)
        try await prepare(bench)
        XCTAssertFalse(bench.topic.isEmpty)
        try await bench.sample(name)
    }
}
