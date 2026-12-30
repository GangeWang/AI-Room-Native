import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// The real Mac composer, timer and restore path, with a private store and no background services.
@MainActor
final class DraftPersistenceTests: XCTestCase {
    private let runner = FakeCLIRunner([.codex: .init(result: .success(CLIRunResult(text: "unexpected call")))])
    private let damaged = Data("SYNTHETIC-UNREADABLE-279".utf8)

    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the workstation, editor or draft save")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func fixture(protector: TestStateProtector = TestStateProtector()) async throws -> (WorkbenchModel, LocalStateStore, URL) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: protector)
        try store.save(SavedState(conversations: [Conversation(agent: .codex, draft: "baseline")]))
        let backup = try store.backup()
        let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: runner,
            quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        try await wait { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (model, store, backup)
    }

    // The clock double in Core verifies the contract. Here we also want to catch a failure
    // to cancel the actual main-queue work item, even if the callback later declines to write.
    // Keep inspection of private fields in this test helper, outside the production API.
    private func scheduledSave(_ model: WorkbenchModel) throws -> DispatchWorkItem? {
        let book = model.lifecycle.host.desk.editing.drafts
        let scheduler = try XCTUnwrap(Mirror(reflecting: book).descendant("scheduler") as? any DraftSaveScheduling)
        let next = try XCTUnwrap(Mirror(reflecting: scheduler).children.first { $0.label == "next" })
        return next.value as? DispatchWorkItem
    }

    private func editor(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor, text.string == "baseline" {
            return text
        }
        for child in view.subviews {
            if let found = editor(in: child) { return found }
        }
        return nil
    }

    private func mount(_ model: WorkbenchModel) async throws -> (NSWindow, NSTextView) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 850),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = ChatView(agent: .codex, store: model.desk, memberLife: model.memberLife)
        let content = NSHostingView(rootView: view.workbenchEnvironment(model))
        window.contentView = content
        try await wait {
            content.layoutSubtreeIfNeeded()
            return self.editor(in: content) != nil
        }
        let input = try XCTUnwrap(editor(in: content))
        XCTAssertTrue(window.makeFirstResponder(input))
        return (window, input)
    }

    private func enter(_ value: String, in editor: NSTextView) {
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }

    func testManualBackupAndPortableExportReadTheLiveEditorWithoutForcingItsTimer() async throws {
        let device = TestStateProtector()
        let (model, store, _) = try await fixture(protector: device)
        let (window, input) = try await mount(model)
        defer { window.close() }
        let password = "fixture-only"
        let topic = try XCTUnwrap(model.lifecycle.host.activeTopic(for: .codex)?.id)
        let file = store.root.appendingPathComponent("state.aesgcm")
        for (index, text) in ["新稿 ☕️\n第二行", ""].enumerated() {
            let prior = try Data(contentsOf: file)
            if text.isEmpty {
                input.selectAll(nil)
                input.deleteBackward(nil)
            } else {
                enter(text, in: input)
            }
            try await wait { model.desk.chatDrafts[.codex] == text }
            let pending = try XCTUnwrap(try scheduledSave(model))
            // Keep the actor until both snapshots are read. Time taken to export
            // cannot turn this into a test of the normal autosave.
            let before = Set(model.backupFiles().map(\.url))
            model.backup()
            let backup = try XCTUnwrap(model.backupFiles().first(where: { !before.contains($0.url) }))
            let reader = try LocalStateStore(root: store.root.appendingPathComponent("read-\(index)"), protector: device)
            let copy = try reader.restore(from: backup.url)
            XCTAssertEqual(copy.conversations.first(where: { $0.id == topic })?.draft, text)
            let target = store.root.appendingPathComponent("copy-\(index).airoomexport")
            XCTAssertTrue(model.exportPortable(to: target, password: password))
            let opened = try reader.openPortable(target, password: password)
            XCTAssertEqual(opened.state.conversations.first(where: { $0.id == topic })?.draft, text)
            XCTAssertEqual(try Data(contentsOf: file), prior)
            XCTAssertFalse(pending.isCancelled)
            XCTAssertTrue(try scheduledSave(model) === pending)
            try await wait { (try? store.load().conversations.first(where: { $0.id == topic })?.draft) == text }
        }
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testRestoreQuestionCancelsTheLiveEditorsPendingSave() async throws {
        let (model, store, backup) = try await fixture()
        let (window, input) = try await mount(model)
        defer { window.close() }
        let file = store.root.appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: backup)
        try damaged.write(to: file, options: .atomic)

        enter("pending", in: input)
        try await wait { model.desk.chatDrafts[.codex] == "pending" }
        let work = try XCTUnwrap(try scheduledSave(model))
        XCTAssertFalse(work.isCancelled)
        // Do not yield the main actor between observing the pending job and starting recovery.
        model.restore(from: backup)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        XCTAssertTrue(work.isCancelled)
        XCTAssertNil(try scheduledSave(model))

        // Allow a missed 800 ms callback to run before checking the original and its copies.
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        model.desk.chatDrafts[.codex] = "memory only"
        model.desk.draftChanged(.codex)
        XCTAssertNil(try scheduledSave(model))

        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        try await Task.sleep(for: .milliseconds(1050))
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertEqual(try store.load().conversations.first { $0.agent == .codex }?.draft, "baseline")
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testLiveEditorPersistsTheDraftAfterTheDelay() async throws {
        let (model, store, _) = try await fixture()
        let (window, input) = try await mount(model)
        defer { window.close() }
        let file = store.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: file)

        enter("save this", in: input)
        try await wait { model.desk.chatDrafts[.codex] == "save this" }
        let work = try XCTUnwrap(try scheduledSave(model))
        XCTAssertEqual(try Data(contentsOf: file), before)
        try await wait { (try? Data(contentsOf: file)) != before }
        XCTAssertEqual(try store.load().conversations.first { $0.agent == .codex }?.draft, "save this")
        XCTAssertFalse(work.isCancelled)
        XCTAssertNil(try scheduledSave(model))
        XCTAssertTrue(runner.requests.isEmpty)
    }

    private func makeInputs(in root: URL) throws -> (text: URL, picture: URL) {
        let text = root.appendingPathComponent("sample.txt")
        try Data("fixture".utf8).write(to: text)
        let picture = root.appendingPathComponent("pixel.png")
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII="
        try XCTUnwrap(Data(base64Encoded: png)).write(to: picture)
        return (text, picture)
    }

    private func assertWritesBlocked(_ model: WorkbenchModel, store: LocalStateStore, source: URL) throws {
        let file = store.root.appendingPathComponent("state.aesgcm")
        let data = try Data(contentsOf: file)
        let original = try Data(contentsOf: source)
        let backups = Set(model.backupFiles().map(\.url))
        let inputs = try makeInputs(in: store.root)
        let export = store.root.appendingPathComponent("blocked.airoomexport")

        model.status.message = nil
        model.archiveStore.persist()
        XCTAssertNil(model.status.message)
        XCTAssertThrowsError(try model.archiveStore.saveArchive())
        XCTAssertThrowsError(try model.archiveStore.saveArchive(SavedState()))
        model.desk.addAttachments([inputs.text], to: .codex)
        XCTAssertTrue(try store.attachmentIDs().isEmpty)
        XCTAssertNil(model.storeMemberImage(inputs.picture))
        XCTAssertTrue(try store.attachmentIDs().isEmpty)
        model.backup()
        XCTAssertEqual(Set(model.backupFiles().map(\.url)), backups)
        XCTAssertFalse(model.exportPortable(to: export, password: "fixture-passphrase"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.path))
        model.deleteBackup(source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try? Data(contentsOf: source), original)
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testWritesStayBlockedThroughTheRestoreQuestionAndCancellation() async throws {
        let (model, store, source) = try await fixture()
        let file = store.root.appendingPathComponent("state.aesgcm")
        try damaged.write(to: file, options: .atomic)
        model.restore(from: source)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        for mode in [StorageStatus.unavailable, .memoryOnly] {
            if mode == .memoryOnly { model.cancelUnverifiedRestore() }
            XCTAssertEqual(model.archiveStore.storage, mode)
            try assertWritesBlocked(model, store: store, source: source)
            XCTAssertEqual(try Data(contentsOf: copy), damaged)
            XCTAssertEqual(try Data(contentsOf: file), damaged)
        }

        model.restore(from: source)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        let inputs = try makeInputs(in: store.root)
        let export = store.root.appendingPathComponent("restored.airoomexport")
        model.desk.addAttachments([inputs.text], to: .codex)
        XCTAssertFalse(try store.attachmentIDs().isEmpty)
        XCTAssertNotNil(model.storeMemberImage(inputs.picture))
        let count = model.backupFiles().count
        model.backup()
        XCTAssertEqual(model.backupFiles().count, count + 1)
        XCTAssertTrue(model.exportPortable(to: export, password: "fixture-passphrase"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: export.path))
        model.deleteBackup(source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testSuspensionBlocksWritesEvenWhenTheFileIsReadable() async throws {
        // A damaged file could hide a missing guard by failing to decode further downstream.
        for memoryOnly in [false, true] {
            let (model, store, source) = try await fixture()
            model.archiveStore.state.storageAvailable = false
            model.archiveStore.state.memoryOnly = memoryOnly
            XCTAssertEqual(model.archiveStore.storage, memoryOnly ? .memoryOnly : .unavailable)
            try assertWritesBlocked(model, store: store, source: source)
        }
    }
}
