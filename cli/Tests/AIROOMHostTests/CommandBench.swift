@testable import AIROOMCore
import AIROOMCommandWire
#if os(Windows)
import AIROOMFiles
#endif
@testable import AIROOMHostKit
import AIROOMGit
import AIROOMIdentity
import Foundation
import XCTest

/// The commander's conversation without a CLI. Each message waits until the test lets the turn end.
final class QuietCommander: CommanderSession, @unchecked Sendable {
    var onReply: (@Sendable (String) -> Void)?
    var onNote: (@Sendable (String) -> Void)?
    var onExit: (@Sendable (String) -> Void)?
    let plan: AgentSessionPlan
    private let lock = NSLock()
    private var said: [String] = [], isStopped = false, waiting: CheckedContinuation<AgentTurnOutcome, Never>?

    init(plan: AgentSessionPlan) { self.plan = plan }

    var messages: [String] { lock.withLock { said } }
    func start() async throws {}
    func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
        await withCheckedContinuation { next in
            let isOver = lock.withLock { () -> Bool in
                guard !isStopped else { return true }
                said.append(text)
                waiting = next
                return false
            }
            if isOver { next.resume(returning: .notSent) }
        }
    }
    func endTurn(_ reply: String? = nil) {
        if let reply { onReply?(reply) }
        take()?.resume(returning: .completed)
    }
    func stop() {
        lock.withLock { isStopped = true }
        take()?.resume(returning: .completionUnconfirmed)
    }
    private func take() -> CheckedContinuation<AgentTurnOutcome, Never>? { lock.withLock { defer { waiting = nil }; return waiting } }

    /// The tool server as Claude Code would start it: from the configuration it was given.
    func toolServer() throws -> MCPServerLaunch {
        let arguments = plan.claudeArguments
        let index = try XCTUnwrap(arguments.firstIndex(of: "--mcp-config"))
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: [String: [String: Any]]])
        let server = try XCTUnwrap(config["mcpServers"]?["command"])
        return MCPServerLaunch(command: try XCTUnwrap(server["command"] as? String), arguments: try XCTUnwrap(server["args"] as? [String]),
                               environment: plan.claudeEnvironment)
    }
}

struct NoPullRequests: PullRequestOpening {
    var isAvailable = true
    func open(branch: String, title: String, body: String, repository: String?, in directory: URL) throws -> String {
        "https://github.com/sample/tea-shop-site/pull/12"
    }
}

/// Command rooms in a client that keeps what the host sends. Git is the real one, on a made-up
/// project; commanders and members only do what the test says. No CLI is ever started.
@MainActor
final class CommandBench {
    let root: URL, runner = DeskRunner(), client = HostClientDouble()
    private(set) var host: WorkstationHost!
    private(set) var commanders: [QuietCommander] = []
    private var session: HostSession!
    private lazy var output = HostOutput { [client] in try client.take($0) }
    private var lastID = 10
    var project: URL { root.appendingPathComponent("tea-shop-site", isDirectory: true) }
    var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    init(_ state: SavedState? = nil, tool: @escaping () -> URL? = { URL(fileURLWithPath: "/not-started/airoom-command") },
         delivery: CommandRoomDelivery? = nil, useSystemTrash: Bool = false) async throws {
        // Without links on the way, as Git names it.
        #if os(Windows)
        let temporary = FileManager.default.temporaryDirectory
        #else
        // A socket's path has to stay near 100 bytes; the Mac's own temporary folder uses up half of that.
        let temporary = URL(fileURLWithPath: "/tmp", isDirectory: true)
        #endif
        let folder = temporary.appendingPathComponent("airoom-command-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: WorktreePath.resolve(folder.path, hops: 0) ?? folder.path, isDirectory: true)
        try HostBench.store(data).save(state ?? Self.team())
        session = HostSession(output: output, version: "test") { [self] _, outlets in
            var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: root, environment: [:])
            services.accountProbe = { _, _ in .authenticated }
            services.quotaReader = NoQuotas()
            services.commandRooms.socketFolder = root
            services.commandRooms.toolExecutable = tool
            services.commandRooms.makeCommander = { [weak self] _, _, plan, _, _, _ in
                let commander = QuietCommander(plan: plan)
                self?.commanders.append(commander)
                return commander
            }
            services.commandRooms.delivery = delivery ?? CommandRoomDelivery(pullRequests: NoPullRequests())
            // Nothing of the test reaches the computer's own Recycle Bin.
            if !useSystemTrash {
                services.commandRooms.moveAside = { [root] item in
                    #if os(Windows)
                    try SystemTrash().checkForRecycle(item)
                    #endif
                    try FileManager.default.moveItem(at: item, to: root.appendingPathComponent("aside-\(UUID())"))
                }
            }
            host = WorkstationHost(store: try HostBench.store(data), runner: runner, services: services, startsBackgroundWork: false, outlets: outlets)
            return host
        }
        do {
            try await call("start", ["protocol": 1, "root": data.path])
            try await wait("loaded") { host.isLoaded }
            try await call("open", ["view": "command-rooms", "key": ""])
            try await wait("list") { !client.views("command-rooms").isEmpty }
        } catch {
            close()
            throw error
        }
    }

    /// Both members run on Claude Code: the core lets no Codex worker into a temporary folder, where tests are.
    static func team() -> SavedState {
        var state = SampleTestCase.empty()
        for index in state.members.indices { state.members[index].executor = .claude }
        return state
    }

    func close() {
        host?.commands.stopAll()
        client.leave()
        output.close()
        session = nil
        host = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// A project with one commit, as an owner has it.
    func makeProject() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: GitProcessRunner.installed.path), "git is not installed")
        try write("<a href=menu.html>菜單</a>\n", "index.html")
        try write("舊菜單\n", "old/menu-2019.html")
        try await CommandWorktree().ownerRepository.initializeRepository(at: project, excluding: [])
    }
    func write(_ text: String, _ path: String, in folder: URL? = nil) throws {
        let file = (folder ?? project).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    @discardableResult
    func git(_ arguments: String...) throws -> String {
        let result = try GitProcessRunner().run(arguments, in: project, input: nil)
        XCTAssertTrue(result.succeeded, "git \(arguments): \(result.stderr)")
        return result.output
    }

    // MARK: Calls

    struct Request {
        let id: Int
        let name: String
        let entered: ContinuousClock.Instant
        let replies: AsyncStream<ContinuousClock.Instant>
    }

    /// Subscribe before dispatch. The host can answer before the caller starts waiting.
    func ask(_ name: String, _ with: [String: Any]) throws -> Request {
        lastID += 1
        let data = try JSONSerialization.data(withJSONObject: ["id": lastID, "call": name, "with": with])
        let replies = client.observeReply(lastID)
        let decision = with["approve"] as? Bool
        let label = name + (decision.map { $0 ? " approve" : " reject" } ?? "")
        let request = Request(id: lastID, name: label, entered: .now, replies: replies)
        XCTAssertTrue(session.receive(data), "Session ended during \(label) id=\(lastID)")
        return request
    }

    /// The time for the reply runs from the request, or from `start` when the test itself held the reply back until then.
    func answer(_ request: Request, since start: ContinuousClock.Instant? = nil) async throws -> [String: Any] {
        let id = request.id
        let deadline = (start ?? request.entered) + .seconds(30)
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            client.finishObservingReply(id)
        }
        defer {
            timer.cancel()
            client.finishObservingReply(id)
        }
        var replies = request.replies.makeAsyncIterator()
        let arrived = await replies.next()
        let label = "\(request.name) id=\(id)"
        guard let arrived, arrived <= deadline else {
            XCTFail("No timely reply to \(label) host.receive=\(request.entered) after \(request.entered.duration(to: .now))")
            throw CancellationError()
        }
        if request.name.hasPrefix("commandRooms.decide ") {
            print("\(label) host.receive=\(request.entered) client.reply=\(arrived) elapsed=\(request.entered.duration(to: arrived))")
        }
        let answer = try XCTUnwrap(client.answer(id), "Missing reply to \(label)")
        if let error = answer["error"] as? [String: Any] { throw HostError(error["code"] as? String ?? "", error["message"] as? String ?? "") }
        return answer["ok"] as? [String: Any] ?? [:]
    }
    @discardableResult
    func call(_ name: String, _ with: [String: Any] = [:]) async throws -> [String: Any] { try await answer(ask(name, with)) }

    /// A call about a room, which has to be refused.
    @discardableResult
    func refused(_ name: String, _ with: [String: Any], code: String, line: UInt = #line) async throws -> String {
        do {
            let answer = try await call("commandRooms." + name, with)
            XCTFail("\(name) was carried out: \(answer)", line: line)
        } catch let error as HostError {
            XCTAssertEqual(error.code, code, error.message, line: line)
            XCTAssertFalse(error.message.isEmpty, line: line)
            return error.message
        }
        return ""
    }

    func open(_ room: UUID) async throws {
        try await call("open", ["view": "command-room", "key": room.uuidString])
        try await wait("room") { !client.views("command-room").isEmpty }
    }
    /// A room that works on the project: its workspace is there and the commander has the goal.
    func startRoom(members: [String] = ["Claude Code", "Codex"], budget: Int = 30) async throws -> UUID {
        let made = try await call("commandRooms.create", ["title": "整理舊頁面", "goal": "把沒人用的舊頁面清掉。", "folder": project.path,
                                                          "commander": "Claude Code", "members": members, "budget": budget])
        let id = try XCTUnwrap(UUID(uuidString: made["room"] as? String ?? ""))
        try await open(id)
        try await call("commandRooms.start", ["room": id.uuidString])
        try await wait("goal") { commanders.last?.messages.isEmpty == false }
        return id
    }

    func wait(_ what: String, line: UInt = #line, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never: \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: Tools, as a program on the other side of the pipe calls them

    /// One call, without the companion program. The answer's text, with "ERROR: " before a refusal.
    func tool(_ name: String, _ arguments: [String: Any], of server: MCPServerLaunch, as kind: CommandTools.Server) async throws -> String {
        let path = try XCTUnwrap(server.arguments.firstIndex(of: "--socket").map { server.arguments[$0 + 1] })
        let link = CommandLinkClient(path: path, secret: server.environment[CommandLinkMessage.secretVariable] ?? "", server: kind)
        defer { link.close() }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        return try await withCheckedThrowingContinuation { next in
            let once = NSLock()
            nonisolated(unsafe) var waiting: CheckedContinuation<String, any Error>? = next
            @Sendable func end(_ result: Result<String, any Error>) { once.withLock { defer { waiting = nil }; return waiting }?.resume(with: result) }
            link.onReply = { end(.success(($0.isError == true ? "ERROR: " : "") + ($0.text ?? ""))) }
            link.onLost = { _ in end(.failure(CancellationError())) }
            if !link.send(CommandLinkMessage(kind: .call, id: "1", tool: name, arguments: json)) { end(.failure(CocoaError(.fileNoSuchFile))) }
        }
    }

    // MARK: What the client has

    func value(_ part: String, in view: String = "command-room") -> Any? {
        client.views(view).reversed().lazy.compactMap { ($0["set"] as? [String: Any])?[part] }.first.flatMap { $0 is NSNull ? nil : $0 }
    }
    func object(_ part: String, in view: String = "command-room") -> [String: Any] { value(part, in: view) as? [String: Any] ?? [:] }
    func list(_ name: String, in view: String = "command-room") -> [[String: Any]] {
        var order: [String] = [], items: [String: [String: Any]] = [:]
        for line in client.views(view) {
            guard let list = (line["lists"] as? [String: [String: Any]])?[name] else { continue }
            if let new = list["order"] as? [String] { order = new }
            for (id, item) in list["put"] as? [String: [String: Any]] ?? [:] { items[id] = item }
        }
        return order.compactMap { items[$0] }
    }

    // MARK: Samples

    /// Asks for the pages afresh and writes them where AIROOMPictures finds them.
    func sample(_ name: String, key: String = "", room: UUID? = nil) async throws {
        guard let folder = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] else { return }
        let views = [("shell", ""), ("command-rooms", key)] + (room.map { [("command-room", $0.uuidString)] } ?? [])
        for (view, key) in views { try await call("close", ["view": view, "key": key]) }
        client.forget()
        for (view, key) in views { try await call("open", ["view": view, "key": key]) }
        try await wait("sample") { client.samplePages(views) != nil }
        let pages = try XCTUnwrap(client.samplePages(views))
        var text = String(decoding: try JSONSerialization.data(withJSONObject: ["route": "command-rooms", "key": key, "lines": pages],
                                                              options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self)
        for place in Set([root.path, root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]) {
            text = text.replacingOccurrences(of: place, with: "C:/範例")
        }
        XCTAssertFalse(text.contains(NSUserName() + "/"), "A sample must not say where it was made.")
        try Data(text.utf8).write(to: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".json"))
    }
}
