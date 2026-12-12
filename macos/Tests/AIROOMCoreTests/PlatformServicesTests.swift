import Foundation
import XCTest
@testable import AIROOMCore

/// The platform services the core uses, and that the core goes through them.
final class PlatformServicesTests: XCTestCase {
    func testSHA256MatchesKnownDigests() {
        XCTAssertEqual(ContentHash.sha256Hex(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(ContentHash.sha256Hex(Data()),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(ZCode.sha256Hex(Data("abc".utf8)), ContentHash.sha256Hex(Data("abc".utf8)))
    }

    func testHashingInPiecesGivesTheSameDigest() {
        let data = Data((0..<10_000).map { UInt8($0 % 251) })
        let stream = ContentHash.sha256Stream()
        var offset = 0
        while offset < data.count {
            let end = min(offset + 777, data.count)
            stream.update(data.subdata(in: offset..<end))
            offset = end
        }
        XCTAssertEqual(stream.finalize(), ContentHash.sha256(data))
    }

    func testFileAccessReturnsTheBodyAndPassesErrorsOn() {
        struct Boom: Error {}
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-none-\(UUID())")
        XCTAssertEqual(PlatformDefaults.fileAccess.withAccess(to: url) { 7 }, 7)
        XCTAssertThrowsError(try PlatformDefaults.fileAccess.withAccess(to: url) { () throws -> Int in throw Boom() }) {
            XCTAssertTrue($0 is Boom)
        }
    }

    @MainActor
    func testTheStageSpeaksThroughTheVoiceItIsGiven() async {
        let voice = FakeSpeech()
        let director = LiveStageDirector(speech: voice)
        let event = LiveEvent(turnID: UUID(), sequence: 0, speaker: .claude, utterance: "hello", emotion: .neutral)
        await director.perform([event], stage: LiveStageSettings(speechEnabled: true, vtsEnabled: false), language: .english)
        XCTAssertEqual(voice.spoken, ["hello"])
        director.stop()
        XCTAssertEqual(voice.stops, 1)
    }

    @MainActor
    func testTheStageStaysSilentWhenSpeechIsOff() async {
        let voice = FakeSpeech()
        let director = LiveStageDirector(speech: voice)
        let event = LiveEvent(turnID: UUID(), sequence: 0, speaker: .claude, utterance: "quiet", emotion: .neutral)
        await director.perform([event], stage: LiveStageSettings(speechEnabled: false, vtsEnabled: false), language: .english)
        XCTAssertTrue(voice.spoken.isEmpty)
    }

    func testPickedFilesAreReadThroughTheFileAccessItIsGiven() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-access-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder.appendingPathComponent("data"), protector: BackupTestProtector())
        let note = folder.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: note)
        let access = CountingFileAccess()
        let importer = AttachmentImporter(persistence: store, fileAccess: access)

        XCTAssertEqual(importer.addToMessage([note], existing: [], executor: .codex).attachments.count, 1)
        XCTAssertEqual(importer.pickMaterial([note]).files.count, 1)
        XCTAssertEqual(importer.importMaterial([note]).attachments.count, 1)
        _ = importer.importMemberImage(note, language: .english, decodes: { _ in true })
        XCTAssertEqual(access.opened, [note, note, note, note])
    }

    @MainActor
    func testABackupIsReadThroughTheFileAccessItIsGiven() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-access-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: BackupTestProtector())
        try store.save(SavedState())
        let backup = try store.backup()
        let access = CountingFileAccess()
        let restorer = StateRestorer(language: { .english }, fileAccess: access)
        guard case .restored = restorer.replace(from: .backup(backup), in: store, drafts: nil)
        else { return XCTFail("not restored") }
        XCTAssertEqual(access.opened, [backup])
    }
}

@MainActor
private final class FakeSpeech: SpeechPlaying {
    var spoken: [String] = []
    var stops = 0
    func stop() { stops += 1 }
    func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
               onMouth: @escaping (Double) async -> Void) async {
        spoken.append(text)
        await onMouth(0)
    }
}

private final class CountingFileAccess: ScopedFileAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var opened: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
    func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
        lock.lock(); urls.append(url); lock.unlock()
        return try body()
    }
}
