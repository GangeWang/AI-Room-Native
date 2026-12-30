#if os(macOS)
import AIROOMAppleStorage
import AIROOMFiles
import CryptoKit
import Darwin
import XCTest
@testable import AIROOMCore

/// Run only this case in a disposable xctest process. The writer intentionally
/// exits inside the real import callback, without Swift unwinding or cleanup.
final class RestartProbe513: XCTestCase {
    func testOneProcess() throws {
        let env = ProcessInfo.processInfo.environment
        guard let caseID = env["AIROOM_513_CASE"].flatMap(UUID.init(uuidString:)),
              let stage = env["AIROOM_513_STAGE"], ["before", "after", "read"].contains(stage) else {
            throw XCTSkip("This probe needs its own writer or reader process.")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIROOM-restart-\(caseID)", isDirectory: true)
        let disk = TransactionFiles()
        let topic = dir.appendingPathComponent("local", isDirectory: true)
        let backup = dir.appendingPathComponent("export.airoomexport")
        let live = topic.appendingPathComponent("state.aesgcm")
        let file = topic.appendingPathComponent("attachments/\(caseID).aesgcm")
        let protector = KeychainStateProtector(key: { SymmetricKey(data: Data(caseID.uuidString.utf8.prefix(32))) })
        let new = Data("test attachment".utf8), old = Data("unreadable fixture".utf8)
        let marker = dir.appendingPathComponent("phase")
        if stage == "read" {
            guard try disk.entry(at: dir)?.kind == .directory else { return XCTFail("Missing test directory") }
            let point = try JSONDecoder().decode([String].self, from: disk.read(marker))
            XCTAssertEqual(point.count, 2)
            XCTAssertNotEqual(point.last, String(getpid()))
            let committed = point.first == "after"
            func pending() throws -> [URL] {
                try disk.children(of: topic).filter { $0.lastPathComponent.hasPrefix(".material-") }
            }
            XCTAssertEqual(try pending().count, 1)
            let store = try LocalStateStore(root: topic, protector: protector, exportCrypto: fixtureExportCrypto)
            XCTAssertEqual(try store.loadAttachment(id: caseID), new)
            let reopened = try store.load()
            XCTAssertEqual(reopened.settings.userName, committed ? "from export" : "before import")
            XCTAssertEqual(reopened.conversations.first?.messages.first?.attachments.first?.id, caseID)
            let saved = try disk.children(of: topic).filter { $0.lastPathComponent.hasPrefix("attachment-recovery-") }
            XCTAssertEqual(saved.count, committed ? 1 : 0)
            if committed {
                XCTAssertEqual(try store.loadAttachment(id: caseID), new)
                XCTAssertEqual(try disk.read(XCTUnwrap(saved.first).appendingPathComponent(file.lastPathComponent)), old)
            } else {
                XCTAssertEqual(try disk.read(file), old)
                let input = try store.openPortable(backup, password: "fixture only")
                _ = try store.importPortable(input)
                XCTAssertEqual(try store.loadAttachment(id: caseID), new)
                XCTAssertEqual(try store.load().settings.userName, "from export")
            }
            XCTAssertTrue(try pending().isEmpty)
            print("restart \(point[0]) writer \(point[1]) reader \(getpid()) checked")
            try disk.removeDirectory(dir)
            return
        }
        try disk.createPrivateDirectory(dir)
        let seed = try LocalStateStore(root: topic, protector: protector, exportCrypto: fixtureExportCrypto)
        let item = ChatAttachment(id: caseID, fileName: "note.txt", kind: .text, mediaType: "text/plain", byteCount: new.count)
        try seed.storeAttachment(new, id: caseID)
        var state = SavedState(conversations: [Conversation(agent: .claude, title: "sample",
            messages: [ChatMessage(role: .user, body: "fixture", attachments: [item])])])
        state.settings.userName = "from export"
        try seed.save(state)
        try seed.exportPortable(to: backup, password: "fixture only", rounds: 10_000)
        state.settings.userName = "before import"
        try seed.save(state)
        try old.write(to: file)
        let store = try LocalStateStore(root: topic, protector: protector, exportCrypto: fixtureExportCrypto,
            publish: { source, target in
                guard target == live else { try FilePublication.publish(source, to: target); return }
                if stage == "after" { try FilePublication.publish(source, to: target) }
                try JSONEncoder().encode([stage, String(getpid())]).write(to: marker, options: .withoutOverwriting)
                _exit(stage == "before" ? 86 : 87)
            }, setFilePermissions: { _ in })
        _ = try store.importPortable(store.openPortable(backup, password: "fixture only"))
        XCTFail("Writer never reached state publication")
    }
}
#endif
