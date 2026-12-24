import Combine
import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

final class WorkbenchSharedStateTests: XCTestCase {
    @MainActor
    func testLaunchStepConnectsRunnerToTheObservedLedgerOnlyWhenRequested() async throws {
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(runner: runner)
        XCTAssertNil(runner.observer)
        model.lifecycle.host.installCallObserver()
        let send = try XCTUnwrap(runner.observer)
        send(.claude, .attempt)
        try await waitFor { model.archiveStore.callUsage(.claude).total == 1 }
        XCTAssertEqual(model.archiveStore.callUsage(.codex).total, 0)
        XCTAssertEqual(try store.load().calls, CallLedger())
    }

    @MainActor
    func testExistingWorkbenchObserversReceiveSharedStateChangesBeforeMutation() async throws {
        let (fixture, _) = try await makeFixture()
        let model = fixture.model
        var ownerNames: [String] = []
        var drafts: [String?] = []
        var running: [Bool] = []
        var messages: [String?] = []
        var forwarded = 0
        let navigation = model.objectWillChange.sink { forwarded += 1 }
        let subscription = Publishers.Merge3(model.archiveStore.objectWillChange, model.activity.objectWillChange,
                                             model.status.objectWillChange).sink {
            ownerNames.append(model.archiveStore.archive.settings.userName)
            drafts.append(model.desk.chatDrafts[.claude])
            running.append(model.activity.anythingRunning)
            messages.append(model.status.message)
        }

        fixture.state.archive.settings.userName = "Fixture owner"
        model.desk.chatDrafts[.claude] = "Fixture draft"
        fixture.activity.roomRunning = true
        model.status.message = "Fixture notice"

        XCTAssertEqual(ownerNames, ["", "Fixture owner", "Fixture owner", "Fixture owner"])
        XCTAssertEqual(drafts, ["", "", "Fixture draft", "Fixture draft"])
        XCTAssertEqual(running, [false, false, false, true])
        XCTAssertEqual(messages, [nil, nil, nil, nil])
        XCTAssertEqual(model.status.message, "Fixture notice")
        XCTAssertEqual(forwarded, 0)
        model.settingsRequest += 1
        XCTAssertEqual(forwarded, 1)
        withExtendedLifetime((navigation, subscription)) {}
    }

    @MainActor
    func testDebouncedSaveWritesCurrentDraftsAndAttachmentsForBothDesks() async throws {
        let (model, store) = try await makeModel()
        let attachment = ChatAttachment(fileName: "fixture.txt", kind: .text, mediaType: "text/plain", byteCount: 7)
        model.desk.chatDrafts[.claude] = "First edit"
        model.desk.draftChanged(.claude)
        model.desk.chatDrafts[.codex] = "Other desk"
        model.desk.chatAttachments[.codex] = [attachment]
        model.desk.draftChanged(.codex)
        model.desk.chatDrafts[.claude] = "Latest edit"
        model.desk.draftChanged(.claude)

        XCTAssertEqual(try store.load().conversations.first { $0.agent == .claude }?.draft, "")
        try await waitFor {
            let topics = try store.load().conversations
            return topics.first(where: { $0.agent == .claude })?.draft == "Latest edit"
                && topics.first(where: { $0.agent == .codex })?.draft == "Other desk"
                && topics.first(where: { $0.agent == .codex })?.draftAttachments == [attachment]
        }
    }

    @MainActor
    func testArchiveUpdatesStillApplyMemberDefaultsAndFileReleases() async throws {
        let runner = FakeCLIRunner([:])
        let (fixture, _) = try await makeFixture(runner: runner)
        let model = fixture.model
        let member = try XCTUnwrap(model.archiveStore.archive.members.firstIndex { $0.agent == .claude })
        fixture.state.archive.members[member].defaultModel = "fixture-model"
        XCTAssertEqual(runner.modelChoice(for: .claude).model, "fixture-model")

        let previous = model.archiveStore.archive.settings.releasedFiles
        defer { fixture.state.archive.settings.releasedFiles = previous }
        let release = ReleasedFile(folder: "/fixture", path: "sample.txt", digest: "synthetic-release-digest")
        fixture.state.archive.settings.releasedFiles.append(release)
        XCTAssertTrue(ReleasedFiles.shared.contains(release.digest))
        fixture.state.archive.settings.releasedFiles.removeAll { $0.digest == release.digest }
        XCTAssertFalse(ReleasedFiles.shared.contains(release.digest))
    }

    @MainActor
    func testRoomRoundtableAndBroadcastFlagsStillBlockRestore() async throws {
        let (fixture, _) = try await makeFixture()
        let model = fixture.model
        let flags: [ReferenceWritableKeyPath<ActivityState, Bool>] = [
            \.roomRunning, \.roundtableRunning, \.liveActive
        ]
        XCTAssertTrue(model.lifecycle.host.canRestore)
        for flag in flags {
            fixture.activity[keyPath: flag] = true
            XCTAssertTrue(model.activity.anythingRunning)
            XCTAssertFalse(model.lifecycle.host.canRestore)
            fixture.activity[keyPath: flag] = false
            XCTAssertFalse(model.activity.anythingRunning)
            XCTAssertTrue(model.lifecycle.host.canRestore)
        }
    }

    @MainActor
    func testRestoreObserversFollowActivityAndOBSUntilCleanupFinishes() async throws {
        let (fixture, _) = try await makeFixture()
        let model = fixture.model
        let store = model.lifecycle
        let obs = model.live.obs
        var observed: [Bool] = []
        let token = store.objectWillChange.sink { observed.append(store.host.canRestore) }
        defer { token.cancel() }

        fixture.activity.liveActive = true
        fixture.activity.liveActive = false
        XCTAssertEqual(observed, [true, false])
        observed.removeAll()
        obs.director.showStarted(.init(enabled: true, output: .record), topic: "4B")
        XCTAssertFalse(store.host.canRestore)
        XCTAssertEqual(observed, [false])
        obs.director.showEnded()
        try await waitFor { !obs.showInProgress }
        XCTAssertTrue(store.host.canRestore)
        XCTAssertEqual(observed, [false, true])
    }

    @MainActor
    func testServiceStoresNotifyTheirOwnReadersWithoutRefreshingNavigation() async throws {
        let (model, _) = try await makeModel()
        var events = [String]()
        var tokens = Set<AnyCancellable>()
        model.objectWillChange.sink { events.append("navigation") }.store(in: &tokens)
        model.updates.objectWillChange.sink { events.append("update") }.store(in: &tokens)
        model.cliAccounts.objectWillChange.sink { events.append("account") }.store(in: &tokens)
        model.modelCatalogs.objectWillChange.sink {
            events.append(model.modelCatalogs.service.loading.isEmpty ? "idle" : "loading")
        }.store(in: &tokens)
        // Drive the account callback directly: no sign-in probe or network request.
        model.cliAccounts.service.onChange?()
        model.dismissUpdate()
        model.refreshModelCatalogs([.claude])
        XCTAssertEqual(events, ["account", "update", "idle"])
        try await waitFor { model.modelCatalogs.service.loading.isEmpty }
        XCTAssertEqual(events, ["account", "update", "idle", "loading"])
        withExtendedLifetime(tokens) {}
    }

    @MainActor
    func testMemberEditsAreRefusedWhileTheStateCannotBeSaved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-shared-state-\(UUID())", isDirectory: true)
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try store.save(SavedState())
        try Data("damaged fixture".utf8).write(to: root.appendingPathComponent("state.aesgcm"))
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        let before = model.archiveStore.archive.members
        var edited = try XCTUnwrap(before.first)
        edited.name = "Fixture rename"
        model.updateMember(edited)
        XCTAssertEqual(model.archiveStore.archive.members, before)
    }

    @MainActor
    private func makeModel(runner: FakeCLIRunner = FakeCLIRunner([:])) async throws -> (WorkbenchModel, LocalStateStore) {
        let (fixture, store) = try await makeFixture(runner: runner)
        return (fixture.model, store)
    }

    @MainActor
    private func makeFixture(runner: FakeCLIRunner = FakeCLIRunner([:])) async throws -> (WorkbenchFixture, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-shared-state-\(UUID())", isDirectory: true)
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let fixture = WorkbenchFixture(store: store, runner: runner)
        let model = fixture.model
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (fixture, store)
    }

    @MainActor
    private func waitFor(_ condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for shared workbench state.")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
