import Combine
import CryptoKit
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

actor TestOBS: OBSControlClient {
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var calls: [String] = []
    var recording: Bool
    var streaming: Bool
    private let pauseOn: String?
    private var stopFails: Bool
    private let lateStart: Bool
    private let delayedActivation: Bool
    private let statusUnavailableAfterStart: Bool
    private var failNextStatus = false
    private var alive = true
    private var connectionLost: (@Sendable () -> Void)?
    private var outputEvent: (@Sendable (OBSOutputEvent) -> Void)?
    private var lifecycles: [OBSOutputEvent.Output: UUID] = [:]
    private var lateReplies: [OBSOutputEvent.Output: @Sendable (OBSStartReply) -> Void] = [:]

    init(recording: Bool = false, pauseOn: String? = nil, stopFails: Bool = false,
         lateStart: Bool = false, statusUnavailableAfterStart: Bool = false, delayedActivation: Bool = false) {
        self.recording = recording
        self.streaming = false
        self.delayedActivation = delayedActivation
        self.pauseOn = pauseOn
        self.stopFails = stopFails
        self.lateStart = lateStart
        self.statusUnavailableAfterStart = statusUnavailableAfterStart
    }

    func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String {
        guard alive else { throw OBSError.disconnected }
        return "test"
    }
    func disconnect() async {}
    func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async { connectionLost = handler }
    func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async { outputEvent = handler }

    func active(_ output: OBSOutputEvent.Output) -> Bool { output == .record ? recording : streaming }

    func setActive(_ output: OBSOutputEvent.Output, _ active: Bool) {
        if active { lifecycles[output] = UUID() }
        let lifecycle = lifecycles[output]
        outputEvent?(.init(output: output, state: active ? .starting : .stopping, lifecycle: lifecycle))
        if output == .record { recording = active } else { streaming = active }
        outputEvent?(.init(output: output, state: active ? .started : .stopped, lifecycle: lifecycle))
        if !active { lifecycles.removeValue(forKey: output) }
    }

    func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                     onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {
        do {
            _ = try await request("Start\(output.rawValue)", [:], timeout: timeout)
            onReply(.accepted)
        } catch let error as OBSError {
            if case .timedOut = error { lateReplies[output] = onReply }
            throw error
        }
    }

    func replyToStart(_ output: OBSOutputEvent.Output, _ reply: OBSStartReply) {
        lateReplies.removeValue(forKey: output)?(reply)
    }

    func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {
        guard lifecycles[output] == lifecycle else { throw OBSError.disconnected }
        _ = try await request("Stop\(output.rawValue)", [:], timeout: timeout)
    }

    func quit() {
        recording = false
        streaming = false
        dropConnection()
    }

    func dropConnection() {
        alive = false
        lifecycles.removeAll()
        connectionLost?()
    }

    func reopen(recording: Bool) {
        alive = true
        self.recording = recording
    }

    func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
        if type == pauseOn, !calls.contains(type) {
            await withCheckedContinuation {
                waiters[type] = $0
                calls.append(type)
            }
        } else {
            calls.append(type)
        }
        guard alive else { throw OBSError.disconnected }
        if type == "GetCurrentProgramScene" {
            return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
        }
        for output in OBSOutputEvent.Output.allCases {
            if type == "Get\(output.rawValue)Status" {
                if failNextStatus {
                    failNextStatus = false
                    throw OBSError.timedOut(type)
                }
                return .object(["outputActive": .bool(active(output))])
            }
            if type == "Start\(output.rawValue)" {
                if !delayedActivation { setActive(output, true) }
                failNextStatus = statusUnavailableAfterStart
                if lateStart { throw OBSError.timedOut(type) }
            }
            if type == "Stop\(output.rawValue)" {
                if stopFails {
                    stopFails = false
                    throw OBSError.timedOut(type)
                }
                setActive(output, false)
            }
        }
        return .object([:])
    }

    func received(_ type: String) -> Bool { calls.contains(type) }
    func receivedCount(_ type: String) -> Int { calls.count { $0 == type } }
    func release(_ type: String) { waiters.removeValue(forKey: type)?.resume() }
}

struct TestStateProtector: StateProtector {
    let key = SymmetricKey(size: .bits256)

    func seal(_ plaintext: Data) throws -> Data {
        guard let data = try AES.GCM.seal(plaintext, using: key).combined else {
            throw StateProtectionError.invalidCiphertext
        }
        return data
    }

    func open(_ ciphertext: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: key)
    }
}

final class RecoveryTests: XCTestCase {
    @MainActor
    private func waitFor(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await predicate()) {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    func testManualRecoveryClearsPersistedSessionWhenCopyMustBeRebuilt() async throws {
        try await verifyManualRecoverySession(incompleteCopy: true)
    }

    @MainActor
    func testManualRecoveryKeepsSessionWhenTheSameCopySurvives() async throws {
        try await verifyManualRecoverySession(incompleteCopy: false)
    }

    @MainActor
    private func verifyManualRecoverySession(incompleteCopy: Bool) async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = folder.appendingPathComponent("original")
        let trash = folder.appendingPathComponent("fixture-trash")
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: original.appendingPathComponent("answer.txt"))
        let store = try LocalStateStore(root: folder.appendingPathComponent("state"), protector: TestStateProtector())
        let reply = ChatMessage(role: .assistant, body: "I saved my changes in answer.txt.")
        var topic = Conversation(agent: .claude, messages: [reply], workFolder: original.path)
        topic.sessionID = "old-session"
        topic.sessionThrough = reply.id
        topic.sessionProfile = "old-profile"
        topic.sessionNotes = ["Check the edited copy."]
        try store.save(SavedState(conversations: [topic]))
        let desk = try DeskWorkspace(root: store.root.appendingPathComponent("desk")) { path in
            let archived = trash.appendingPathComponent(path.lastPathComponent)
            try fm.moveItem(at: path, to: archived)
            return archived
        }
        try desk.beginRound(topic: topic.id, agent: .claude, original: original.path)
        let staged = desk.staging.workingDirectory(topic.id).appendingPathComponent("answer.txt")
        try Data("edited copy".utf8).write(to: staged)
        if incompleteCopy { try fm.removeItem(at: desk.staging.baselineDirectory(topic.id)) }
        let journal = desk.staging.stageDirectory(topic.id).appendingPathComponent("write-back.json")
        try Data("malformed recovery record".utf8).write(to: journal)

        let model = WorkbenchModel(store: store, startsBackgroundWork: false, deskWorkspace: desk)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.desk.activeTopic(for: .claude)?.canContinueSession, true)
        model.desk.refreshDesk(topic.id)
        let notice = try XCTUnwrap(model.desk.deskRecoveryNotices[topic.id])
        model.desk.finishManualDeskRecovery(.claude, topicID: topic.id, notice: notice)

        XCTAssertNil(model.desk.deskRecoveryNotices[topic.id])
        XCTAssertEqual(desk.hasCompleteCopy(topic: topic.id), !incompleteCopy)
        XCTAssertEqual(model.desk.deskUndoable.contains(topic.id), !incompleteCopy)
        let active = try XCTUnwrap(model.desk.activeTopic(for: .claude))
        let saved = try XCTUnwrap(try store.load().conversations.first { $0.id == topic.id })
        for recovered in [active, saved] {
            XCTAssertEqual(recovered.messages, [reply])
            XCTAssertEqual(recovered.canContinueSession, !incompleteCopy)
            XCTAssertEqual(recovered.sessionID, incompleteCopy ? nil : topic.sessionID)
            XCTAssertEqual(recovered.sessionThrough, incompleteCopy ? nil : topic.sessionThrough)
            XCTAssertEqual(recovered.sessionProfile, incompleteCopy ? nil : topic.sessionProfile)
            XCTAssertEqual(recovered.sessionNotes, incompleteCopy ? [] : topic.sessionNotes)
        }
        try desk.beginRound(topic: topic.id, agent: .claude, original: original.path)
        XCTAssertEqual(try String(contentsOf: staged, encoding: .utf8), incompleteCopy ? "original" : "edited copy")
    }

    @MainActor
    func testEndingWhileCheckingStatusDoesNotStartRecording() async throws {
        let client = TestOBS(pauseOn: "GetRecordStatus")
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "test")
        try await waitFor { await client.received("GetRecordStatus") }
        controller.director.showEnded()
        await client.release("GetRecordStatus")
        try await waitFor { !controller.showInProgress }
        let started = await client.received("StartRecord")
        XCTAssertFalse(started)
    }

    @MainActor
    func testEndingWaitsForStartReplyAndKeepsFailedStopRetryable() async throws {
        let client = TestOBS(pauseOn: "StartRecord", stopFails: true)
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "test")
        try await waitFor { await client.received("StartRecord") }
        controller.director.showEnded()
        await client.release("StartRecord")
        try await waitFor { controller.director.canRetryStop }
        XCTAssertTrue(controller.showInProgress)
        controller.retryStop()
        try await waitFor { !controller.showInProgress }
        let recording = await client.recording
        XCTAssertFalse(recording)
    }

    @MainActor
    func testEndingLeavesExistingRecordingAlone() async throws {
        let client = TestOBS(recording: true)
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "test")
        try await waitFor { await client.received("GetRecordStatus") }
        controller.director.showEnded()
        try await waitFor { !controller.showInProgress }
        let recording = await client.recording
        let stopped = await client.received("StopRecord")
        XCTAssertTrue(recording)
        XCTAssertFalse(stopped)
    }

    @MainActor
    func testAcknowledgingUnreachableOBSReleasesTheShowWithoutStoppingTheNextManualRecording() async throws {
        let client = TestOBS()
        let controller = OBSController(client: client)
        let settings = OBSSettings(enabled: true, output: .record)
        controller.director.showStarted(settings, topic: "first")
        try await waitFor { controller.snapshot.outputStatus(language: .zhTW) == "錄影中" }
        await client.quit()
        controller.director.showEnded()
        try await waitFor { controller.snapshot.stopActions == .confirm }
        XCTAssertFalse(controller.director.canRetryStop)
        XCTAssertTrue(controller.showInProgress)

        controller.confirmOutputsStopped()
        XCTAssertFalse(controller.showInProgress)
        XCTAssertFalse(controller.director.canRetryStop)

        let statuses = await client.receivedCount("GetRecordStatus")
        let stops = await client.receivedCount("StopRecord")
        await client.reopen(recording: true)
        controller.director.showStarted(settings, topic: "second")
        try await waitFor { await client.receivedCount("GetRecordStatus") > statuses }
        controller.director.showEnded()
        try await waitFor { !controller.showInProgress }
        let laterStops = await client.receivedCount("StopRecord")
        let recording = await client.recording
        XCTAssertEqual(laterStops, stops)
        XCTAssertTrue(recording)
    }

    @MainActor
    func testLateStartResponseIsReconciledAndRecordingStops() async throws {
        let client = TestOBS(lateStart: true)
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "late")
        try await waitFor { controller.snapshot.lastWarning(language: .zhTW) != nil }
        await client.replyToStart(.record, .accepted)
        try await waitFor { controller.snapshot.outputStatus(language: .zhTW) == "錄影中" }
        controller.director.showEnded()
        try await waitFor { !controller.showInProgress }
        let recording = await client.recording
        let stopped = await client.received("StopRecord")
        XCTAssertFalse(recording)
        XCTAssertTrue(stopped)
    }

    @MainActor
    func testUnconfirmedStartIsRecheckedAtShowEnd() async throws {
        let client = TestOBS(lateStart: true, statusUnavailableAfterStart: true)
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "unknown")
        try await waitFor { controller.snapshot.lastWarning(language: .zhTW) != nil }
        await client.replyToStart(.record, .accepted)
        controller.director.showEnded()
        try await waitFor { !controller.showInProgress }
        let recording = await client.recording
        let stopped = await client.received("StopRecord")
        XCTAssertFalse(recording)
        XCTAssertTrue(stopped)
    }

    func testRestoreReplacesDraftAndCancelsItsPendingSave() {
        let finished = expectation(description: "Restore and deferred draft save settled")
        Task { @MainActor in
            defer { finished.fulfill() }
            do { try await checkRestoredDraft() }
            catch { XCTFail(error.localizedDescription) }
        }
        wait(for: [finished], timeout: 10)
    }

    @MainActor
    private func checkRestoredDraft() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let protector = TestStateProtector()
        let store = try LocalStateStore(root: folder, protector: protector)
        var old = Conversation(agent: .claude)
        old.draft = "from backup"
        let attachment = ChatAttachment(fileName: "restored.txt", kind: .text, mediaType: "text/plain", byteCount: 7)
        old.draftAttachments = [attachment]
        try store.storeAttachment(Data("fixture".utf8), id: attachment.id)
        try store.save(SavedState(conversations: [old]))
        let backup = try store.backup()
        var current = Conversation(agent: .claude)
        current.draft = "current state"
        try store.save(SavedState(conversations: [current]))
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        model.desk.chatDrafts[.claude] = "pending text"
        model.desk.draftChanged(.claude)
        model.restore(from: backup)
        let safety = try XCTUnwrap(store.backups().first(where: { $0.beforeRestore }))
        let isolated = try LocalStateStore(root: folder.appendingPathComponent("restore-check"), protector: protector)
        let saved = try isolated.restore(from: safety.url)
        XCTAssertEqual(saved.conversations.first(where: { $0.agent == .claude })?.draft, "pending text")
        XCTAssertEqual(model.desk.chatDrafts[.claude], old.draft)
        XCTAssertEqual(model.desk.chatAttachments[.claude], [attachment])
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(try store.load().conversations.first(where: { $0.agent == .claude })?.draft, old.draft)
    }

    @MainActor
    func testRestoringAndImportingInterruptUnfinishedReplies() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        let finished = RoomEntry(speaker: .assistant, agent: .claude, displayName: "Fixture", body: "done")
        let streaming = RoomEntry(speaker: .assistant, agent: .codex, displayName: "Fixture", body: "正在想……",
                                  delivery: .inProgress)
        func room() -> TeamRoom { TeamRoom(entries: [finished, streaming]) }
        try store.save(SavedState(rooms: [room()]))
        let backup = try store.backup()
        try store.save(SavedState())
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }

        func check(_ rooms: [TeamRoom], file: StaticString = #filePath, line: UInt = #line) throws {
            let entries = try XCTUnwrap(rooms.first?.entries, file: file, line: line)
            XCTAssertEqual(entries.map(\.delivery), [.completed, .interrupted], file: file, line: line)
            XCTAssertEqual(entries[0].body, "done", file: file, line: line)
            XCTAssertEqual(entries[1].body, "Execution was interrupted; previous result was not confirmed.", file: file, line: line)
        }
        model.restore(from: backup)
        try check(model.archiveStore.archive.rooms)
        try check(store.load().rooms)

        model.importPortable(PortableExport(state: SavedState(rooms: [room()]), attachments: [:]))
        try check(model.archiveStore.archive.rooms)
        try check(store.load().rooms)
    }

    @MainActor
    func testRetryAfterTopicSwitchBacksUpOnlyTheOpenTopicsPendingDraft() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let protector = TestStateProtector()
        let store = try LocalStateStore(root: folder, protector: protector)
        let restored = Conversation(agent: .claude, draft: "from backup")
        try store.save(SavedState(conversations: [restored]))
        let source = try store.backup()

        let prior = Conversation(agent: .claude, messages: [ChatMessage(role: .user, body: "first topic")],
                                 draft: "keep archived")
        let other = Conversation(agent: .codex, draft: "other member")
        try store.save(SavedState(conversations: [prior, other]))
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        model.desk.newTopic(for: .claude)
        let open = try XCTUnwrap(model.desk.activeTopic(for: .claude))
        XCTAssertNotEqual(open.id, prior.id)
        model.desk.chatDrafts[.claude] = "pending after switch"
        model.desk.draftChanged(.claude)
        let before = try store.load()
        XCTAssertEqual(before.conversations.first { $0.id == prior.id }?.archived, true)
        XCTAssertEqual(before.conversations.first { $0.id == open.id }?.draft, "")

        // Stay on the main actor until the pending draft is frozen for confirmation.
        let primary = folder.appendingPathComponent("state.aesgcm")
        let damaged = Data("unreadable fixture".utf8)
        try damaged.write(to: primary)
        model.restore(from: source)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        let rawCopy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertEqual(model.desk.chatDrafts[.claude], "pending after switch")
        XCTAssertEqual(try Data(contentsOf: primary), damaged)

        model.restore(from: source)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(try Data(contentsOf: rawCopy), damaged)
        XCTAssertEqual(model.desk.chatDrafts[.claude], restored.draft)
        XCTAssertEqual(try store.load().conversations.first?.id, restored.id)

        let safety = try XCTUnwrap(store.backups().first { $0.beforeRestore && !$0.unverified })
        let reader = try LocalStateStore(root: folder.appendingPathComponent("check"), protector: protector)
        let saved = try reader.restore(from: safety.url)
        let archived = try XCTUnwrap(saved.conversations.first { $0.id == prior.id })
        let current = try XCTUnwrap(saved.conversations.first { $0.id == open.id })
        XCTAssertTrue(archived.archived)
        XCTAssertEqual(archived.draft, prior.draft)
        XCTAssertFalse(current.archived)
        XCTAssertEqual(current.draft, "pending after switch")
        XCTAssertEqual(saved.conversations.first { $0.id == other.id }?.draft, other.draft)
    }

    @MainActor
    private func pendingRestore() async throws -> (WorkbenchModel, LocalStateStore, URL, URL) {
        let (fixture, store, copy, second) = try await pendingFixture()
        return (fixture.model, store, copy, second)
    }

    @MainActor
    private func pendingFixture() async throws -> (WorkbenchFixture, LocalStateStore, URL, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("restore-\(UUID())")
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        var saved = SavedState()
        saved.settings.userName = "Backup A"
        try store.save(saved)
        let first = try store.backup()
        saved.settings.userName = "Backup B"
        try store.save(saved)
        let second = try store.backup()
        XCTAssertNotEqual(first, second)
        try Data("unreadable".utf8).write(to: folder.appendingPathComponent("state.aesgcm"))
        let fixture = WorkbenchFixture(store: store, runner: FakeCLIRunner([:]))
        let model = fixture.model
        try await waitFor { model.lifecycle.host.isLoaded }
        model.restore(from: first)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        return (fixture, store, try XCTUnwrap(model.lifecycle.host.unverifiedCopy), second)
    }

    @MainActor
    func testMacRestoreNotificationCannotConfirmOrCancelItsOwnQuestion() async throws {
        for confirm in [false, true] {
            let (model, store, _, second) = try await pendingRestore()
            model.cancelUnverifiedRestore()
            var entered = false
            let observation = model.lifecycle.objectWillChange.merge(with: model.archiveStore.objectWillChange).sink {
                guard !entered, model.lifecycle.host.unverifiedCopy != nil else { return }
                entered = true
                if confirm { model.confirmUnverifiedRestore() }
                else { model.cancelUnverifiedRestore() }
            }
            model.restore(from: second)
            observation.cancel()
            XCTAssertTrue(entered)
            XCTAssertEqual(model.archiveStore.storage, .unavailable)
            XCTAssertNotNil(model.lifecycle.host.unverifiedCopy)
            XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), Data("unreadable".utf8))
            model.confirmUnverifiedRestore()
            XCTAssertNil(model.lifecycle.host.unverifiedCopy)
            XCTAssertEqual(try store.load().settings.userName, "Backup B")
        }
    }

    @MainActor
    func testMacConfirmationNotificationCannotReplaceTheRestoreSource() async throws {
        let (model, store, _, second) = try await pendingRestore()
        var entered = false
        let observation = model.lifecycle.objectWillChange.merge(with: model.archiveStore.objectWillChange).sink {
            // A notification before adoption could hide the nested restore when A
            // overwrites its result. Reenter once A is visible but confirm is on the stack.
            guard !entered, model.lifecycle.host.unverifiedCopy == nil, model.archiveStore.storage == .saved,
                  model.archiveStore.archive.settings.userName == "Backup A", model.lifecycle.host.canRestore else { return }
            entered = true
            model.restore(from: second)
        }
        model.confirmUnverifiedRestore()
        observation.cancel()
        XCTAssertTrue(entered)
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(try store.load().settings.userName, "Backup A")
        model.restore(from: second)
        XCTAssertEqual(try store.load().settings.userName, "Backup B")
    }

    @MainActor
    func testBusyMacConfirmationPreservesTheQuestionForRetry() async throws {
        let (fixture, store, copy, _) = try await pendingFixture()
        let model = fixture.model
        let damaged = Data("unreadable".utf8)
        fixture.activity.roomRunning = true
        XCTAssertFalse(model.lifecycle.host.canRestore)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.lifecycle.host.unverifiedCopy, copy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), damaged)
        fixture.activity.roomRunning = false
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(try store.load().settings.userName, "Backup A")
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
    }

    @MainActor
    func testPendingMacRestoreRefusesAnotherBackupAndPortableImport() async throws {
        let (model, store, copy, second) = try await pendingRestore()
        let backups = Set(store.backups().map(\.url))
        model.restore(from: second)
        XCTAssertEqual(model.lifecycle.host.unverifiedCopy, copy)
        var incoming = SavedState()
        incoming.settings.userName = "Portable"
        model.importPortable(PortableExport(state: incoming, attachments: [:]))
        XCTAssertEqual(model.lifecycle.host.unverifiedCopy, copy)
        XCTAssertEqual(Set(store.backups().map(\.url)), backups)
        XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), Data("unreadable".utf8))
        model.confirmUnverifiedRestore()
        XCTAssertEqual(try store.load().settings.userName, "Backup A")
        model.restore(from: second)
        XCTAssertEqual(try store.load().settings.userName, "Backup B")
    }


    @MainActor
    func testRestoreAfterAnUnreadableStartupRequiresItsSeparateConfirmation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        var saved = SavedState()
        saved.settings.userName = "fixture before damage"
        try store.save(saved)
        let backup = try store.backup()
        let state = folder.appendingPathComponent("state.aesgcm")
        let broken = Data("damaged fixture".utf8)
        try broken.write(to: state)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        XCTAssertTrue(model.lifecycle.host.canRestore)
        model.restore(from: backup)
        let rawCopy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(try Data(contentsOf: state), broken)
        XCTAssertEqual(try Data(contentsOf: rawCopy), broken)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(try Data(contentsOf: state), broken)

        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertEqual(try store.load().settings.userName, saved.settings.userName)
    }

    @MainActor
    func testASecondUnreadableFileAfterASuccessfulRestoreNeedsItsOwnConfirmation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        var saved = SavedState()
        saved.settings.userName = "saved fixture"
        try store.save(saved)
        let backup = try store.backup()
        let file = root.appendingPathComponent("state.aesgcm")
        let first = Data("first unreadable fixture".utf8)
        let second = Data("second unreadable fixture".utf8)
        try first.write(to: file)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }

        model.restore(from: backup)
        let firstCopy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        model.confirmUnverifiedRestore()
        XCTAssertNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertEqual(try store.load().settings.userName, saved.settings.userName)

        try second.write(to: file)
        model.restore(from: backup)
        let secondCopy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        XCTAssertNotEqual(firstCopy, secondCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        XCTAssertEqual(try Data(contentsOf: file), second)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        model.restore(from: backup)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(try store.load().settings.userName, saved.settings.userName)
        XCTAssertEqual(try Data(contentsOf: firstCopy), first)
        XCTAssertEqual(try Data(contentsOf: secondCopy), second)
    }

    @MainActor
    func testConfirmingARetryAfterItsSourceDisappearsPreservesMemoryOnlyEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        try store.save(SavedState())
        let backup = try store.backup()
        let file = root.appendingPathComponent("state.aesgcm")
        let broken = Data("unreadable fixture".utf8)
        try broken.write(to: file)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        model.restore(from: backup)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertTrue(model.memberLife.addMemory(.claude, text: "memory-only fixture"))
        model.restore(from: backup)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        try FileManager.default.removeItem(at: backup)
        model.confirmUnverifiedRestore()
        XCTAssertNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertTrue(model.memberLife.card(.claude)?.memories.contains { $0.text == "memory-only fixture" } == true)
        XCTAssertEqual(try Data(contentsOf: file), broken)
        XCTAssertEqual(try Data(contentsOf: copy), broken)
    }

    @MainActor
    private func assertWritesBlocked(_ model: WorkbenchModel, store: LocalStateStore, backup: URL, picture: URL) throws {
        let original = try Data(contentsOf: backup)
        let before = Set(model.backupFiles().map(\.url))
        let output = store.root.appendingPathComponent("blocked.export")
        XCTAssertNil(model.storeMemberImage(picture))
        XCTAssertTrue(try store.attachmentIDs().isEmpty)
        model.backup()
        XCTAssertEqual(Set(model.backupFiles().map(\.url)), before)
        XCTAssertFalse(model.exportPortable(to: output, password: "fixture-passphrase"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertNotNil(model.status.message)
        model.deleteBackup(backup)
        XCTAssertEqual(try Data(contentsOf: backup), original)
    }

    @MainActor
    func testManualWritesWaitForLoadThenWorkInSavedMode() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        try store.save(SavedState())
        let backup = try store.backup()
        let picture = try writePixel(in: root)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        try assertWritesBlocked(model, store: store, backup: backup, picture: picture)
        try await waitFor { model.lifecycle.host.isLoaded }

        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertNotNil(model.storeMemberImage(picture))
        XCTAssertEqual(try store.attachmentIDs().count, 1)
        let before = model.backupFiles().count
        model.backup()
        XCTAssertEqual(model.backupFiles().count, before + 1)
        let output = root.appendingPathComponent("saved.export")
        XCTAssertTrue(model.exportPortable(to: output, password: "fixture-passphrase"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        model.deleteBackup(backup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    @MainActor
    func testPendingAndCancelledRestoresProtectSafetyCopyAndAllowRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        try store.save(SavedState())
        let source = try store.backup()
        let picture = try writePixel(in: root)
        let state = root.appendingPathComponent("state.aesgcm")
        let damaged = Data("unreadable fixture".utf8)
        try damaged.write(to: state)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        model.restore(from: source)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        try assertWritesBlocked(model, store: store, backup: copy, picture: picture)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        try assertWritesBlocked(model, store: store, backup: copy, picture: picture)
        XCTAssertEqual(try Data(contentsOf: state), damaged)
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        _ = try model.previewBackup(source).get()
        model.restore(from: source)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
    }

    private func writePixel(in root: URL) throws -> URL {
        let file = root.appendingPathComponent("fixture.png")
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII="
        try XCTUnwrap(Data(base64Encoded: png)).write(to: file)
        return file
    }

    @MainActor
    func testCancellingAnUnverifiedRestoreKeepsEditsInMemoryOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        try store.save(SavedState())
        let backup = try store.backup()
        let state = folder.appendingPathComponent("state.aesgcm")
        let broken = Data("damaged fixture".utf8)
        try broken.write(to: state)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.workspace.path))

        var member = try XCTUnwrap(model.archiveStore.archive.members.first)
        member.name = "Refused before the cancel"
        model.updateMember(member)
        XCTAssertNotEqual(model.archiveStore.archive.members.first?.name, member.name)

        model.restore(from: backup)
        let rawCopy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.workspace.path))
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        let directory = try CommandPlan.workingDirectory(settings: model.archiveStore.archive.settings, fallback: store.workspace)
        XCTAssertEqual(directory.standardizedFileURL.path, store.workspace.standardizedFileURL.path)
        member.name = "Kept in memory"
        model.updateMember(member)
        model.memberLife.updateLife(member.agent) { $0.routine[RoutinePeriod.morning.rawValue] = "Fixture cue" }
        XCTAssertEqual(model.archiveStore.archive.members.first?.name, "Kept in memory")
        XCTAssertEqual(model.archiveStore.archive.members.first?.routine[RoutinePeriod.morning.rawValue], "Fixture cue")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(try Data(contentsOf: state), broken)
        XCTAssertEqual(try Data(contentsOf: rawCopy), broken)

        // A readable backup brings saving back.
        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertNoThrow(try store.load())
    }

    @MainActor
    func testAConfirmedRestoreThatFailsKeepsEditsInMemoryOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        try store.save(SavedState())
        let backup = try store.backup()
        let state = folder.appendingPathComponent("state.aesgcm")
        let broken = Data("damaged fixture".utf8)
        try broken.write(to: state)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.workspace.path))

        model.restore(from: backup)
        XCTAssertNotNil(model.lifecycle.host.unverifiedCopy)
        try FileManager.default.removeItem(at: backup)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        let directory = try CommandPlan.workingDirectory(settings: model.archiveStore.archive.settings, fallback: store.workspace)
        XCTAssertEqual(directory.standardizedFileURL.path, store.workspace.standardizedFileURL.path)
        var member = try XCTUnwrap(model.archiveStore.archive.members.first)
        member.name = "Kept in memory"
        model.updateMember(member)
        XCTAssertEqual(model.archiveStore.archive.members.first?.name, "Kept in memory")
        XCTAssertEqual(try Data(contentsOf: state), broken)
    }

    @MainActor
    func testASecondUnverifiedRestoreQuestionEndsMemoryOnlyEditsUntilAnswered() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        try store.save(SavedState())
        let backup = try store.backup()
        let state = folder.appendingPathComponent("state.aesgcm")
        let broken = Data("damaged fixture".utf8)
        try broken.write(to: state)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        var member = try XCTUnwrap(model.archiveStore.archive.members.first)

        // A cancel leaves edits in memory only.
        model.restore(from: backup)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        member.name = "Kept in memory"
        model.updateMember(member)
        XCTAssertEqual(model.archiveStore.archive.members.first?.name, "Kept in memory")

        // Asked again: nothing changes until the owner answers, as with the first question.
        model.restore(from: backup)
        XCTAssertNotNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        XCTAssertFalse(model.members.state.canEdit)
        member.name = "Refused while the question is up"
        model.updateMember(member)
        XCTAssertEqual(model.archiveStore.archive.members.first?.name, "Kept in memory")

        // Cancelling again returns to the same memory-only edits; nothing was written.
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertTrue(model.members.state.canEdit)
        member.name = "Kept in memory again"
        model.updateMember(member)
        XCTAssertEqual(model.archiveStore.archive.members.first?.name, "Kept in memory again")
        XCTAssertEqual(try Data(contentsOf: state), broken)
    }

    @MainActor
    func testAfterACancelTheMemoryOnlyButtonsChangeMembersAndTheSavedFileStaysAsItWas() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: #"{"memories":["Likes short replies"]}"#)))])
        try store.save(SavedState())
        let backup = try store.backup()
        let state = folder.appendingPathComponent("state.aesgcm")
        let broken = Data("damaged fixture".utf8)
        try broken.write(to: state)
        let fixture = WorkbenchFixture(store: store, runner: runner)
        let model = fixture.model
        try await waitFor { model.lifecycle.host.isLoaded }
        let builtIn = model.archiveStore.archive.members.map(\.agent)
        // A reminder to ignore, and a topic with a reply to ask for memories from.
        var member = try XCTUnwrap(model.archiveStore.archive.members.first)
        member.memoryProposals = [MemoryEntry(text: "Fixture proposal", source: .proposed)]
        fixture.state.archive.members[0] = member
        fixture.state.archive.conversations = [
            Conversation(agent: member.agent, title: "Fixture topic",
                         messages: [ChatMessage(role: .assistant, body: "We talked.")])
        ]
        let topicID = try XCTUnwrap(model.archiveStore.archive.conversations.first?.id)
        func attention() -> Workstation.Attention {
            AttentionSource.read(model.archiveStore, model.cliAccounts, model.projectFlow)
        }
        let reminder = try XCTUnwrap(attention().visible.first)

        // Nothing changes until the owner answers.
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        model.ignoreAttention(reminder)
        XCTAssertEqual(attention().visible, [reminder])

        model.restore(from: backup)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)

        model.ignoreAttention(reminder)
        XCTAssertTrue(attention().visible.isEmpty)
        let added = try XCTUnwrap(model.addMember(template: nil, executor: .codex, name: "只在這次"))
        XCTAssertEqual(model.archiveStore.archive.members.count, builtIn.count + 1)
        model.setExecutor(.claude, for: added)
        XCTAssertEqual(model.archiveStore.executor(of: added), .claude)
        var claude = try XCTUnwrap(model.archiveStore.card(member.agent))
        claude.name = "Renamed this session"
        model.updateMember(claude)
        model.resetMember(member.agent)
        XCTAssertNotEqual(model.archiveStore.card(member.agent)?.name, "Renamed this session")
        XCTAssertTrue(model.archiveStore.card(member.agent)?.memoryProposals.isEmpty == true, "a reset clears proposals too")
        model.memberLife.importMemories(added, [MemoryCandidate(text: "Imported this session", origin: "Fixture")])
        XCTAssertEqual(model.archiveStore.card(added)?.memories.map(\.text), ["Imported this session"])
        model.memberLife.proposeMemories(topicID: topicID)
        try await waitFor { model.memberLife.proposingMemory.isEmpty && !runner.requests.isEmpty }
        XCTAssertEqual(model.archiveStore.card(member.agent)?.memoryProposals.map(\.text), ["Likes short replies"])
        model.desk.chatDrafts[added] = "unsent"
        model.removeMember(added)
        XCTAssertEqual(model.archiveStore.archive.members.map(\.agent), builtIn)
        XCTAssertNil(model.desk.chatDrafts[added], "anything kept for a removed member goes with them")

        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(try Data(contentsOf: state), broken)
    }

    @MainActor
    func testRetryKeepsOriginalDraftButExcludesMemoryOnlyChangesFromEveryBackup() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let protector = TestStateProtector()
        let store = try LocalStateStore(root: folder, protector: protector)
        let topic = Conversation(agent: .claude)
        try store.save(SavedState(conversations: [topic]))
        let source = try store.backup()
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        let damaged = Data("unreadable".utf8)
        try damaged.write(to: folder.appendingPathComponent("state.aesgcm"))
        model.desk.chatDrafts[.claude] = "original pending draft"
        model.desk.draftChanged(.claude)
        model.restore(from: source)
        let originalCopy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        model.cancelUnverifiedRestore()
        let temporary = try XCTUnwrap(model.addMember(template: nil, executor: .codex, name: "Temporary"))
        model.desk.chatDrafts[.claude] = "temporary draft"
        model.desk.draftChanged(.claude)
        model.restore(from: source)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        model.cancelUnverifiedRestore()
        model.restore(from: source)
        try FileManager.default.removeItem(at: source)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertNotNil(model.archiveStore.card(temporary))

        // A retry can even change from a local backup to a portable import.
        model.importPortable(PortableExport(state: SavedState(), attachments: [:]))
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertEqual(try Data(contentsOf: originalCopy), damaged)
        let restored = try store.load()
        XCTAssertFalse(restored.members.contains { $0.agent == temporary })
        XCTAssertFalse(restored.conversations.contains { $0.id == topic.id })
        let snapshots = store.backups().filter { $0.beforeRestore && !$0.unverified }
        XCTAssertFalse(snapshots.isEmpty)
        for snapshot in snapshots {
            let check = try LocalStateStore(root: folder.appendingPathComponent(UUID().uuidString), protector: protector)
            let saved = try check.restore(from: snapshot.url)
            XCTAssertEqual(saved.conversations.first { $0.id == topic.id }?.draft, "original pending draft")
            XCTAssertFalse(saved.members.contains { $0.agent == temporary })
        }
    }

    @MainActor
    func testFirstDraftTypedInMemoryOnlyModeDoesNotCreateASafetySnapshot() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        try store.save(SavedState(conversations: [Conversation(agent: .claude)]))
        let source = try store.backup()
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        try Data("unreadable".utf8).write(to: folder.appendingPathComponent("state.aesgcm"))
        model.restore(from: source)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        model.desk.chatDrafts[.claude] = "temporary only"
        model.desk.draftChanged(.claude)
        model.restore(from: source)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertFalse(store.backups().contains { $0.beforeRestore && !$0.unverified })
    }

    @MainActor
    func testPortableImportSafetyBackupPreservesPendingDraftsForEachDesk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let protector = TestStateProtector()
        let store = try LocalStateStore(root: folder, protector: protector)
        try store.save(SavedState(conversations: [Conversation(agent: .claude), Conversation(agent: .codex)]))
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        model.desk.chatDrafts[.claude] = "first desk"
        model.desk.draftChanged(.claude)
        model.desk.chatDrafts[.codex] = "second desk"
        model.desk.draftChanged(.codex)
        model.importPortable(PortableExport(state: SavedState(), attachments: [:]))
        let safety = try XCTUnwrap(store.backups().first(where: \.beforeRestore))
        let isolated = try LocalStateStore(root: folder.appendingPathComponent("restore-check"), protector: protector)
        let saved = try isolated.restore(from: safety.url)
        XCTAssertEqual(saved.conversations.first(where: { $0.agent == .claude })?.draft, "first desk")
        XCTAssertEqual(saved.conversations.first(where: { $0.agent == .codex })?.draft, "second desk")
    }

    @MainActor
    func testAcceptedRecordAndStreamStartsAreStoppedEvenAfterShowEnd() async throws {
        try await checkDelayedStart(output: .record, timeout: false)
        try await checkDelayedStart(output: .stream, timeout: false)
    }

    @MainActor
    func testTimedOutRecordAndStreamStartsRetainTracking() async throws {
        try await checkDelayedStart(output: .record, timeout: true)
        try await checkDelayedStart(output: .stream, timeout: true)
    }

    @MainActor
    private func checkDelayedStart(output: OBSOutputEvent.Output, timeout: Bool) async throws {
        let client = TestOBS(lateStart: timeout, delayedActivation: true)
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: output == .record ? .record : .stream), topic: "delayed")
        try await waitFor { await client.received("Start\(output.rawValue)") }
        controller.director.showEnded()
        try await waitFor { controller.snapshot.stopActions == .confirm }
        XCTAssertEqual(controller.snapshot.outputStatus(language: .zhTW), "OBS 停止待確認")
        let before = await client.receivedCount("Stop\(output.rawValue)")
        XCTAssertEqual(before, 0)

        await client.setActive(output, true)
        if timeout { await client.replyToStart(output, .accepted) }
        try await waitFor { !controller.showInProgress }
        let stopped = await client.receivedCount("Stop\(output.rawValue)")
        let active = await client.active(output)
        XCTAssertEqual(stopped, 1)
        XCTAssertFalse(active)
        XCTAssertTrue(controller.snapshot.outputStatus(language: .zhTW)?.contains("已停止") == true)
    }

    @MainActor
    func testConnectionLossLeavesNewManualOutputsAlone() async throws {
        for output in OBSOutputEvent.Output.allCases {
            let client = TestOBS()
            let controller = OBSController(client: client)
            controller.director.showStarted(.init(enabled: true, output: output == .record ? .record : .stream), topic: "previous")
            try await waitFor { controller.snapshot.outputStatus(language: .zhTW) == (output == .record ? "錄影中" : "推流中") }
            await client.quit()
            controller.director.showEnded()
            try await waitFor { controller.snapshot.stopActions == .confirm }
            await client.reopen(recording: false)
            await client.setActive(output, true)
            controller.retryStop()
            XCTAssertFalse(controller.director.canRetryStop)
            let active = await client.active(output)
            let stops = await client.receivedCount("Stop\(output.rawValue)")
            XCTAssertTrue(active)
            XCTAssertEqual(stops, 0)
            XCTAssertEqual(controller.snapshot.outputStatus(language: .zhTW), "OBS 連線中斷，輸出狀態待確認")
        }
    }

    @MainActor
    func testDroppingOnlyTheConnectionLeavesRecordingRunningAndShowsConfirmation() async throws {
        let client = TestOBS()
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "socket drop")
        try await waitFor { controller.snapshot.outputStatus(language: .zhTW) == "錄影中" }

        await client.dropConnection()
        try await waitFor { !controller.isConnected }
        XCTAssertEqual(controller.snapshot.outputStatus(language: .zhTW), "OBS 連線中斷，輸出狀態待確認")
        controller.director.showEnded()
        try await waitFor { controller.snapshot.stopActions == .confirm }
        XCTAssertFalse(controller.director.canRetryStop)
        controller.retryStop()
        let sent = await client.received("StopRecord")
        let recording = await client.recording
        XCTAssertFalse(sent)
        XCTAssertTrue(recording)
        XCTAssertEqual(controller.snapshot.outputStatus(language: .zhTW), "OBS 連線中斷，輸出狀態待確認")

        controller.confirmOutputsStopped()
        XCTAssertFalse(controller.showInProgress)
        XCTAssertNil(controller.snapshot.stopActions)
    }

    @MainActor
    func testManualRestartOnTheSameConnectionIsNotStopped() async throws {
        let client = TestOBS()
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "replacement")
        try await waitFor { controller.snapshot.outputStatus(language: .zhTW) == "錄影中" }
        await client.setActive(.record, false)
        await client.setActive(.record, true)
        try await waitFor { controller.snapshot.outputStatus(language: .zhTW) == nil }
        controller.director.showEnded()
        try await waitFor { !controller.showInProgress }
        let stops = await client.receivedCount("StopRecord")
        let active = await client.recording
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(active)
    }

}

extension RecoveryTests {
    @MainActor
    func testTimedOutStartDoesNotClaimAManualRecording() async throws {
        let client = TestOBS(lateStart: true, delayedActivation: true)
        let controller = OBSController(client: client)
        controller.director.showStarted(.init(enabled: true, output: .record), topic: "ownership")
        try await waitFor { controller.snapshot.lastWarning(language: .zhTW) != nil }
        controller.director.showEnded()
        try await waitFor { controller.snapshot.stopActions == .confirm }
        await client.setActive(.record, true)
        controller.retryStop()
        try await Task.sleep(for: .milliseconds(100))
        let stops = await client.receivedCount("StopRecord")
        let recording = await client.recording
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(recording)
        XCTAssertEqual(controller.snapshot.stopActions, .confirm)
        await client.replyToStart(.record, .rejected("already recording"))
        try await waitFor { !controller.showInProgress }
        let stillRecording = await client.recording
        XCTAssertTrue(stillRecording)
    }

    @MainActor
    func testPendingDraftDoesNotReplaceNewerSettingsInSafetyBackup() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let protector = TestStateProtector()
        let store = try LocalStateStore(root: folder, protector: protector)
        let old = SavedState(conversations: [Conversation(agent: .claude)])
        try store.save(old)
        let backup = try store.backup()
        let model = WorkbenchModel(store: store, startsBackgroundWork: false)
        try await waitFor { model.lifecycle.host.isLoaded }
        var latest = try store.load()
        latest.settings.userName = "newer on-disk setting"
        try store.save(latest)
        model.desk.chatDrafts[.claude] = "draft from the workbench"
        model.desk.draftChanged(.claude)
        model.restore(from: backup)
        let safety = try XCTUnwrap(store.backups().first(where: \.beforeRestore))
        let isolated = try LocalStateStore(root: folder.appendingPathComponent("restore-check"), protector: protector)
        let saved = try isolated.restore(from: safety.url)
        XCTAssertEqual(saved.settings.userName, latest.settings.userName)
        XCTAssertEqual(saved.conversations.first(where: { $0.agent == .claude })?.draft, "draft from the workbench")
    }
}
