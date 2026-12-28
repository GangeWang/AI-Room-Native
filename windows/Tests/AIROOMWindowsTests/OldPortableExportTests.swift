import AIROOMCore
@testable import AIROOMWindowsStorage
import Foundation
import XCTest

/// Real .NET writers (1464f3b, windows-v0.3.0, 68b62e9), with the synthetic JSON
/// beside each export, attachment "AI", 2024-05-06 07:08:09Z, 10,000 rounds.
final class OldPortableExportTests: XCTestCase {
    private let password = "portable fixture password"
    private let crypto = WindowsExportCryptography()
    private let id = "11111111-2222-3333-4444-555555555555"

    private func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
    }

    func testNumericExportFromMain() throws { try compare("old-main") }
    func testNumericExportFromRelease() throws { try compare("old-0.3.0") }
    func testTextExportStillKeepsScheduleResultsAndDropsOBSAccess() throws { try compare("old-pr111") }

    private func compare(_ name: String) throws {
        let exported = try Data(contentsOf: fixture(name + ".airoomexport"))
        let opened = try PortableExportCodec.open(exported, password: password, using: crypto)
        var original = try OldAppState(Data(contentsOf: fixture(name + ".json"))).state
        XCTAssertTrue(original.liveStage.characters.contains { !$0.vtsToken.isEmpty })
        original.liveStage.obs.enabled = false
        original.liveStage.obs.password = ""
        original.liveStage.obs.output = .none
        original.liveStage.vtsEnabled = false
        for index in original.liveStage.characters.indices { original.liveStage.characters[index].vtsToken = "" }

        XCTAssertEqual(opened.version, 1)
        XCTAssertEqual(opened.createdAt, ISO8601DateFormatter().date(from: "2024-05-06T07:08:09Z"))
        XCTAssertEqual(opened.attachments, [id: Data("AI".utf8)])
        XCTAssertEqual(opened.state.settings, original.settings)
        XCTAssertEqual(opened.state.conversations, original.conversations)
        XCTAssertEqual(opened.state.members, original.members)
        XCTAssertEqual(opened.state.rooms, original.rooms)
        XCTAssertEqual(opened.state.roundtableTopics, original.roundtableTopics)
        XCTAssertEqual(opened.state.schedules, original.schedules)
        XCTAssertEqual(opened.state.scheduleRuns.map(\.outcome), [.failed])
        XCTAssertEqual(opened.state.projectFlows, original.projectFlows)
        XCTAssertFalse(opened.state.liveStage.obs.enabled)
        XCTAssertTrue(opened.state.liveStage.obs.password.isEmpty)
        XCTAssertEqual(opened.state.liveStage.obs.output, .none)
        XCTAssertEqual(opened.state.liveStage.obs.port, original.liveStage.obs.port)
        XCTAssertEqual(opened.state.liveStage, original.liveStage)
    }

    func testUnknownOrdinalBooleanFractionAndNameCannotSilentlyEmptyARoundtable() throws {
        let data = try Data(contentsOf: fixture("old-main.json"))
        var state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var topics = try XCTUnwrap(state["roundtableTopics"] as? [[String: Any]])
        XCTAssertFalse(topics.isEmpty)
        guard !topics.isEmpty else { return }
        for value in [-1, 99, true, 1.5, "future-status"] as [Any] {
            topics[0]["status"] = value
            state["roundtableTopics"] = topics
            let payload: [String: Any] = ["version": 1, "createdAt": 0, "attachments": [:], "state": state]
            let bytes = try JSONSerialization.data(withJSONObject: payload)
            XCTAssertThrowsError(try crypto.earlierExport(from: bytes), String(describing: value))
        }
    }

    func testOrdinaryExportsAreNotClassifiedByTextInMessagesOrUserNames() throws {
        var sample = SavedState()
        sample.settings.userName = "vtsPath and zCodePath"
        let body = PortableExport(state: sample, attachments: [:])
        XCTAssertNil(try crypto.earlierExport(from: JSONEncoder().encode(body)))
        let sealed = try PortableExportCodec.seal(body, password: password, rounds: 10_000, using: crypto)
        XCTAssertEqual(try PortableExportCodec.open(sealed, password: password, using: crypto), body)
    }

    func testWrongPasswordOrCorruptionStillFailsAuthentication() throws {
        let bytes = try Data(contentsOf: fixture("old-0.3.0.airoomexport"))
        var damaged = bytes
        damaged[damaged.count - 1] ^= 1
        for (payload, attempt) in [(bytes, "wrong password"), (damaged, password)] {
            XCTAssertThrowsError(try PortableExportCodec.open(payload, password: attempt, using: crypto)) {
                XCTAssertEqual($0 as? PortableExportError, .wrongPasswordOrDamaged)
            }
        }
    }

    func testImportBacksUpCurrentStateClearsProgramPathsAndRestoresTheAttachment() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: crypto)
        let initial = SavedState()
        try store.save(initial)
        let opened = try store.openPortable(fixture("old-0.3.0.airoomexport"), password: password)
        XCTAssertEqual(try store.load(), initial)
        XCTAssertFalse(opened.state.machineSettings.isEmpty)
        let restored = try store.importPortable(opened)
        XCTAssertTrue(restored.machineSettings.isEmpty)
        XCTAssertTrue(restored.liveStage.characters.allSatisfy { $0.vtsToken.isEmpty })
        XCTAssertFalse(restored.liveStage.vtsEnabled)
        XCTAssertEqual(restored.liveStage.obs.output, .none)
        XCTAssertEqual(restored.scheduleRuns.map(\.outcome), [.failed])
        XCTAssertEqual(try store.loadAttachment(id: XCTUnwrap(UUID(uuidString: id))), Data("AI".utf8))
        XCTAssertEqual(try store.load(), restored)
        XCTAssertEqual(store.backups().filter(\.beforeRestore).count, 1)
    }
}
