import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Not a cipher: only the same password opens it again.
struct PlainExportCrypto: PortableExportCryptography {
    func randomBytes(_ count: Int) throws -> Data { Data(count: count) }
    func encrypt(_ plaintext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data { Data(password.utf8) + [0] + plaintext }
    func decrypt(_ ciphertext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data {
        let key = Data(password.utf8) + [0]
        guard ciphertext.starts(with: key) else { throw PortableExportError.wrongPasswordOrDamaged }
        return Data(ciphertext.dropFirst(key.count))
    }
}

/// Remembers what the update check remembers, without a file in the owner's profile.
final class MemoryUpdateHistory: UpdateReminderHistory {
    var lastUpdateCheck: Date?
    var skippedUpdateVersion: String?
}

/// The settings page alone on a made-up workstation, with nothing real behind it: no
/// program, no network, no login folder outside its own.
@MainActor
final class SettingsBench {
    let root: URL, host: WorkstationHost, reports = HostReports()
    let page: SettingsPage
    private let client = HostClientDouble(), output: HostOutput, views: HostViews, commands = HostCommands()
    private var watch: HostWatch?
    /// What GitHub would answer. Nil: the check fails with `failure`.
    var release: ReleaseInfo?
    var failure: any Error = URLError(.notConnectedToInternet)
    var fetches = 0
    /// Everything the client was ever sent.
    private(set) var sent = ""

    init(_ state: SavedState, version: String = "0.7.0", folderUpdates: Bool = false,
         beforeOpen: (LocalStateStore) throws -> Void = { _ in },
         probe: @escaping OfficialCLIAccountChecks.Probe = { _, _ in .authenticated }) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-settings-\(UUID())", isDirectory: true)
        let store = try LocalStateStore(root: root, protector: PlainProtector(), exportCrypto: PlainExportCrypto())
        try store.save(state)
        try beforeOpen(store)
        var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: root, environment: [:])
        services.accountProbe = probe
        host = WorkstationHost(store: store, runner: IdleRunner(), services: services, startsBackgroundWork: false, outlets: reports.outlets)
        output = HostOutput { [client] in try client.take($0) }
        views = HostViews(output: output, pause: .milliseconds(1))
        let answer = Answer()
        page = SettingsPage(host: host, reports: reports, version: version,
                            updates: .init(fetch: { try await answer.get() }, history: folderUpdates ? nil : MemoryUpdateHistory()),
                            loginFolder: root.appendingPathComponent("login", isDirectory: true),
                            copies: root.appendingPathComponent("copies", isDirectory: true))
        page.add(to: views, commands)
        ShellPage(host: host).add(to: views, commands)
        answer.bench = self
        watch = HostWatch(host) { [views] in views.changed() }
        try await wait { self.host.isLoaded }
    }

    @MainActor private final class Answer {
        weak var bench: SettingsBench?
        func get() async throws -> ReleaseInfo {
            guard let bench else { throw CancellationError() }
            bench.fetches += 1
            guard let release = bench.release else { throw bench.failure }
            return release
        }
    }

    func remove() { client.leave(); try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func call(_ name: String, _ with: [String: Any] = [:]) async throws -> Any? {
        let line = try JSONSerialization.data(withJSONObject: ["with": with])
        let answer = switch commands.handler(for: name) {
        case .now(let body): try body(line)
        case .later(let body): try await body(line)
        case .queued(let body):
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<any Encodable, Error>) in
                do { try body(line) { continuation.resume(with: $0) } }
                catch { continuation.resume(throwing: error) }
            }
        case nil: throw HostError.unknownCall
        }
        struct Box: Encodable { let answer: WireValue }
        return (try JSONSerialization.jsonObject(with: HostWire.encode(Box(answer: WireValue(answer)))) as? [String: Any])?["answer"]
    }

    /// The code of the refusal, or nil when the call was carried out.
    func refusal(_ name: String, _ with: [String: Any] = [:]) async -> String? {
        do { try await call(name, with); return nil } catch { return (error as? HostError)?.code ?? "\(error)" }
    }

    /// Reply with the opaque identifier the client actually saw.
    func restoreAnswer() async throws -> [String: String] {
        #if os(Windows)
        let displayed = try await value("questionID", of: "restoreQuestion") as? String
        return ["questionID": try XCTUnwrap(displayed)]
        #else
        return [:]
        #endif
    }

    #if os(Windows)
    /// A synchronous change observer can answer again before the outer call returns.
    func immediateRefusal(_ name: String, _ with: [String: String]) -> String? {
        guard case .now(let handler) = commands.handler(for: name) else { return "missing" }
        do {
            _ = try handler(JSONSerialization.data(withJSONObject: ["with": with]))
            return nil
        } catch { return (error as? HostError)?.code ?? "other" }
    }
    #endif

    /// Everything a client that opens the view now is sent.
    func open(_ view: String = "settings") async throws -> [String: Any] {
        client.forget()
        try views.open(view, key: "")
        try await wait { self.client.views(view).contains { $0["reset"] as? Bool == true } }
        let line = client.views(view).last { $0["reset"] as? Bool == true }!
        views.close(view, key: "")
        sent += String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self)
        return line
    }

    func value(_ part: String, of view: String = "settings") async throws -> Any? { (try await open(view)["set"] as? [String: Any])?[part] }
    func look(_ part: String) async throws -> [String: Any]? { try await value(part) as? [String: Any] }
    func entries(_ list: String) async throws -> [[String: Any]] { Self.entries(list, in: try await open()) }

    static func entries(_ list: String, in line: [String: Any]) -> [[String: Any]] {
        let list = (line["lists"] as? [String: [String: Any]])?[list]
        let put = list?["put"] as? [String: [String: Any]] ?? [:]
        return (list?["order"] as? [String] ?? []).compactMap { put[$0] }
    }

    /// A backup under a name, and so with a date, that does not change from run to run.
    @discardableResult
    func backUp(_ stamp: String, number: Int, tags: String = "") async throws -> String {
        let folder = root.appendingPathComponent("backups", isDirectory: true)
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        try await call("settings.backUp")
        let made = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: folder.path).first { !before.contains($0) })
        let name = "AIROOM-backup-\(stamp)-\(SampleTestCase.id(number))\(tags).airoombackup"
        try FileManager.default.moveItem(at: folder.appendingPathComponent(made), to: folder.appendingPathComponent(name))
        try await call("settings.refreshBackups")
        return name
    }

    /// The saved file no longer opens, so a restore has to ask.
    func damageSavedFile() throws { try Data("not a saved state".utf8).write(to: root.appendingPathComponent("state.aesgcm")) }

    /// The page and the shell as `windows/AIROOMPictures` reads them, when samples are recorded.
    func record(_ name: String, tab: String, with other: String? = nil) async throws {
        var lines = [try await open("shell"), try await open()].map { tidy($0) as! [String: Any] }
        if let other { lines.append(try await open(other)) }
        #if os(Windows)
        // The restore card and the window must agree on the very same request.
        if let fields = lines[1]["set"] as? [String: Any], fields["questionID"] != nil {
            lines.append(tidy(try await open("restoreQuestion")) as! [String: Any])
        }
        #endif
        guard let folder = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] else { return }
        lines[1]["key"] = tab
        try JSONSerialization.data(withJSONObject: ["route": "settings", "key": tab, "lines": lines], options: [.sortedKeys, .prettyPrinted])
            .write(to: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".json"))
    }

    /// Without what differs on each run or names this computer.
    private func tidy(_ value: Any) -> Any {
        switch value {
        case let map as [String: Any]:
            var map = map.reduce(into: [String: Any]()) { $0[tidy($1.key) as! String] = tidy($1.value) }
            if map["bytes"] != nil { map["bytes"] = 48_210 }
            if map["exportedAt"] != nil { map["exportedAt"] = SampleTestCase.now.timeIntervalSince1970 * 1000 }
            #if os(Windows)
            if map["questionID"] != nil { map["questionID"] = SampleTestCase.id(77).uuidString }
            #endif
            if map["isUnverified"] as? Bool == true { map["createdAt"] = SampleTestCase.now.timeIntervalSince1970 * 1000 }
            return map
        case let list as [Any]: return list.map(tidy)
        case let text as String:
            return text.replacingOccurrences(of: root.path, with: "C:/Users/sample/AppData/Local/AI Room/data")
                .replacingOccurrences(of: #"AIROOM-backup-[^/]*-before-restore-unverified"#, with: "AIROOM-backup-2026-12-25T01-00-00Z-before-restore-unverified",
                                      options: .regularExpression)
        default: return value
        }
    }

    func wait(line: UInt = #line, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never ready", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}
