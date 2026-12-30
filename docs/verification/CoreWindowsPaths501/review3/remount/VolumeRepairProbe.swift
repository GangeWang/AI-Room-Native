#if os(macOS)
import AIROOMAppleStorage
import AIROOMFiles
import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import AIROOMCore

/// Run only in dedicated xctest processes on the two disposable APFS images.
/// The writer exits in the production publication callback with no Swift unwinding.
final class VolumeRepairProbe: XCTestCase {
    func testOneProcess() throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["AR513_ID"].flatMap(UUID.init(uuidString:)),
              let stable = env["AR513_STABLE"].flatMap(UUID.init(uuidString:)),
              let mode = env["AR513_MODE"], ["before", "after", "clean"].contains(mode),
              let task = env["AR513_TASK"], ["write", "open", "retry", "partial", "check"].contains(task),
              let path = env["AR513_DIR"] else { throw XCTSkip("Requires diskprobe.py and run.py.") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let fs = TransactionFiles()
        guard dir.lastPathComponent == "case-\(id)", try fs.entry(at: dir)?.kind == .directory,
              try fs.read(dir.appendingPathComponent("token")) == Data(stable.uuidString.utf8) else {
            return XCTFail("Unrecognized disposable case.")
        }
        let root = dir.appendingPathComponent("data", isDirectory: true)
        let live = root.appendingPathComponent("state.aesgcm")
        let attachment = root.appendingPathComponent("attachments/\(id).aesgcm")
        let archive = dir.appendingPathComponent("complete.airoomexport")
        let incomplete = dir.appendingPathComponent("partial.airoomexport")
        let marker = dir.appendingPathComponent("writer.json")
        let key = SymmetricKey(data: Data(id.uuidString.utf8.prefix(32)))
        let device = KeychainStateProtector(key: { key })
        let store = try LocalStateStore(root: root, protector: device, exportCrypto: fixtureExportCrypto)
        let new = Data("replacement".utf8), old = Data("unreadable attachment".utf8)
        let kept = Data("unaffected".utf8), password = "volume fixture only"
        if task == "write" {
            try store.storeAttachment(kept, id: stable)
            let second = ChatAttachment(id: stable, fileName: "stable.txt", kind: .text, mediaType: "text/plain", byteCount: kept.count)
            var state = SavedState(conversations: [Conversation(agent: .claude, title: "sample",
                messages: [ChatMessage(role: .user, body: "fixture", attachments: [second])])])
            state.settings.userName = "incomplete"
            try store.save(state)
            try store.exportPortable(to: incomplete, password: password, rounds: 10_000)
            let item = ChatAttachment(id: id, fileName: "note.txt", kind: .text, mediaType: "text/plain", byteCount: new.count)
            state.conversations[0].messages[0].attachments.insert(item, at: 0)
            try store.storeAttachment(new, id: id)
            state.settings.userName = "imported"
            try store.save(state)
            try store.exportPortable(to: archive, password: password, rounds: 10_000)
            let info = try JSONEncoder().encode([mode, String(getpid())])
            if mode == "clean" {
                try info.write(to: marker, options: .withoutOverwriting)
                return
            }
            state.settings.userName = "prior"
            try store.save(state)
            try old.write(to: attachment)
            let writer = try LocalStateStore(root: root, protector: device, exportCrypto: fixtureExportCrypto,
                publish: { source, target in
                    guard target == live else { try FilePublication.publish(source, to: target); return }
                    if mode == "after" { try FilePublication.publish(source, to: target) }
                    try info.write(to: marker, options: .withoutOverwriting)
                    _exit(mode == "before" ? 86 : 87)
                }, setFilePermissions: { _ in })
            _ = try writer.importPortable(writer.openPortable(archive, password: password))
            return XCTFail("Writer never reached publication.")
        }
        let writer = try JSONDecoder().decode([String].self, from: fs.read(marker))
        XCTAssertEqual(writer.first, mode)
        XCTAssertNotEqual(writer.last, String(getpid()))
        var out = ["mode": mode, "task": task, "writer": writer[1], "pid": String(getpid())]
        func errorName(_ error: Error) -> String {
            if error is AttachmentRollbackError { return "AttachmentRollbackError" }
            if let error = error as? CocoaError { return "CocoaError-\(error.code.rawValue)" }
            return String(describing: type(of: error))
        }
        func record(_ field: String, _ operation: () throws -> String) {
            do { out[field] = try operation() }
            catch { out[field] = "blocked:" + errorName(error) }
        }
        if task == "retry" || task == "partial" {
            let input = try store.openPortable(task == "partial" ? incomplete : archive, password: password)
            XCTAssertEqual(input.attachments[stable.uuidString], kept)
            if task == "partial" { XCTAssertNil(input.attachments[id.uuidString]) }
            else { XCTAssertEqual(input.attachments[id.uuidString], new) }
            record("import") { try store.importPortable(input).settings.userName }
        }
        record("state") {
            let saved = try store.load()
            let ids = saved.conversations.first?.messages.first?.attachments.map(\.id)
            return ids == [id, stable] ? saved.settings.userName : "unexpected:" + saved.settings.userName
        }
        record("affected") { try store.loadAttachment(id: id) == new ? "replacement" : "unexpected" }
        record("unaffected") { try store.loadAttachment(id: stable) == kept ? "unchanged" : "unexpected" }
        if task != "partial" {
            record("export") {
                let raw = try store.exportPortable(password: password, rounds: 10_000)
                let result = try PortableExportCodec.open(raw, password: password, using: fixtureExportCrypto)
                return result.attachments == [id.uuidString: new, stable.uuidString: kept] ? result.state.settings.userName : "incomplete"
            }
        }
        let contents = try fs.children(of: root)
        out["materialFolders"] = String(contents.filter { $0.lastPathComponent.hasPrefix(".material-") }.count)
        out["priorAtLivePath"] = String((try? fs.read(attachment)) == old)
        let retained = contents.filter { $0.lastPathComponent.hasPrefix("attachment-recovery-") }
        out["priorRetained"] = String(retained.contains { (try? fs.read($0.appendingPathComponent(attachment.lastPathComponent))) == old })
        let result = dir.appendingPathComponent("result-\(task).json")
        try JSONEncoder().encode(out).write(to: result, options: .withoutOverwriting)
    }
}
#endif
