import AIROOMCore
#if os(Windows)
import AIROOMFiles
#endif
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// A member that answers when the test says so.
final class DeskRunner: CLIRunning, CodexPDFSupport, @unchecked Sendable {
    var rendersCodexPDF = false
    struct Call { let agent: MemberID, prompt: String, folder: String, options: CLIRunOptions, progress: (String) -> Void }
    var observer: (@Sendable (MemberID, CallEvent) -> Void)?
    var models: [ModelChoice] = []
    private let lock = NSLock()
    private typealias Reply = CheckedContinuation<CLIRunResult, any Error>
    private enum Launch { case reserved, cancelled }
    private var launching: [UUID: Launch] = [:]
    private var waiting: [(id: UUID, reply: Reply)] = []
    private var made: [Call] = []
    private var reservationCount = 0
    var reservations: Int { lock.withLock { reservationCount } }
    var calls: [Call] { lock.withLock { made } }
    /// Runs in the member's folder before it answers, like the edits a member makes.
    var edits: (URL) throws -> Void = { _ in }
    var acceptsStop = true
    /// A stopped program may take its time. It then stays until the test calls `quit()`.
    var quitsAtOnce = true
    private var leaving: [Reply] = []
    private var programs: [MemberID: Executor] = [:]

    func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String) {
        lock.withLock { programs[agent] = Executor(rawValue: executorName) ?? .unavailable }
    }
    func executor(for agent: MemberID) -> Executor { lock.withLock { programs[agent] ?? .claude } }
    func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
    func reserve(_ id: UUID) {
        lock.withLock {
            reservationCount += 1
            if launching[id] == nil { launching[id] = .reserved }
        }
    }

    // The host may stop a run before its continuation exists. Never give
    // another member's outstanding request that cancellation.
    func cancel(id: UUID) -> Bool {
        guard acceptsStop else { return false }
        var reply: Reply?
        let accepted = lock.withLock {
            if launching[id] != nil { launching[id] = .cancelled; return true }
            guard let i = waiting.firstIndex(where: { $0.id == id }) else { return false }
            reply = waiting.remove(at: i).reply
            if !quitsAtOnce, let last = reply { leaving.append(last); reply = nil }
            return true
        }
        reply?.resume(throwing: NativeCLIError.cancelled)
        return accepted
    }
    func quit() {
        lock.withLock { defer { leaving = [] }; return leaving }.forEach { $0.resume(throwing: NativeCLIError.cancelled) }
    }

    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings, fallbackWorkspace: URL, access: ExecutionAccess,
                     options: CLIRunOptions, onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        defer { lock.withLock { launching[id] = nil } }
        let cancelled = lock.withLock {
            if launching[id] == .cancelled { return true }
            launching[id] = .reserved
            return false
        }
        if cancelled { throw NativeCLIError.cancelled }
        try edits(URL(fileURLWithPath: settings.workspacePath))
        return try await withCheckedThrowingContinuation { next in
            let stopped = lock.withLock {
                guard launching.removeValue(forKey: id) != .cancelled else { return true }
                made.append(Call(agent: agent, prompt: prompt, folder: settings.workspacePath, options: options, progress: onUpdate))
                waiting.append((id, next))
                return false
            }
            if stopped { next.resume(throwing: NativeCLIError.cancelled) }
        }
    }
    func answer(_ result: Result<CLIRunResult, any Error>) {
        lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst().reply }?.resume(with: result)
    }
    func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { models }
    func codexModels(settings: NativeSettings) async throws -> [ModelChoice] { [] }
    func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
}

/// One desk, open in a client that keeps what the host sends. It can write what it holds as a sample.
@MainActor
final class DeskBench {
    let root: URL, runner = DeskRunner(), client = HostClientDouble()
    private(set) var host: WorkstationHost!
    private var session: HostSession!
    private var lastID = 10
    let agent: MemberID

    init(_ state: SavedState, agent: MemberID = .claude, restoringDesk: URL? = nil,
         draftScheduler: (any DraftSaveScheduling)? = nil, exportCrypto: (any PortableExportCryptography)? = nil) async throws {
        self.agent = agent
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-desk-\(UUID())", isDirectory: true)
        try HostBench.store(data).save(state)
        if let restoringDesk {
            try FileManager.default.copyItem(at: restoringDesk, to: data.appendingPathComponent("desk"))
        }
        let output = HostOutput { [client] in try client.take($0) }
        session = HostSession(output: output, version: "test") { [self] _, outlets in
            var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: root, environment: [:])
            services.accountProbe = { _, _ in .authenticated }
            #if !os(Windows)
            // On Windows the production recycle area already belongs to this isolated data directory.
            services.deskWorkspace = try DeskWorkspace(root: data.appendingPathComponent("desk", isDirectory: true), trashSnapshot: trash)
            #endif
            services.draftScheduler = draftScheduler
            let store = try LocalStateStore(root: data, protector: PlainProtector(), exportCrypto: exportCrypto)
            host = WorkstationHost(store: store, runner: runner, services: services, startsBackgroundWork: false, outlets: outlets)
            return host
        }
        try await call("start", ["protocol": 1, "root": data.path])
        try await wait("loaded") { host.isLoaded }
        for executor in Set(host.archive.members.map(\.executor)) { host.cliAccounts.check(executor, settings: host.archive.settings) }
        try await wait("accounts") { host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        try await call("open", ["view": "desk", "key": agent.rawValue])
        try await wait("desk") { !client.views("desk").isEmpty }
    }

    var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    func close() {
        client.leave()
        session = nil
        host = nil
        #if os(Windows)
        try? WorkspaceCopies().remove(root)
        #else
        try? FileManager.default.removeItem(at: root)
        #endif
    }

    #if !os(Windows)
    /// Nothing of the test reaches the computer's own trash.
    private nonisolated func trash(_ item: URL) throws -> URL {
        // The round and the copy share a UUID. Like a real bin, keep both.
        let bin = root.appendingPathComponent("trash/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let place = bin.appendingPathComponent(item.lastPathComponent)
        try FileManager.default.moveItem(at: item, to: place)
        return place
    }
    #endif

    // MARK: Calls

    @discardableResult
    func call(_ name: String, _ with: [String: Any] = [:]) async throws -> [String: Any] {
        try await response(name, with) as? [String: Any] ?? [:]
    }

    func response(_ name: String, _ with: [String: Any]) async throws -> Any? {
        lastID += 1
        let id = lastID
        _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
        try await wait("answer to \(name)") { client.answer(id) != nil }
        let answer = client.answer(id)!
        if let error = answer["error"] as? [String: Any] { throw HostError(error["code"] as? String ?? "", error["message"] as? String ?? "") }
        return answer["ok"]
    }

    /// A call about the open desk.
    @discardableResult
    func desk(_ name: String, _ with: [String: Any] = [:]) async throws -> [String: Any] {
        try await call("desk." + name, with.merging(["agent": agent.rawValue]) { given, _ in given })
    }

    func refused(_ name: String, _ with: [String: Any] = [:], code: String, line: UInt = #line) async throws {
        do {
            let answer = try await desk(name, with)
            XCTFail("\(name) was carried out: \(answer)", line: line)
        } catch let error as HostError {
            XCTAssertEqual(error.code, code, line: line)
        }
    }

    func wait(_ what: String, line: UInt = #line, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never: \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: What the client has

    /// The value of a part, put together from every line so far.
    func value(_ part: String) -> Any? {
        client.views("desk").reversed().lazy.compactMap { ($0["set"] as? [String: Any])?[part] }.first.flatMap { $0 is NSNull ? nil : $0 }
    }
    func object(_ part: String) -> [String: Any] { value(part) as? [String: Any] ?? [:] }

    /// The entries of a list in order.
    func list(_ name: String) -> [[String: Any]] {
        var order: [String] = [], items: [String: [String: Any]] = [:]
        for line in client.views("desk") {
            guard let list = (line["lists"] as? [String: [String: Any]])?[name] else { continue }
            if let new = list["order"] as? [String] { order = new }
            for (id, item) in list["put"] as? [String: [String: Any]] ?? [:] { items[id] = item }
        }
        return order.compactMap { items[$0] }
    }

    // MARK: Samples

    /// Asks for the pages afresh and writes them where AIROOMPictures finds them. Pictures among the
    /// attachments go along; places on this computer do not.
    func sample(_ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] else { return }
        let views = [("shell", ""), ("desk", agent.rawValue)]
        for (view, key) in views { try await call("close", ["view": view, "key": key]) }
        client.forget()
        for (view, key) in views { try await call("open", ["view": view, "key": key]) }
        try await wait("sample") { client.samplePages(views) != nil }
        let pages = try XCTUnwrap(client.samplePages(views))
        let pictures = (host.archive.conversations.flatMap { $0.messages.flatMap(\.attachments) } + host.attachments(for: agent)).filter { $0.kind == .image }
        let bytes = pictures.reduce(into: [String: String]()) { $0[$1.id.uuidString] = (try? host.state.persistence?.loadAttachment(id: $1.id))?.base64EncodedString() }
        var text = String(decoding: try JSONSerialization.data(withJSONObject: [
            "route": "desk", "key": agent.rawValue, "lines": pages, "attachments": bytes
        ], options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self)
        for place in Set([root.path, root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]) {
            text = text.replacingOccurrences(of: place, with: "C:/範例")
        }
        XCTAssertFalse(text.contains(NSUserName() + "/"), "A sample must not say where it was made.")
        try Data(text.utf8).write(to: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".json"))
    }
}
