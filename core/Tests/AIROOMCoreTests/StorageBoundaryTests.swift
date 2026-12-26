import XCTest
@testable import AIROOMCore

/// These cases also run in the standalone Core package with no Apple storage target.
final class StorageBoundaryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID())")
    private var stateFile: URL { root.appendingPathComponent("state.aesgcm") }
    private var legacy: URL { root.appendingPathComponent("state.json") }
    private let password = "fixture-only"
    private let fm = FileManager.default

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    }

    private struct Locked: StateProtector {
        func seal(_ plaintext: Data) throws -> Data { throw StateProtectionError.encryptionUnavailable }
        func open(_ ciphertext: Data) throws -> Data { throw StateProtectionError.encryptionUnavailable }
    }

    func testMissingDeviceProtectionFailsBeforeCreatingStore() throws {
        XCTAssertThrowsError(try LocalStateStore(root: root, protector: nil, exportCrypto: FixtureExportCrypto())) {
            guard case StateProtectionError.encryptionUnavailable = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(fm.fileExists(atPath: root.path))
    }

    func testFailedLegacyMigrationPreservesOnlyTheOriginalBytes() throws {
        let store = try LocalStateStore(root: root, protector: Locked(), exportCrypto: nil)
        let bytes = try JSONEncoder().encode(SavedState(rooms: [TeamRoom(title: "old")]))
        try bytes.write(to: legacy)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: legacy), bytes)
        XCTAssertFalse(fm.fileExists(atPath: stateFile.path))
    }

    func testABackupMadeBeforeTheFirstLoadHoldsTheUnencryptedState() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector(), exportCrypto: nil)
        var old = SavedState()
        old.settings.userName = "Fixture owner"
        try JSONEncoder().encode(old).write(to: legacy)
        let backup = try store.backup()
        XCTAssertEqual(try store.preview(backup).ownerName, "Fixture owner")
        XCTAssertEqual(try store.load().settings.userName, "Fixture owner")
        XCTAssertFalse(fm.fileExists(atPath: legacy.path), "moved into the encrypted file")
    }

    func testAStateFileOfAnotherFormatIsRefusedAndLeftAsItIs() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector(), exportCrypto: nil)
        try store.save(SavedState())
        var bytes = try Data(contentsOf: stateFile)
        XCTAssertEqual(bytes.prefix(8), Data("AIROOM1\n".utf8))
        bytes[6] = UInt8(ascii: "2")
        try bytes.write(to: stateFile)
        XCTAssertThrowsError(try store.load()) {
            guard case StateProtectionError.invalidCiphertext = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: stateFile), bytes)
    }

    func testUnavailableDeviceKeyCannotReplaceStateAttachmentOrBackup() throws {
        let good = try LocalStateStore(root: root, protector: BackupTestProtector(), exportCrypto: nil)
        let id = UUID()
        let file = root.appendingPathComponent("attachments/\(id.uuidString).aesgcm")
        try good.save(SavedState(rooms: [TeamRoom(title: "before")]))
        try good.storeAttachment(Data([1]), id: id)
        let backup = try good.backup()
        let files = [stateFile, file, backup]
        let original = try files.map { try Data(contentsOf: $0) }
        let locked = try LocalStateStore(root: root, protector: Locked(), exportCrypto: nil)
        XCTAssertThrowsError(try locked.save(SavedState()))
        XCTAssertThrowsError(try locked.storeAttachment(Data([2]), id: id))
        XCTAssertThrowsError(try locked.backup())
        XCTAssertThrowsError(try locked.load())
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, original)
        XCTAssertEqual(good.backups().map { $0.url.resolvingSymlinksInPath() }, [backup.resolvingSymlinksInPath()])
        XCTAssertFalse(fm.fileExists(atPath: legacy.path))
    }

    func testMissingExportServiceCannotReplaceFileOrTriggerMigration() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector(), exportCrypto: nil)
        let original = try JSONEncoder().encode(SavedState())
        try original.write(to: legacy)
        let file = root.appendingPathComponent("existing.airoomexport")
        let bytes = Data("original".utf8)
        try bytes.write(to: file)
        XCTAssertThrowsError(try store.exportPortable(to: file, password: password)) {
            XCTAssertEqual($0 as? PortableExportError, .cryptoUnavailable)
        }
        XCTAssertThrowsError(try store.openPortable(file, password: password)) {
            XCTAssertEqual($0 as? PortableExportError, .cryptoUnavailable)
        }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try Data(contentsOf: legacy), original)
        XCTAssertFalse(fm.fileExists(atPath: stateFile.path))
    }

    func testPreviousExportReaderRunsOnlyAfterOpeningAndCannotSkipTheVersionCheck() throws {
        let sample = PortableExport(state: SavedState(), attachments: [:])
        let sealed = try PortableExportCodec.seal(sample, password: password, using: FixtureExportCrypto())
        let previous = FixtureExportCrypto(earlier: { bytes in
            var decoded = try JSONDecoder().decode(PortableExport.self, from: bytes)
            decoded.state.settings.userName = "converted"
            return decoded
        })
        XCTAssertEqual(try PortableExportCodec.open(sealed, password: password, using: previous).state.settings.userName, "converted")
        XCTAssertEqual(try PortableExportCodec.open(sealed, password: password, using: FixtureExportCrypto()), sample)
        let newer = FixtureExportCrypto(earlier: { _ in
            var export = sample
            export.version = 2
            return export
        })
        XCTAssertThrowsError(try PortableExportCodec.open(sealed, password: password, using: newer)) {
            XCTAssertEqual($0 as? PortableExportError, .unsupportedVersion)
        }
        let damaged = FixtureExportCrypto(earlier: { _ in throw StateProtectionError.invalidCiphertext })
        XCTAssertThrowsError(try PortableExportCodec.open(sealed, password: password, using: damaged)) {
            XCTAssertEqual($0 as? PortableExportError, .wrongPasswordOrDamaged)
        }
        var invalid = sealed
        invalid[PortableExportCodec.headerLength] ^= 1
        let forbidden = FixtureExportCrypto(earlier: { _ in XCTFail("Opening the sealed bytes must succeed first"); return sample })
        XCTAssertThrowsError(try PortableExportCodec.open(invalid, password: password, using: forbidden))
    }

    func testInvalidSaltCannotPublishEvenWhenCipherWouldSucceed() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector(),
                                        exportCrypto: FixtureExportCrypto(saltLength: 15))
        let file = root.appendingPathComponent("existing.airoomexport")
        try Data([3]).write(to: file)
        XCTAssertThrowsError(try store.exportPortable(to: file, password: password)) {
            XCTAssertEqual($0 as? PortableExportError, .cryptoUnavailable)
        }
        XCTAssertEqual(try Data(contentsOf: file), Data([3]))
    }

    func testCoreOwnsFormatVersionAndBigEndianRounds() throws {
        let cipher = FixtureExportCrypto()
        var export = PortableExport(state: SavedState(), attachments: ["fixture": Data([0, 255])])
        let data = try PortableExportCodec.seal(export, password: password, rounds: 65_538, using: cipher)
        let header = Data("AIROOMX1\n".utf8) + Data(repeating: 42, count: 16) + Data([0, 1, 0, 2])
        XCTAssertTrue(data.starts(with: header))
        XCTAssertEqual(try PortableExportCodec.open(data, password: password, using: cipher), export)
        export.version = 2
        let future = try PortableExportCodec.seal(export, password: password, using: cipher)
        XCTAssertThrowsError(try PortableExportCodec.open(future, password: password, using: cipher)) {
            XCTAssertEqual($0 as? PortableExportError, .unsupportedVersion)
        }
    }

    func testStateAndAttachmentsRejectPlaintextOutsideLegacyImport() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector(), exportCrypto: nil)
        let id = UUID()
        try store.storeAttachment(Data([1]), id: id)
        let file = root.appendingPathComponent("attachments/\(id.uuidString).aesgcm")
        let bytes = try JSONEncoder().encode(SavedState())
        for url in [stateFile, file] { try bytes.write(to: url) }
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.loadAttachment(id: id))
        for url in [stateFile, file] { XCTAssertEqual(try Data(contentsOf: url), bytes) }
    }
}
