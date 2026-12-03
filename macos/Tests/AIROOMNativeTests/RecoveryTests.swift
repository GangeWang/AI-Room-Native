import CryptoKit
import XCTest
import AIROOMCore
@testable import AIROOMNative

private actor TestOBS: OBSControlClient {
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var calls: [String] = []
    var recording: Bool
    private let pauseOn: String?
    private var stopFails: Bool
    private let lateStart: Bool
    private let statusUnavailableAfterStart: Bool
    private var failNextStatus = false
    private var alive = true
    private var connectionLost: (@Sendable () -> Void)?

    init(recording: Bool = false, pauseOn: String? = nil, stopFails: Bool = false,
         lateStart: Bool = false, statusUnavailableAfterStart: Bool = false) {
        self.recording = recording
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

    func quit() {
        alive = false
        recording = false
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
        switch type {
        case "GetRecordStatus":
            if failNextStatus {
                failNextStatus = false
                throw OBSError.timedOut(type)
            }
            return .object(["outputActive": .bool(recording)])
        case "StartRecord":
            recording = true
            failNextStatus = statusUnavailableAfterStart
            if lateStart { throw OBSError.timedOut(type) }
        case "StopRecord":
            if stopFails {
                stopFails = false
                throw OBSError.timedOut(type)
            }
            recording = false
        default:
            break
        }
        return .object([:])
    }

    func received(_ type: String) -> Bool { calls.contains(type) }
    func receivedCount(_ type: String) -> Int { calls.count { $0 == type } }
    func release(_ type: String) { waiters.removeValue(forKey: type)?.resume() }
}

private struct TestStateProtector: StateProtector {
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
    func testEndingWhileCheckingStatusDoesNotStartRecording() async throws {
        let client = TestOBS(pauseOn: "GetRecordStatus")
        let controller = OBSController(client: client)
        controller.showStarted(.init(enabled: true, output: .record), topic: "test")
        try await waitFor { await client.received("GetRecordStatus") }
        controller.showEnded()
        await client.release("GetRecordStatus")
        try await waitFor { !controller.showInProgress }
        let started = await client.received("StartRecord")
        XCTAssertFalse(started)
    }

    @MainActor
    func testEndingWaitsForStartReplyAndKeepsFailedStopRetryable() async throws {
        let client = TestOBS(pauseOn: "StartRecord", stopFails: true)
        let controller = OBSController(client: client)
        controller.showStarted(.init(enabled: true, output: .record), topic: "test")
        try await waitFor { await client.received("StartRecord") }
        controller.showEnded()
        await client.release("StartRecord")
        try await waitFor { controller.canRetryStop }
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
        controller.showStarted(.init(enabled: true, output: .record), topic: "test")
        try await waitFor { await client.received("GetRecordStatus") }
        controller.showEnded()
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
        controller.showStarted(settings, topic: "first")
        try await waitFor { controller.outputStatus == "錄影中" }
        await client.quit()
        controller.showEnded()
        try await waitFor { controller.canRetryStop }
        controller.retryStop()
        try await waitFor { controller.canRetryStop }
        XCTAssertTrue(controller.showInProgress)

        controller.confirmOutputsStopped()
        XCTAssertFalse(controller.showInProgress)
        XCTAssertFalse(controller.canRetryStop)

        let statuses = await client.receivedCount("GetRecordStatus")
        let stops = await client.receivedCount("StopRecord")
        await client.reopen(recording: true)
        controller.showStarted(settings, topic: "second")
        try await waitFor { await client.receivedCount("GetRecordStatus") > statuses }
        controller.showEnded()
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
        controller.showStarted(.init(enabled: true, output: .record), topic: "late")
        try await waitFor { controller.outputStatus == "錄影中" }
        controller.showEnded()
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
        controller.showStarted(.init(enabled: true, output: .record), topic: "unknown")
        try await waitFor { controller.lastWarning != nil }
        controller.showEnded()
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
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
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
        try await waitFor { model.stateLoaded }
        model.chatDrafts[.claude] = "pending text"
        model.draftChanged(.claude)
        model.restore(from: backup)
        XCTAssertEqual(model.chatDrafts[.claude], old.draft)
        XCTAssertEqual(model.chatAttachments[.claude], [attachment])
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(try store.load().conversations.first(where: { $0.agent == .claude })?.draft, old.draft)
    }
}
