import Foundation
import XCTest
import AIROOMCore

/// The full public workstation has different launch, restore and observation wiring from
/// HeadlessDeskHost. Keep the commands and fixture assertions identical across those paths.
@MainActor
final class DeliveryReplayTests: XCTestCase {
    private static func workstation(store: LocalStateStore, runner: FakeCLIRunner,
                                    clock: (any DraftSaveScheduling)? = nil) -> WorkstationHost {
        let services = WorkstationServices(
            quotaReader: CountingQuotaReader(), stage: { SilentStage() },
            broadcast: RecordingBroadcast(), draftScheduler: clock,
            home: store.root.appendingPathComponent("isolated-home"), environment: [:])
        return WorkstationHost(store: store, runner: runner, services: services, startsBackgroundWork: false)
    }

    private var scenarios: DeskReplayScenarios {
        DeskReplayScenarios(test: self) { store, runner, clock in
            DeskReplayHost(workstation: Self.workstation(store: store, runner: runner, clock: clock))
        }
    }

    func testLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive() async throws {
        try await scenarios.checkLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive()
    }

    func testSettingsEditsReachTheArchiveWithoutStartingARequest() async throws {
        try await scenarios.checkSettingsEditsReachTheArchiveWithoutStartingARequest()
    }

    func testRecordedDeskAndRecovery() async throws {
        try await scenarios.checkRecordedDeskAndRecovery()
    }

    func testRestoreDoesNotReplaceARunningDeskOrCancelItsRequest() async throws {
        try await scenarios.checkRestoreDoesNotReplaceARunningDeskOrCancelItsRequest()
    }

    func testDraftTimerReplacesAndCancelsPendingSaves() async throws {
        try await scenarios.checkDraftTimerReplacesAndCancelsPendingSaves()
    }

    func testThreeLegacyFilesOnTwoColdStarts() async throws {
        try await checkMigration("legacy-state-0.2.49", members: 2, rooms: 1, commandRooms: 0, unreadable: 0)
        try await checkMigration("state-0.4.0", members: 2, rooms: 2, commandRooms: 0, unreadable: 0)
        try await checkMigration("state-0.6.0", members: 2, rooms: 2, commandRooms: 2, unreadable: 1)
    }

    func testThe070FileOnTwoColdStarts() async throws {
        try await checkMigration("state-0.7.0", members: 3, rooms: 3, commandRooms: 2, unreadable: 1)
    }

    private func checkMigration(_ name: String, members: Int, rooms: Int, commandRooms: Int, unreadable: Int) async throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("delivery-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try fm.removeItem(at: root) }
        let original = try Data(contentsOf: fixtures.appendingPathComponent(name + ".json"))
        let expected = try JSONDecoder().decode(SavedState.self, from: original)
        XCTAssertEqual(expected.members.count, members, name)
        XCTAssertEqual(expected.conversations.count, 1, name)
        XCTAssertEqual(expected.rooms.count, rooms, name)
        XCTAssertEqual(expected.commandRooms.rooms.count, commandRooms, name)
        XCTAssertEqual(expected.commandRooms.unreadable.count, unreadable, name)

        #if os(Windows)
        // The file conversion must be lossless even though opening the Windows
        // workstation subsequently interrupts a reply whose process is gone.
        let raw = root.appendingPathComponent("conversion", isDirectory: true)
        try fm.createDirectory(at: raw, withIntermediateDirectories: false)
        try original.write(to: raw.appendingPathComponent("state.json"), options: .withoutOverwriting)
        let store = try LocalStateStore(root: raw, protector: ReplayProtector())
        XCTAssertEqual(try store.load().conversations, expected.conversations, "\(name) conversion")
        XCTAssertEqual(try store.load().conversations, expected.conversations, "\(name) protected file")

        var onLaunch = expected
        if name == "state-0.7.0" {
            // Pin exactly one transition in this fixture, independently of StateRecovery.
            let id = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000103"))
            let topic = try XCTUnwrap(expected.conversations.first)
            let index = try XCTUnwrap(topic.messages.firstIndex { $0.id == id })
            XCTAssertEqual(topic.messages[index].role, .assistant)
            XCTAssertEqual(topic.messages[index].body, "Partial reply.")
            XCTAssertEqual(topic.messages[index].delivery, .inProgress)
            onLaunch.conversations[0].messages[index].delivery = .interrupted
        }
        #else
        let onLaunch = expected
        #endif
        // Only the first launch receives plaintext. The second must load the protected file.
        try original.write(to: root.appendingPathComponent("state.json"), options: .withoutOverwriting)
        try await checkColdStart(root: root, expected: onLaunch, label: "\(name) migration")
        try await checkColdStart(root: root, expected: onLaunch, label: "\(name) reopen")
    }

    private func checkColdStart(root: URL, expected: SavedState, label: String) async throws {
        let store = try LocalStateStore(root: root, protector: ReplayProtector())
        let runner = FakeCLIRunner([:])
        let host = Self.workstation(store: store, runner: runner)
        try await scenarios.waitFor { host.isLoaded }
        XCTAssertNil(host.initialLoadError, label)
        XCTAssertEqual(host.storage, .saved, label)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("state.json").path), label)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path), label)
        let topic = try XCTUnwrap(expected.conversations.first, label)
        for state in [host.archive, try store.load()] {
            XCTAssertEqual(state.rooms.map(\.id), expected.rooms.map(\.id), label)
            XCTAssertEqual(state.members.map(\.name), expected.members.map(\.name), label)
            let saved = try XCTUnwrap(state.conversations.first { $0.id == topic.id }, label)
            XCTAssertEqual(saved.messages, topic.messages, label)
            XCTAssertEqual(state.commandRooms.rooms.map(\.id), expected.commandRooms.rooms.map(\.id), label)
            XCTAssertEqual(state.commandRooms.unreadable, expected.commandRooms.unreadable, label)
        }
        host.stopAll()
        XCTAssertFalse(host.anythingRunning, label)
        XCTAssertTrue(runner.requests.isEmpty, label)
    }
}
