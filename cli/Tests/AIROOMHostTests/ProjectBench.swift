import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The project page on made-up data, in a client that keeps what the host sends, with members who
/// answer when the test says so. It can write what it holds as a sample.
@MainActor
final class ProjectBench {
    let root: URL, runner = DeskRunner(), client = HostClientDouble()
    private(set) var host: WorkstationHost!
    private var session: HostSession!
    private var lastID = 10
    private(set) var key: String

    init(_ state: SavedState, key: String = "", quotaReader: (any AccountQuotaReading)? = nil,
         prepare: (LocalStateStore) throws -> Void = { _ in }) async throws {
        self.key = key
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-project-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("site"), withIntermediateDirectories: true)
        try HostBench.store(data).save(state)
        try prepare(HostBench.store(data))
        let output = HostOutput { [client] in try client.take($0) }
        session = HostSession(output: output, version: "test") { [self] _, outlets in
            var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: root, environment: [:])
            services.accountProbe = { _, _ in .authenticated }
            services.quotaReader = quotaReader ?? NoQuotas()
            host = WorkstationHost(store: try HostBench.store(data), runner: runner, services: services, startsBackgroundWork: false, outlets: outlets)
            return host
        }
        try await call("start", ["protocol": 1, "root": data.path])
        try await wait("loaded") { host.isLoaded }
        for executor in Set(host.archive.members.map(\.executor)) { host.cliAccounts.check(executor, settings: host.archive.settings) }
        try await wait("accounts") { host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        try await open(key)
    }

    var data: URL { root.appendingPathComponent("data", isDirectory: true) }
    /// The owner's project folder. Its path goes to the host as the client writes it.
    var site: URL { root.appendingPathComponent("site", isDirectory: true) }

    func open(_ key: String) async throws {
        try await call("close", ["view": "projects", "key": self.key])
        self.key = key
        client.forget()
        try await call("open", ["view": "projects", "key": key])
        try await wait("projects") { !client.views("projects").isEmpty }
    }

    func close() {
        client.leave()
        session = nil
        host = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Calls

    @discardableResult
    func call(_ name: String, _ with: [String: Any] = [:]) async throws -> Any {
        lastID += 1
        let id = lastID
        _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
        try await wait("answer to \(name)") { client.answer(id) != nil }
        let answer = client.answer(id)!
        if let error = answer["error"] as? [String: Any] { throw HostError(error["code"] as? String ?? "", error["message"] as? String ?? "") }
        return answer["ok"] ?? [:]
    }

    /// A call about the project that is open.
    @discardableResult
    func project(_ name: String, _ with: [String: Any] = [:]) async throws -> Any {
        try await call("projects." + name, with.merging(["project": object("project")["id"] ?? object("older")["id"] ?? ""]) { given, _ in given })
    }

    /// Returns what the owner is told.
    @discardableResult
    func refused(_ name: String, _ with: [String: Any] = [:], code: String, line: UInt = #line) async throws -> String {
        do {
            let answer = try await project(name, with)
            XCTFail("\(name) was carried out: \(answer)", line: line)
            return ""
        } catch let error as HostError {
            XCTAssertEqual(error.code, code, line: line)
            if code != "badCall" { XCTAssertFalse(error.message.isEmpty, "Every refusal says why.", line: line) }
            return error.message
        }
    }

    func wait(_ what: String, line: UInt = #line, until ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while try !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never: \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Waits until this many calls were made to members altogether, then answers the oldest open one.
    func answer(_ text: String, call number: Int, line: UInt = #line) async throws {
        try await wait("call \(number)", line: line) { runner.calls.count >= number }
        runner.answer(.success(CLIRunResult(text: text)))
    }

    // MARK: What the client has

    func value(_ part: String) -> Any? {
        client.views("projects").reversed().lazy.compactMap { ($0["set"] as? [String: Any])?[part] }.first.flatMap { $0 is NSNull ? nil : $0 }
    }
    func object(_ part: String) -> [String: Any] { value(part) as? [String: Any] ?? [:] }
    func objects(_ part: String) -> [[String: Any]] { value(part) as? [[String: Any]] ?? [] }
    var step: String? { object("project")["step"] as? String }

    func list(_ name: String) -> [[String: Any]] {
        var order: [String] = [], items: [String: [String: Any]] = [:]
        for line in client.views("projects") {
            guard let list = (line["lists"] as? [String: [String: Any]])?[name] else { continue }
            if let new = list["order"] as? [String] { order = new }
            for (id, item) in list["put"] as? [String: [String: Any]] ?? [:] { items[id] = item }
        }
        return order.compactMap { items[$0] }
    }
    var notices: [String] {
        client.lines.filter { $0["event"] as? String == "notice" }.compactMap { ($0["with"] as? [String: Any])?["text"] as? String }
    }

    // MARK: Samples

    /// Asks for the pages afresh and writes them where AIROOMPictures finds them. `answers` are what the
    /// host says to a call while the picture is drawn. Places on this computer do not go along.
    func sample(_ name: String, key: String? = nil, answers: [String: Any] = [:],
                waitForWriteCheck: Bool = false) async throws {
        guard let folder = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] else { return }
        try await open(key ?? self.key)
        try await call("close", ["view": "shell", "key": ""])
        try await call("open", ["view": "shell", "key": ""])
        try await wait("sample") {
            !client.sampleFrames("shell", key: "").isEmpty && !client.sampleFrames("projects", key: self.key).isEmpty
        }
        if waitForWriteCheck {
            try await wait("verified project write") { self.object("writeRecovery")["checking"] as? Bool == false }
        }
        // Asynchronous recovery verification follows the reset. Replay the actual
        // sequence of updates so the view never sees a fabricated approval.
        let shell = try XCTUnwrap(client.sampleFrames("shell", key: "").first)
        let rows = client.sampleFrames("projects", key: self.key)
        let page = waitForWriteCheck ? rows : [try XCTUnwrap(rows.first)]
        var text = String(decoding: try JSONSerialization.data(withJSONObject: [
            "route": "projects", "key": self.key, "lines": [shell] + page, "answers": answers
        ], options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self)
        for place in Set([root.path, root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]) {
            text = text.replacingOccurrences(of: place, with: "C:/範例")
        }
        XCTAssertFalse(text.contains(NSUserName() + "/"), "A sample must not say where it was made.")
        try Data(text.utf8).write(to: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".json"))
    }
}

/// Projects in the states of the reference pictures. Ids and dates are fixed.
@MainActor
enum ProjectStates {
    static func at(_ minute: Double) -> Date { SampleTestCase.now.addingTimeInterval(3_600 + minute * 60) }
    static let siteID = SampleTestCase.id(1), menuID = SampleTestCase.id(2)
    static let layout = SampleTestCase.id(21), menu = SampleTestCase.id(22), hours = SampleTestCase.id(23), page = SampleTestCase.id(24)

    static func plan() -> FlowPlan {
        func task(_ id: UUID, _ key: String, _ round: String, _ title: String, _ member: MemberID, _ goal: String, _ files: [String]) -> FlowTask {
            FlowTask(id: id, key: key, roundKey: round, title: title, member: member, goal: goal, files: files)
        }
        return FlowPlan(objective: "把茶館官網改成暖色主視覺", scope: "首頁和菜單頁，不動訂位系統", deliverables: ["首頁", "菜單頁"],
                        acceptance: ["手機和桌機都正常", "菜單資料可以單獨更新"],
                        rounds: [FlowRound(id: SampleTestCase.id(31), key: "r1", title: "首頁", goal: "先把首頁做到可以看"),
                                 FlowRound(id: SampleTestCase.id(32), key: "r2", title: "菜單頁", goal: "接上菜單資料")],
                        tasks: [task(layout, "t1", "r1", "首頁版面", .claude, "照定案做出首頁，手機和桌機都要能看", ["index.html", "style.css"]),
                                task(menu, "t2", "r1", "菜單資料", .codex, "把菜單整理成一份資料檔", ["menu.json"]),
                                task(hours, "t3", "r1", "營業時間", .claude, "營業時間放頁首", ["index.html"]),
                                task(page, "t4", "r2", "菜單頁", .codex, "照資料檔排出菜單頁", ["menu.html"])])
    }

    /// Two projects; `change` sets up the first. Its folder is the one of the bench.
    static func state(_ step: FlowStep, folder: String = "C:/範例/tea-shop-site", _ change: (inout ProjectFlow) -> Void = { _ in }) -> SavedState {
        var state = SampleTestCase.empty()
        var site = ProjectFlow(id: siteID, title: "茶館官網改版", folder: folder, members: [.claude, .codex])
        site.step = step
        site.createdAt = at(0)
        site.calls = 4
        if step != .discussion { site.lead = .claude }
        if ![.discussion, .leader].contains(step) { site.plan = plan() }
        site.roomID = SampleTestCase.id(41)
        change(&site)
        var menu = ProjectFlow(id: menuID, title: "菜單整理", folder: "C:/範例/menu", members: [.claude, .codex])
        menu.createdAt = at(-60)
        menu.roomID = SampleTestCase.id(42)
        state.projectFlows = [site, menu]
        state.rooms = [room(SampleTestCase.id(41), of: site, entries: talk), room(SampleTestCase.id(42), of: menu, entries: [])]
        return state
    }

    static let talk = [
        RoomEntry(id: SampleTestCase.id(51), speaker: .user, displayName: "你", body: "官網要改版，先做首頁。", createdAt: at(1)),
        RoomEntry(id: SampleTestCase.id(52), speaker: .assistant, agent: .claude, displayName: "Claude Code", body: "我先看過現有的檔案，首頁只有一個 HTML。", createdAt: at(2)),
        RoomEntry(id: SampleTestCase.id(53), speaker: .assistant, agent: .codex, displayName: "Codex", body: "菜單目前寫死在頁面裡，建議抽成資料檔。", createdAt: at(3))
    ]

    static func room(_ id: UUID, of flow: ProjectFlow, entries: [RoomEntry]) -> TeamRoom {
        var lounge = LoungeState(style: .meeting)
        lounge.handRaise = false
        var room = TeamRoom(title: "專案：\(flow.title)", participants: flow.members, lounge: lounge, projectID: flow.id, readFolder: flow.folder)
        room.id = id
        room.entries = entries
        room.updatedAt = at(3)
        return room
    }

    static func update(_ flow: inout ProjectFlow, _ id: UUID, _ change: (inout FlowTask) -> Void) {
        guard let index = flow.plan?.tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&flow.plan!.tasks[index])
    }

    /// The first round under way: one task done, `change` for the rest.
    static func running(_ change: (inout ProjectFlow) -> Void) -> SavedState {
        state(.executing) { flow in
            flow.plan!.rounds[0].status = .executing
            update(&flow, menu) {
                $0.status = .done
                $0.summary = "菜單整理成 `menu.json`，共 38 項。\n- 價格照現有頁面\n- 停售的 3 項沒有放進去"
                $0.changes = [FileChange(path: "menu.json", kind: .added)]
            }
            change(&flow)
        }
    }
}
