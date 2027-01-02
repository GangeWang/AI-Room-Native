import Foundation
import AIROOMFiles
import AIROOMCrypto
#if os(Windows)
import WinSDK
#else
import Glibc
#endif
@testable import AIROOMCore

// Every case creates an independent synthetic key for the official cross-platform AES-GCM codec.
private struct FixtureCipher: StateProtector {
    let key: Data
    func seal(_ data: Data) throws -> Data { try AuthenticatedCipher.sealCombined(data, key: key) }
    func open(_ data: Data) throws -> Data { try AuthenticatedCipher.openCombined(data, key: key) }
}

// A separate executable, linked to the original SwiftPM debug products.
// Root and key are explicitly provided. No production files or Keychain keys.
private enum ProbeFailure: Error { case scope, fixture, wrongExitPoint, retained }
private func require(_ value: Bool) throws { if !value { throw ProbeFailure.fixture } }

private func emit(_ value: [String: Any]) throws {
    var bytes = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    bytes.append(10)
    try FileHandle.standardOutput.write(contentsOf: bytes)
}

private func checkpoint(_ label: String, item: URL, root: URL) throws -> Never {
    let prefix = try FileAccessPath.ordinary(root).standardizedFileURL.path.replacingOccurrences(of: "\\", with: "/") + "/"
    let path = try FileAccessPath.ordinary(item).standardizedFileURL.path.replacingOccurrences(of: "\\", with: "/")
    guard path.hasPrefix(prefix), path.contains("/.write-") || path.contains("/.backup-") else {
        throw ProbeFailure.scope
    }
    let evidence: [String: Any] = ["hook": label, "item": String(path.dropFirst(prefix.count))]
    try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys])
        .write(to: root.deletingLastPathComponent().appendingPathComponent("trigger.json"), options: .withoutOverwriting)
    if ProcessInfo.processInfo.environment["QA543_WAIT"] == "hold" {
        let release = root.deletingLastPathComponent().appendingPathComponent("resume")
        let deadline = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: release.path) {
            guard Date() < deadline else { throw ProbeFailure.fixture }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }
    // No PID is accepted from a caller. No other process can be targeted.
    #if os(Windows)
    _ = TerminateProcess(GetCurrentProcess(), 83)
    exit(86)
    #else
    _ = Glibc.raise(SIGKILL)
    Glibc._exit(86)
    #endif
}

// Observe authenticated data only. For the backup case the complete staged
// copy is already present, before openState decodes and publishes it.
private struct BackupCheckpoint: StateProtector {
    let cipher: FixtureCipher
    let root: URL
    let point: String
    func seal(_ plaintext: Data) throws -> Data {
        if point == "receipt", plaintext.starts(with: Data("AIROOM-private-archive-write-v1\n".utf8)) {
            let folders = try TransactionFiles().children(of: root).filter { $0.lastPathComponent.hasPrefix(".write-") }
            guard folders.count == 1 else { throw ProbeFailure.fixture }
            try checkpoint(point, item: folders[0].appendingPathComponent("state.aesgcm"), root: root)
        }
        return try cipher.seal(plaintext)
    }
    func open(_ ciphertext: Data) throws -> Data {
        let clear = try cipher.open(ciphertext)
        if point == "backup" || point == "restore-backup" {
            let staged = root.appendingPathComponent("backups")
            let bytes = Data("AIROOM1\n".utf8) + ciphertext
            if try bytes == Data(contentsOf: root.appendingPathComponent("state.aesgcm")) {
                let disk = TransactionFiles()
                let matches = try disk.children(of: staged).filter {
                    guard $0.lastPathComponent.hasPrefix(".backup-"), try disk.entry(at: $0)?.kind == .regular else { return false }
                    return try Data(contentsOf: $0) == bytes
                }
                if matches.count == 1 { try checkpoint(point, item: matches[0], root: root) }
            }
        }
        return clear
    }
}

private func run() throws {
    // Every Swift child is short-lived. Verify its own CPU mask even if a parent sampler misses it.
    var mask: DWORD_PTR = 0
    var system: DWORD_PTR = 0
    if !GetProcessAffinityMask(GetCurrentProcess(), &mask, &system) || mask != 255 { ExitProcess(87) }
    let fm = FileManager.default
    let base = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
    let root = base.appendingPathComponent("data", isDirectory: true)
    let env = ProcessInfo.processInfo.environment
    guard let token = env["QA543_TOKEN"], let attachment = UUID(uuidString: token),
          base.lastPathComponent.hasPrefix("case-"), try TransactionFiles().entry(at: root)?.kind == .directory,
          try Data(contentsOf: base.appendingPathComponent("owner.marker")) == Data(token.utf8),
          CommandLine.arguments.count == 2 else { throw ProbeFailure.scope }
    let keyBytes = try Data(contentsOf: base.appendingPathComponent("synthetic.key"))
    try require(keyBytes.count == 32)
    let cipher = FixtureCipher(key: keyBytes)
    let action = CommandLine.arguments[1]
    let point = env["QA543_POINT"] ?? ""
    if action == "verify" {
        // Inspect selected synthetic payloads before a new store can perform
        // startup housekeeping. Only regular files under the marked root.
        let paths = try JSONDecoder().decode([String].self, from: Data(contentsOf: base.appendingPathComponent("verify.json")))
        let files = SealedFiles(protector: cipher, publish: { _, _ in throw ProbeFailure.scope },
                                setPermissions: { _ in throw ProbeFailure.scope })
        var decoded: [String: String] = [:]
        let disk = TransactionFiles()
        for path in paths {
            let parts = try WorkspaceRoot.pathComponents(path)
            guard let leaf = parts.last else { throw ProbeFailure.scope }
            var parent = root
            for part in parts.dropLast() {
                parent.appendPathComponent(part, isDirectory: true)
                try require(disk.entry(at: parent)?.kind == .directory)
            }
            let file = parent.appendingPathComponent(leaf, isDirectory: false)
            try require(disk.entry(at: file)?.kind == .regular)
            let sealed = try Data(contentsOf: file)
            if parts.first == "attachments" {
                decoded[path] = String(decoding: try files.open(sealed), as: UTF8.self)
            } else {
                decoded[path] = try files.openState(sealed).settings.userName
            }
        }
        try emit(decoded)
        return
    }
    let store: LocalStateStore
    if point.isEmpty {
        store = try LocalStateStore(root: root, protector: cipher, exportCrypto: nil)
    } else {
        guard action.hasPrefix("write-") else { throw ProbeFailure.scope }
        let watch = BackupCheckpoint(cipher: cipher, root: root, point: point)
        store = try LocalStateStore(root: root, protector: watch, publish: { source, target in
            let staging = source.deletingLastPathComponent()
            guard staging.lastPathComponent.hasPrefix(".write-"), source.lastPathComponent == target.lastPathComponent,
                  staging.deletingLastPathComponent().standardizedFileURL.path == target.deletingLastPathComponent().standardizedFileURL.path else {
                throw ProbeFailure.scope
            }
            let isState = target.lastPathComponent == "state.aesgcm"
            let isDraft = target.lastPathComponent.hasPrefix(".backup-")
            let isAttachment = target.deletingLastPathComponent().lastPathComponent == "attachments"
            if (isState && ["save", "restore-write"].contains(point)) ||
                (isAttachment && point == "attachment") || (isDraft && point == "draft-write") {
                try checkpoint(point, item: source, root: root)
            }
            try FilePublication.publish(source, to: target)
            if isState && point == "save-published" { try checkpoint(point, item: staging, root: root) }
            if isDraft && point == "draft-published" { try checkpoint(point, item: staging, root: root) }
        }, setFilePermissions: { file in
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        })
    }

    func state(_ revision: Int) -> SavedState {
        var settings = NativeSettings(userName: "QA543-v\(revision)")
        settings.checkForUpdates = false
        return SavedState(settings: settings, conversations: [Conversation(agent: .claude, title: "local-\(revision)")])
    }
    let originalAttachment = Data("synthetic attachment v1\n".utf8)
    switch action {
    case "seed":
        try require(fm.contentsOfDirectory(atPath: root.path).isEmpty)
        try store.storeAttachment(originalAttachment, id: attachment)
        try store.save(state(0))
        _ = try store.backup()
        try store.save(state(1))
    case "write-save":
        try store.save(state(2))
    case "write-backup":
        _ = try store.backup()
    #if FIXED543
    case "write-metadata":
        let files = SealedFiles(protector: cipher, publish: { try FilePublication.publish($0, to: $1) },
                                setPermissions: { file in
                                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                                })
        var shelf = StateBackups(directory: root.appendingPathComponent("backups", isDirectory: true),
                                state: root.appendingPathComponent("state.aesgcm"), files: files, migrate: {})
        let live = shelf.applyMetadata
        var count = 0
        shelf.applyMetadata = { file, attributes in
            count += 1
            let step = count == 1 ? "initial" : "overlay"
            if point == step + "-before" { try checkpoint(point, item: file, root: root) }
            try live(file, attributes)
            if point == step + "-after" { try checkpoint(point, item: file, root: root) }
        }
        try MaterialTransaction(root: root).locked {
            _ = try shelf.make(beforeRestore: false, drafts: BackupDrafts(unsaved: state(2), pending: nil))
        }
    #endif
    case "write-restore":
        let backups = try store.listedBackups()
        try require(backups.count == 1)
        _ = try store.restore(from: backups[0].url)
    case "write-draft":
        _ = try store.backup(drafts: BackupDrafts(unsaved: state(2), pending: nil))
    case "write-attachment":
        try store.storeAttachment(Data("synthetic attachment v2\n".utf8), id: attachment)
    case "reopen":
        if env["QA543_WAIT"] == "reader" {
            try Data([1]).write(to: base.appendingPathComponent("reader-started"), options: .withoutOverwriting)
        }
        let state = try store.load()
        let listing = try store.backupListing()
        let backups = try listing.files.map { url in
            (url.beforeRestore ? "safety:" : "manual:") + (try store.preview(url.url).ownerName)
        }.sorted()
        let item = try store.loadAttachment(id: attachment)
        let idCount = try store.attachmentIDs().count
        try emit(["state": state.settings.userName, "titles": state.conversations.map(\.title),
                  "backups": backups, "skipped": listing.skipped, "attachments": idCount,
                  "attachment": String(decoding: item, as: UTF8.self)])
        return
    default: throw ProbeFailure.scope
    }
    if !point.isEmpty { throw ProbeFailure.wrongExitPoint }
    try emit(["done": action])
}

do { try run() }
catch {
    try? FileHandle.standardError.write(contentsOf: Data("probe error: \(error)\n".utf8))
    exit(89)
}
