import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// One page, open in a client that keeps what the host sends. Members answer when the test says so,
/// and the clock stands still. It can write what it holds as a sample.
@MainActor
final class RoomBench {
    let root: URL, runner = DeskRunner(), client = HostClientDouble()
    private(set) var host: WorkstationHost!
    private var session: HostSession!
    private var lastID = 10
    let view: String, key: String

    init(_ view: String, key: String = "", state: SavedState, studio: HostStudio? = nil,
         bodies: LiveBodyServices? = nil) async throws {
        (self.view, self.key) = (view, key)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-room-\(UUID())", isDirectory: true)
        try HostBench.store(data).save(state)
        let output = HostOutput { [client] in try client.take($0) }
        session = HostSession(output: output, version: "test", studio: { studio }) { [self] _, outlets in
            var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: root, environment: [:], now: { SampleTestCase.now })
            if let studio { services.stage = { studio.stage }; services.broadcast = studio.obs }
            if let bodies {
                // Only a file-eligibility check. The supplied fake creates no process.
                services.bodyExecutable = { URL(fileURLWithPath: CommandLine.arguments[0]) }
                services.bodyServices = bodies
            }
            services.accountProbe = { _, _ in .authenticated }
            services.quotaReader = NoQuotas()
            host = WorkstationHost(store: try HostBench.store(data), runner: runner, services: services, startsBackgroundWork: false, outlets: outlets)
            return host
        }
        try await call("start", ["protocol": 1, "root": data.path])
        try await wait("loaded") { host.isLoaded }
        for executor in Set(host.archive.members.map(\.executor)) { host.cliAccounts.check(executor, settings: host.archive.settings) }
        try await wait("accounts") { host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        try await call("open", ["view": view, "key": key])
        try await wait(view) { !client.views(view).isEmpty }
    }

    var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    func close() {
        client.leave()
        session = nil
        host = nil
        try? FileManager.default.removeItem(at: root)
    }

    func simulateEOF() async { await session.finishAfterEOF(timeout: .seconds(1)) }

    // MARK: Calls

    @discardableResult
    func call(_ name: String, _ with: [String: Any] = [:]) async throws -> [String: Any] {
        lastID += 1
        let id = lastID
        _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
        try await wait("answer to \(name)") { client.answer(id) != nil }
        let answer = client.answer(id)!
        if let error = answer["error"] as? [String: Any] { throw HostError(error["code"] as? String ?? "", error["message"] as? String ?? "") }
        return answer["ok"] as? [String: Any] ?? [:]
    }

    @discardableResult
    func refused(_ name: String, _ with: [String: Any] = [:], code: String, line: UInt = #line) async throws -> String {
        do {
            let answer = try await call(name, with)
            XCTFail("\(name) was carried out: \(answer)", line: line)
        } catch let error as HostError {
            XCTAssertEqual(error.code, code, line: line)
            if code == "failed" { XCTAssertFalse(error.message.isEmpty, "The owner has to be told why.", line: line) }
            return error.message
        }
        return ""
    }

    func wait(_ what: String, line: UInt = #line, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never: \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// The next member to be asked, once there are `count` calls in all.
    func asked(_ count: Int, line: UInt = #line) async throws -> DeskRunner.Call {
        try await wait("call \(count)", line: line) { runner.calls.count >= count }
        XCTAssertEqual(runner.calls.count, count, line: line)
        return runner.calls[count - 1]
    }

    // MARK: What the client has

    /// The value of a part, put together from every line so far.
    func value(_ part: String) -> Any? {
        client.views(view).reversed().lazy.compactMap { ($0["set"] as? [String: Any])?[part] }.first.flatMap { $0 is NSNull ? nil : $0 }
    }
    func object(_ part: String) -> [String: Any] { value(part) as? [String: Any] ?? [:] }

    /// The entries of a list in order.
    func list(_ name: String) -> [[String: Any]] {
        var order: [String] = [], items: [String: [String: Any]] = [:]
        for line in client.views(view) {
            guard let list = (line["lists"] as? [String: [String: Any]])?[name] else { continue }
            if let new = list["order"] as? [String] { order = new }
            for (id, item) in list["put"] as? [String: [String: Any]] ?? [:] { items[id] = item }
        }
        return order.compactMap { items[$0] }
    }

    var notices: [String] { client.lines.filter { $0["event"] as? String == "notice" }.compactMap { ($0["with"] as? [String: Any])?["text"] as? String } }

    // MARK: Samples

    /// Asks for the pages afresh and writes them where AIROOMPictures finds them, with the pictures of the rooms.
    func sample(_ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] else { return }
        let routes = [("shell", ""), (view, key)]
        for (name, id) in routes { try await call("close", ["view": name, "key": id]) }
        client.forget()
        for (name, id) in routes { try await call("open", ["view": name, "key": id]) }
        // A previously scheduled delta can be delivered while close/open
        // is in flight. Only a reset for this exact route can stand on its own.
        func full(_ name: String, _ key: String) -> [String: Any]? {
            client.views(name).last { $0["reset"] as? Bool == true && $0["key"] as? String == key }
        }
        try await wait("sample") { full("shell", "") != nil && full(view, key) != nil }
        let shell = try XCTUnwrap(full("shell", ""))
        let page = try XCTUnwrap(full(view, key))
        let bytes = host.archive.rooms.flatMap(\.entries).flatMap(\.images).reduce(into: [String: String]()) {
            $0[$1.id.uuidString] = (try? host.state.persistence?.loadAttachment(id: $1.id))?.base64EncodedString()
        }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: [
            "route": view, "key": key, "lines": [shell, page], "attachments": bytes
        ], options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self)
        XCTAssertFalse(text.contains(NSUserName() + "/"), "A sample must not say where it was made.")
        try Data(text.utf8).write(to: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".json"))
    }
}

/// A small PNG that any decoder opens: one flat color, stored without compression.
enum TestPicture {
    static func png(_ size: Int = 48, _ color: (UInt8, UInt8, UInt8) = (224, 146, 72)) -> Data {
        func big(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        func crc(_ bytes: [UInt8]) -> UInt32 {
            ~bytes.reduce(UInt32.max) { sum, byte in
                (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xEDB8_8320 : value >> 1 }
            }
        }
        func chunk(_ name: String, _ data: [UInt8]) -> [UInt8] {
            let body = Array(name.utf8) + data
            return big(UInt32(data.count)) + body + big(crc(body))
        }
        // A cup on a ground of the color.
        let rows = (0..<size).flatMap { y -> [UInt8] in
            [0] + (0..<size).flatMap { x -> [UInt8] in
                let (u, v) = (x * 48 / size, y * 48 / size)
                let cup = (12...32).contains(u) && (16...34).contains(v) || (33...38).contains(u) && (20...28).contains(v)
                return cup ? [250, 244, 236] : [color.0, color.1, color.2]
            }
        }
        var packed: [UInt8] = [0x78, 0x01], at = 0
        while at < rows.count {
            let count = min(65_535, rows.count - at), isLast: UInt8 = at + count == rows.count ? 1 : 0
            packed += [isLast, UInt8(count & 255), UInt8(count >> 8), ~UInt8(count & 255), ~UInt8(count >> 8)] + rows[at..<(at + count)]
            at += count
        }
        let (a, b) = rows.reduce((UInt32(1), UInt32(0))) { sum, byte in
            let a = (sum.0 + UInt32(byte)) % 65_521
            return (a, (sum.1 + a) % 65_521)
        }
        packed += big(b << 16 | a)
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            + chunk("IHDR", big(UInt32(size)) + big(UInt32(size)) + [8, 2, 0, 0, 0]) + chunk("IDAT", packed) + chunk("IEND", []))
    }
}
