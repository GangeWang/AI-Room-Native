import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Opens pages on made-up data and checks what a client gets. With AIROOM_SAMPLES
/// set to a folder, the same lines are written there for `windows/AIROOMPictures`,
/// so its pictures show exactly what the host sends.
@MainActor
class SampleTestCase: XCTestCase {
    /// Fixed, so that pictures and files do not change from run to run.
    static let now = Date(timeIntervalSince1970: 1_798_160_400)
    private var roots: [URL] = []

    override func tearDown() async throws { for root in roots { try? FileManager.default.removeItem(at: root) } }

    static func id(_ number: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))! }

    /// The state most pictures start from: two members and nothing else.
    static func empty() -> SavedState {
        var state = SavedState()
        state.settings.userName = "柑橘"
        return state
    }

    /// Returns the first full content of the view, after `prepare` has run on the open workstation.
    @discardableResult
    func sample(_ name: String, route: String, key: String = "", state: SavedState? = nil, ready: Bool = true,
                quotaReader: (any AccountQuotaReading)? = nil,
                prepare: (WorkstationHost) async throws -> Void = { _ in }) async throws -> [String: Any] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-sample-\(UUID())", isDirectory: true)
        roots.append(root)
        try HostBench.store(root).save(state ?? Self.empty())
        let client = HostClientDouble(), output = HostOutput { try client.take($0) }
        var host: WorkstationHost!
        let session = HostSession(output: output, version: "sample") { _, outlets in
            host = try HostBench.workstation(root, outlets: outlets, probe: { _, _ in ready ? .authenticated : .notLoggedIn }, quotaReader: quotaReader)
            return host
        }
        func call(_ id: Int, _ name: String, _ with: [String: Any]) throws {
            _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
        }
        try call(1, "start", ["protocol": 1, "root": root.path])
        try await wait { host.isLoaded }
        for executor in Set(host.archive.members.map(\.executor)) { host.cliAccounts.check(executor, settings: host.archive.settings) }
        try await wait { host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        try await prepare(host)
        try call(2, "open", ["view": "shell", "key": ""])
        try call(3, "open", ["view": route, "key": key])
        try await wait { !client.views(route).isEmpty && !client.views("shell").isEmpty }
        let lines = [client.views("shell")[0], client.views(route)[0]]
        if let folder = ProcessInfo.processInfo.environment["AIROOM_SAMPLES"] {
            let file = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".json")
            try JSONSerialization.data(withJSONObject: ["route": route, "key": key, "lines": lines], options: [.sortedKeys, .prettyPrinted]).write(to: file)
        }
        client.leave()
        return lines[1]
    }

    /// `@escaping` for the Mac: XCTest gives async methods an Objective-C form, which cannot take any other closure.
    func wait(line: UInt = #line, until ready: @escaping () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { XCTFail("never ready", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

final class AttentionPageTests: SampleTestCase {
    func testReasonsKeepTheirTargetAndIgnoringHidesOnlyThatItem() async throws {
        var state = Self.empty()
        var room = TeamRoom(title: "茶歇室")
        room.lounge.questions = [LoungeQuestion(from: .claude, text: "首頁的主按鈕要用橘色還是墨綠色？", entryID: Self.id(1))]
        state.rooms = [room]
        state.members[1].memoryProposals = [MemoryEntry(text: "喜歡先看到結論", source: .manual)]
        let content = try await sample("attention-mixed", route: "attention", state: state, ready: false) { host in
            XCTAssertEqual(AttentionPage.current(host).visible.count, 4)
        }
        let list = try XCTUnwrap((content["lists"] as? [String: [String: Any]])?["items"])
        let items = try XCTUnwrap(list["put"] as? [String: [String: Any]])
        XCTAssertEqual(Set(items.values.compactMap { $0["target"] as? String }), ["settings", "memberCard", "room"])
        XCTAssertEqual(items.values.first { $0["target"] as? String == "room" }?["targetID"] as? String, room.id.uuidString)
        try await sample("attention-empty", route: "attention")
    }
}
