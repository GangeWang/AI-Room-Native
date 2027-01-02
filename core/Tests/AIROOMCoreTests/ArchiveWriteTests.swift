import AIROOMFiles
import Dispatch
import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ArchiveWriteTests: XCTestCase {
    private final class Recorder: StateProtector {
        private let key = BackupTestProtector()
        var names: [String] = []
        var refusal: Error?
        func seal(_ bytes: Data) throws -> Data {
            guard let state = try? JSONDecoder().decode(SavedState.self, from: bytes) else { return try key.seal(bytes) }
            names.append(state.settings.userName)
            if let refusal {
                self.refusal = nil
                throw refusal
            }
            return try key.seal(bytes)
        }
        func open(_ bytes: Data) throws -> Data { try key.open(bytes) }
    }

    private final class Receiver: RestoreHost {
        var canRestore = true
        func reloadCommands() {}
        func reloadAfterRestore() {}
        func startBackgroundWorkIfAllowed() {}
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("write-order-\(UUID())")
    private let password = "fixture-only"
    private var errors = [Error]()
    private var reports = [BackupReport]()
    private var output: URL { root.appendingPathComponent("copy.airoomexport") }
    private let key = Recorder()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func opened() throws -> (LocalStateStore, ArchiveState) {
        let store = try LocalStateStore(root: root, protector: key, exportCrypto: fixtureExportCrypto)
        var before = SavedState(conversations: [Conversation(agent: .claude, draft: "old")])
        before.settings.userName = "before"
        try store.save(before)
        key.names.removeAll()
        let state = ArchiveState(persistence: store, runner: FakeCLIRunner([:])) { [weak self] error, _ in
            self?.errors.append(error)
        }
        state.acceptLoadedState(before)
        return (store, state)
    }

    /// One independent holder of the real kernel lock. A broken blocking
    /// implementation must fail the test instead of wedging the entire suite.
    private func hold(for seconds: Int = 3) throws -> () -> Void {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let done = DispatchGroup()
        done.enter()
        DispatchQueue(label: "AIROOM writer").async { [root] in
            defer { done.leave() }
            do {
                try MaterialTransaction(root: root).locked {
                    entered.signal()
                    _ = release.wait(timeout: .now() + .seconds(seconds))
                }
            } catch { XCTFail("Fixture could not take the material lock: \(error)") }
        }
        guard entered.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
        return {
            release.signal()
            XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        }
    }

    private func save(_ name: String, in state: ArchiveState) {
        state.archive.settings.userName = name
        state.persist()
    }

    func testTwoSecondLockKeepsEditsResponsiveAndCopiesInTheirOriginalOrder() async throws {
        let (disk, state) = try opened()
        let clock = DraftTestClock()
        var text = "first draft"
        let drafts = ChatDraftBook(state: state, scheduler: clock) { _ in (text, []) }
        let center = BackupCenter(state: state, drafts: drafts) { self.reports.append($0) }
        let start = ContinuousClock.now
        let release = try hold(for: 2)
        defer { release() }
        save("one", in: state)
        drafts.changed(.claude)
        center.backup()
        save("two", in: state)
        text = "second draft"
        drafts.changed(.claude)
        XCTAssertNil(center.requestExport(to: output, password: password))
        text = "last draft"
        drafts.changed(.claude)
        clock.fire()
        save("three", in: state)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        XCTAssertTrue(state.writesPending)
        XCTAssertTrue(key.names.isEmpty)
        XCTAssertTrue(reports.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        await disk.writes.waitUntilIdle()
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(2))
        XCTAssertFalse(state.writesPending)
        XCTAssertFalse(state.lastSaveFailed)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(key.names, ["one", "one", "two", "two", "three"])
        XCTAssertEqual(reports.count, 2)
        guard case .backedUp(let file) = reports.first, case .exported(let exported) = reports.last else {
            return XCTFail("Expected the local backup, then the portable copy.")
        }
        let reader = try LocalStateStore(root: root.appendingPathComponent("reader"), protector: BackupTestProtector())
        let local = try reader.restore(from: file)
        XCTAssertEqual(local.settings.userName, "one")
        XCTAssertEqual(local.conversations.first?.draft, "first draft")
        let portable = try disk.openPortable(exported, password: password).state
        XCTAssertEqual(portable.settings.userName, "two")
        XCTAssertEqual(portable.conversations.first?.draft, "second draft")
        let latest = try disk.load()
        XCTAssertEqual(latest.settings.userName, "three")
        XCTAssertEqual(latest.conversations.first?.draft, "last draft")
    }

    func testQueuedEditCannotAuthorizeACommitOrOverwriteARestore() async throws {
        let (disk, state) = try opened()
        let file = try disk.backup()
        let drafts = ChatDraftBook(state: state) { _ in ("", []) }
        let center = BackupCenter(state: state, drafts: drafts) { self.reports.append($0) }
        let release = try hold()
        save("waiting", in: state)
        // Even after the kernel lock is free the earlier edit has priority.
        release()
        var candidate = state.archive
        candidate.settings.userName = "candidate"
        XCTAssertThrowsError(try state.saveArchive(candidate))
        XCTAssertThrowsError(try disk.saveCandidate(candidate, adding: []))
        XCTAssertFalse(state.lastSaveFailed)
        center.replace(from: .backup(file), using: Receiver())
        guard case .restoreFailed(ArchiveWriteError.busy, _) = reports.last else {
            return XCTFail("A pending save must prevent replacing the archive.")
        }
        state.archive.settings.userName = "not confirmed"
        XCTAssertFalse(state.persistConfirmed())
        XCTAssertEqual(errors.count, 1)
        await disk.writes.waitUntilIdle()
        XCTAssertEqual(key.names, ["waiting"])
        XCTAssertTrue(state.lastSaveFailed)
        XCTAssertEqual(try disk.load().settings.userName, "waiting")
        XCTAssertTrue(state.persistConfirmed())
        XCTAssertFalse(state.lastSaveFailed)
        center.replace(from: .backup(file), using: Receiver())
        XCTAssertEqual(try disk.load().settings.userName, "before")
    }

    func testPendingSaveStopsProjectDeletionBeforeItsJournalAndLeavesTheProjectOnDisk() async throws {
        let (disk, state) = try opened()
        let flow = ProjectFlow(title: "Fixture", folder: root.path, members: [.claude, .codex])
        state.archive.projectFlows = [flow]
        var refused = false
        let removal = ProjectRemoval(state: state, report: {
            if case .locatingCopiesFailed(ArchiveWriteError.busy) = $0 { refused = true }
        }, moveToTrash: { _ in XCTFail("A queued save cannot authorize a move.") })
        let release = try hold()
        save("waiting", in: state)
        release()
        XCTAssertFalse(removal.delete(flow.id))
        XCTAssertTrue(refused)
        XCTAssertTrue(try removal.interrupted().isEmpty)
        await disk.writes.waitUntilIdle()
        XCTAssertEqual(try disk.load().projectFlows.map(\.id), [flow.id])
    }

    #if os(macOS)
    func testSynchronousMainThreadStorageRefusesContentionWithoutReportingFalseSuccess() async throws {
        let (disk, _) = try opened()
        let release = try hold()
        let start = ContinuousClock.now
        XCTAssertTrue(Thread.isMainThread)
        for operation: () throws -> Void in [
            { try disk.save(SavedState()) },
            { _ = try disk.backup() },
            { try disk.exportPortable(to: self.output, password: self.password) }
        ] {
            XCTAssertThrowsError(try operation()) { error in
                guard case ArchiveWriteError.busy = error else { return XCTFail("Wrong refusal: \(error)") }
            }
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        release()
        XCTAssertTrue(key.names.isEmpty)
        XCTAssertTrue(disk.backups().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try disk.load().settings.userName, "before")
    }
    #endif

    func testQuitCoalescesEditsMadeDuringTheWaitAndASecondRequestRetriesAFailure() async throws {
        let (disk, _) = try opened()
        let desk = HeadlessDeskHost(store: disk, runner: FakeCLIRunner([:]), scheduler: DraftTestClock())
        for _ in 0..<500 where !desk.isLoaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(desk.isLoaded)
        let release = try hold()
        desk.setDraft("at quit", for: .claude)
        desk.draftChanged(.claude)
        let quitting = Task { await desk.prepareToQuitAfterSaving() }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(disk.writes.isBusy)
        desk.setDraft("while waiting", for: .claude)
        desk.draftChanged(.claude)
        desk.stop(agent: .claude)
        release()
        let reason = await quitting.value
        XCTAssertNil(reason)
        XCTAssertEqual(try disk.load().conversations.first?.draft, "while waiting")
        key.refusal = CocoaError(.fileWriteOutOfSpace)
        desk.setDraft("retry", for: .claude)
        desk.draftChanged(.claude)
        let failure = await desk.prepareToQuitAfterSaving()
        XCTAssertEqual(failure, .saveFailed)
        key.refusal = nil
        let retry = await desk.prepareToQuitAfterSaving()
        XCTAssertNil(retry)
        XCTAssertEqual(try disk.load().conversations.first?.draft, "retry")
    }

    func testRetryDoesNotRepeatAnOperationThatAlreadyEnteredTheLock() async throws {
        let (disk, state) = try opened()
        for error: Error in [TransactionFiles.AccessError.busy, ArchiveWriteError.busy] {
            key.refusal = error
            save("rejected", in: state)
            XCTAssertFalse(state.writesPending)
            await disk.writes.waitUntilIdle(afterDisconnect: true)
        }
        XCTAssertEqual(key.names, ["rejected", "rejected"])
        XCTAssertEqual(errors.count, 2)
        guard let last = errors.last, case ArchiveWriteError.interrupted = last else { return XCTFail("Wrong failure.") }
        XCTAssertTrue(state.lastSaveFailed)
        XCTAssertEqual(try disk.load().settings.userName, "before")
    }

    func testAnIntermediateWriteFailureCannotTurnAnOlderDiskRevisionIntoASuccessfulCopy() async throws {
        let (disk, state) = try opened()
        let drafts = ChatDraftBook(state: state) { _ in ("", []) }
        let center = BackupCenter(state: state, drafts: drafts) { self.reports.append($0) }
        let release = try hold()
        key.refusal = CocoaError(.fileWriteOutOfSpace)
        save("to rescue", in: state)
        center.backup()
        save("latest", in: state)
        release()
        await disk.writes.waitUntilIdle()
        XCTAssertEqual(errors.count, 1)
        XCTAssertFalse(state.lastSaveFailed)
        XCTAssertEqual(try disk.load().settings.userName, "latest")
        guard case .backedUp(let file) = reports.last else { return XCTFail("Rescue copy was not made.") }
        XCTAssertEqual(try disk.preview(file).ownerName, "to rescue")
    }

    func testTimeoutReportsTheFailureThenTheNextRequestStillRuns() async throws {
        let queue = ArchiveWriteQueue(timeout: .milliseconds(80))
        var order = [String]()
        queue.submit({ throw ArchiveWriteError.busy }) { error in
            guard case ArchiveWriteError.timedOut = error else { return XCTFail("Wrong refusal: \(error)") }
            order.append("timeout")
        }
        queue.submit({ order.append("next") }) { _ in XCTFail("The next request must still run.") }
        XCTAssertTrue(order.isEmpty)
        await queue.waitUntilIdle()
        XCTAssertEqual(order, ["timeout", "next"])
    }

    func testDisconnectExtendsOnlyUnstartedEditsAndDoesNotSpinOrRepeatSideEffects() async throws {
        let queue = ArchiveWriteQueue(timeout: .milliseconds(80))
        var attempts = 0, copies = 0, started = 0
        var locked = true
        var done = [String]()
        queue.submit(kind: .copy, {
            copies += 1
            throw ArchiveWriteError.busy
        }) { _ in done.append("copy refused") }
        queue.submit({
            attempts += 1
            guard attempts < 20 else { throw CocoaError(.fileWriteUnknown) }
            if locked { throw ArchiveWriteError.busy }
            done.append("first")
        }) { _ in XCTFail("The lock should be retried while there is nobody to answer.") }
        queue.submit(kind: .copy, { copies += 1 }) { _ in done.append("copy expired") }
        queue.submit({
            started += 1
            throw CocoaError(.fileWriteOutOfSpace)
        }) { _ in done.append("attempted once") }
        queue.submit({ done.append("last") }) { _ in XCTFail("Latest edit lost.") }
        let drain = Task { await queue.waitUntilIdle(afterDisconnect: true) }
        try await Task.sleep(for: .milliseconds(230))
        XCTAssertTrue(queue.isBusy)
        XCTAssertLessThan(attempts, 10)
        locked = false
        await drain.value
        XCTAssertEqual(copies, 1)
        XCTAssertEqual(started, 1)
        XCTAssertEqual(done, ["copy refused", "first", "copy expired", "attempted once", "last"])
    }
}
