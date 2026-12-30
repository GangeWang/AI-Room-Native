import AIROOMCore
import AIROOMIdentity
import Foundation
import XCTest

/// The desk has accepted the edit and shown it, but the autosave has not run yet.
@MainActor
final class DeskBackupTests: XCTestCase {
    @MainActor private final class Clock: DraftSaveScheduling {
        var save: (@MainActor () -> Void)?
        func replace(after milliseconds: Int, _ save: @escaping @MainActor () -> Void) {
            XCTAssertEqual(milliseconds, 800)
            self.save = save
        }
        func cancel() { save = nil }
    }

    func testManualBackupKeepsTheAcknowledgedDeskTextAndAnExplicitClear() async throws {
        try await check(portable: false)
    }

    func testExportKeepsTheAcknowledgedDeskTextAndAnExplicitClear() async throws {
        try await check(portable: true)
    }

    private func check(portable: Bool) async throws {
        let prior = "第一行甲 😸\n沒送出的 café"
        let topic = Conversation(agent: .claude, draft: prior)
        let clock = Clock()
        let bench = try await DeskBench(SavedState(conversations: [topic]), draftScheduler: clock, exportCrypto: PlainExportCrypto())
        defer { bench.close() }
        let disk = try HostBench.store(bench.data)
        try await bench.call("open", ["view": "settings", "key": ""])
        for (index, edit) in ["目的端原稿 💾", ""].enumerated() {
            try await bench.desk("draft", ["text": edit, "edit": index + 1])
            try await bench.wait("acknowledged") { bench.object("draft")["text"] as? String == edit }
            XCTAssertNotNil(clock.save)
            XCTAssertEqual(try disk.load().conversations.first(where: { $0.id == topic.id })?.draft, prior)
            let target = bench.root.appendingPathComponent("target-\(index)")
            let reader = try LocalStateStore(root: target, protector: PlainProtector(), exportCrypto: PlainExportCrypto())
            if portable {
                let path = bench.root.appendingPathComponent("desk-\(index).airoomexport")
                let password = "fixture-only"
                try await bench.call("settings.export", ["path": path.path, "password": password])
                _ = try reader.importPortable(reader.openPortable(path, password: password))
            } else {
                let before = Set(disk.backups().map(\.url))
                try await bench.call("settings.backUp")
                let made = disk.backups().filter { !before.contains($0.url) }
                XCTAssertEqual(made.count, 1)
                _ = try reader.restore(from: XCTUnwrap(made.first?.url))
            }
            let reopened = try HostBench.store(target).load()
            XCTAssertEqual(reopened.conversations.first(where: { $0.id == topic.id })?.draft, edit)
            XCTAssertEqual(try disk.load().conversations.first(where: { $0.id == topic.id })?.draft, prior)
            XCTAssertNotNil(clock.save, "Taking a copy must not consume the pending save.")
        }
        clock.save?()
        XCTAssertEqual(try disk.load().conversations.first(where: { $0.id == topic.id })?.draft, "")
    }
}
