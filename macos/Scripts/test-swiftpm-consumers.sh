#!/bin/bash
# Compile a real SwiftPM client and the presentation sources across a package
# boundary. Neither can use @testable or declarations internal to AIROOMNative.
set -euo pipefail
cd "$(dirname "$0")/.."
client="$(mktemp -d "${TMPDIR:-/tmp}/airoom-consumer.XXXXXXXX")"
trap 'rm -rf "$client"' EXIT
mkdir -p "$client/Sources/Consumer"
cp -R Sources/AIROOMPresentation "$client/Sources/SeparatePresentation"
# The path alias avoids embedding a machine-specific path into this test manifest.
ln -s "$PWD" "$client/AIROOMNative"
cat > "$client/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription

let core = Target.Dependency.product(name: "AIROOMCore", package: "AIROOMNative")
let storage = Target.Dependency.product(name: "AIROOMAppleStorage", package: "AIROOMNative")
let stage = Target.Dependency.product(name: "AIROOMAppleStage", package: "AIROOMNative")
let presentation = Target.Dependency.product(name: "AIROOMPresentation", package: "AIROOMNative")
let package = Package(
    name: "ConsumerCheck", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "AIROOMNative")],
    targets: [
        .target(name: "SeparatePresentation", dependencies: [core]),
        .executableTarget(name: "Consumer", dependencies: [core, presentation, storage, stage, "SeparatePresentation"])
    ])
SWIFT
cat > "$client/Sources/Consumer/main.swift" <<'SWIFT'
import Foundation
import AIROOMCore
import AIROOMAppleStage
import AIROOMAppleStorage
import AIROOMPresentation
import SeparatePresentation

// Only the Mac host imports the default stage constructors. Check them
// across the package boundary without starting devices or requesting access.
@MainActor func macStage() {
    let director = LiveStageDirector()
    let speaker: any SpeechPlaying = SpeechPlayer()
    _ = LiveStageDirector(speech: speaker)
    _ = VTubeStudioLauncher()
    _ = VTubeStudioClient()
    _ = OBSClient()
    _ = OBSShowDirector(writeBackground: { _, _ in "fixture" })
    director.stop()
}
let macHost: @MainActor () -> Void = macStage
_ = macHost
print("Mac stage API compiled")

// Subscriptions must work from a separate package, without @testable or UI bridges.
@MainActor func exerciseObservers() {
    let activity = ActivityState()
    var before: [Bool] = []
    let token: WillChangeSubscription = activity.observeWillChange { before.append(activity.liveActive) }
    activity.liveActive = true
    token.cancel()
    activity.liveActive = false
    precondition(before == [false])
}
@MainActor func watchArchive(_ archive: ArchiveState) -> WillChangeSubscription {
    archive.observeWillChange {}
}
await MainActor.run { exerciseObservers() }
print("Core state subscription client passed")

// Existing Mac clients can still render a preview without launching a real CLI.
let loginPreview: String = LoginScript.contents(agent: .codex, executable: URL(fileURLWithPath: "/fixture/codex"))
precondition(loginPreview.hasPrefix("#!/bin/zsh") && loginPreview.contains("'/fixture/codex' login"))
print("Mac login preview client passed")

// The companion and process split must not require new imports in a Core client.
struct ClientGit: AIROOMCore.GitRunning {
    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> AIROOMCore.GitResult {
        AIROOMCore.GitResult(status: 0, stdout: input ?? Data())
    }
}
let git: any AIROOMCore.GitRunning = ClientGit()
let raw = Data([0, 255])
let echoed = try git.run(["status"], in: URL(fileURLWithPath: "."), input: raw)
precondition(echoed.succeeded && echoed.stdout == raw)
let member: AIROOMCore.MemberID = .codex
let character = AIROOMCore.LiveCharacterStage(agent: member)
let saved = try JSONEncoder().encode(character)
let restored = try JSONDecoder().decode(AIROOMCore.LiveCharacterStage.self, from: saved)
precondition(restored == character && restored.agent.rawValue == "Codex")
let request = AIROOMCore.CommandLinkMessage(kind: .hello, server: AIROOMCore.CommandTools.Server.command.rawValue)
precondition(AIROOMCore.CommandLinkMessage.parse(request.encoded()) == request)
let listener: (any AIROOMCore.LineSocketListening).Type = (any AIROOMCore.LineSocketListening).self
_ = listener
print("Core execution and stage client passed")

// An external consumer can still name both hashing protocols through Core.
let stream: any AIROOMCore.SHA256Stream = ContentHash.sha256Stream()
let providerType: (any AIROOMCore.SHA256Hashing).Type = AIROOMCore.SHA256Hashing.self
stream.update(Data("abc".utf8))
precondition(ContentHash.hex(stream.finalize()) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
print("Core hash client passed")

// Existing hosts can supply their own selection policy using the Core name.
struct ClientFileAccess: AIROOMCore.ScopedFileAccess {
    func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T { try body() }
}

// Check the public Mac entry points without accessing the user's Keychain.
struct LockedDevice: StateProtector {
    func seal(_ plaintext: Data) throws -> Data { throw StateProtectionError.encryptionUnavailable }
    func open(_ ciphertext: Data) throws -> Data { throw StateProtectionError.encryptionUnavailable }
}
let root = FileManager.default.temporaryDirectory.appendingPathComponent("storage-client-" + UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: root) }
let device = try LocalStateStore(root: root)
precondition(device.root == root)
let _ = AttachmentImporter(persistence: device, fileAccess: ClientFileAccess())
print("Core file access client passed")
let topic = UUID()
let desk = try DeskWorkspace(root: root) { snapshot in
    let destination = root.appendingPathComponent("kept")
    try FileManager.default.moveItem(at: snapshot, to: destination)
    return destination
}
let retained = root.appendingPathComponent("rounds/retained-\(topic)-\(UUID())", isDirectory: true)
try FileManager.default.createDirectory(at: retained, withIntermediateDirectories: true)
let discarded = try desk.discard(topic: topic)
precondition(discarded.trashedSnapshots.map(\.lastPathComponent) == ["kept"])
precondition(discarded.remainingSnapshots.isEmpty)
print("Core reversible trash client passed")
let isolated = try LocalStateStore(root: root, protector: LockedDevice())
let file = root.appendingPathComponent("empty.airoomexport")
try isolated.exportPortable(to: file, password: "fixture-only", rounds: 10_000)
let decoded = try PortableExportCodec.open(Data(contentsOf: file), password: "fixture-only")
precondition(decoded.version == 1 && decoded.attachments.isEmpty)
do {
    try isolated.save(decoded.state)
    fatalError("Expected the injected protector to fail")
} catch StateProtectionError.encryptionUnavailable {}
precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("state.json").path))
precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
print("Apple storage client passed")

let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let catalog = try JSONDecoder().decode([String: String].self, from: data)
precondition(catalog.count == 129)
for language in InterfaceLanguage.allCases {
    var archiveKeyCount = 0
    for (key, english) in catalog {
        let expected = language == .english ? english : key
        if let recorded = language.archiveText(for: key) {
            precondition(recorded == expected, "Archive mismatch for \(key)")
            archiveKeyCount += 1
        }
        precondition(AIROOMPresentation.LocalizedUI.text(key, language: language) == expected, "Product mismatch for \(key)")
        precondition(SeparatePresentation.LocalizedUI.text(key, language: language) == expected, "Split mismatch for \(key)")
    }
    precondition(archiveKeyCount == 8)
    let unknown = "Custom 🍵\nUntranslated"
    precondition(language.archiveText(for: unknown) == nil)
    precondition(language.archiveText(for: "茶歇室") == nil)
    precondition(AIROOMPresentation.LocalizedUI.text(unknown, language: language) == unknown)
    precondition(SeparatePresentation.LocalizedUI.text(unknown, language: language) == unknown)
}
precondition(AIROOMPresentation.LocalizedUI.phase(.reviewing, language: .english) == "Review")
precondition(SeparatePresentation.LocalizedUI.change(.deleted, language: .zhTW) == "刪除")
print("SwiftPM clients passed: \(catalog.count) keys in \(InterfaceLanguage.allCases.count) languages, product and separate target")
SWIFT
swift run --package-path "$client" -c "${1:-debug}" -j 4 Consumer "$PWD/Tests/Fixtures/interface-279.json"
