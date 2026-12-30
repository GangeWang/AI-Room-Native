#if os(macOS)
import AIROOMAppleStorage
import AIROOMFiles
import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import AIROOMCore

/// Retry the complete import on a copy of an interrupted writer, then lose
/// the ability to archive the old receipt immediately after publication.
final class PostPublicationProbe: XCTestCase {
    func testCopiedRetry() throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["AR513_ID"].flatMap(UUID.init(uuidString:)),
              let stable = env["AR513_STABLE"].flatMap(UUID.init(uuidString:)),
              let task = env["AR513_TASK"], ["stop", "locked"].contains(task),
              let path = env["AR513_DIR"] else { throw XCTSkip("Needs the isolated copy made by post.py.") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let fs = TransactionFiles()
        guard dir.lastPathComponent == "case-\(id)", try fs.entry(at: dir)?.kind == .directory,
              try fs.read(dir.appendingPathComponent("token")) == Data(stable.uuidString.utf8) else {
            return XCTFail("Unrecognized disposable case.")
        }
        let root = dir.appendingPathComponent("data", isDirectory: true)
        guard try fs.entry(at: root)?.kind == .directory else { return XCTFail("Expected our private data directory.") }
        let live = root.appendingPathComponent("state.aesgcm")
        let key = SymmetricKey(data: Data(id.uuidString.utf8.prefix(32)))
        let device = KeychainStateProtector(key: { key })
        let marker = dir.appendingPathComponent("published.json")
        let store = try LocalStateStore(root: root, protector: device, exportCrypto: fixtureExportCrypto,
            publish: { source, target in
                try FilePublication.publish(source, to: target)
                guard target == live else { return }
                try JSONEncoder().encode([task, String(getpid())]).write(to: marker, options: .withoutOverwriting)
                if task == "stop" { _exit(88) }
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
            }, setFilePermissions: { _ in })
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        let archive = dir.appendingPathComponent("complete.airoomexport")
        let input = try store.openPortable(archive, password: "volume fixture only")
        let value: String
        do { value = try store.importPortable(input).settings.userName }
        catch {
            let err = error as NSError
            value = "blocked:\(err.domain)-\(err.code)"
        }
        try Data(value.utf8).write(to: dir.appendingPathComponent("reported"), options: .withoutOverwriting)
    }
}
#endif
