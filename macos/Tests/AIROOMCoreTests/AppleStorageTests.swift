#if os(macOS)
import XCTest
import CryptoKit
import AIROOMCore
import AIROOMAppleStorage

/// Temporary AES keys exercise the production cipher without reading or creating any login item.
final class AppleStorageTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("apple-storage-\(UUID())")
    private let password = "fixture-only"

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func testVersionOneDeviceFilesCanBeReadInBothDirections() throws {
        let key = SymmetricKey(size: .bits256)
        let protector = KeychainStateProtector(key: { key })
        let store = try LocalStateStore(root: root, protector: protector, exportCrypto: nil)
        let state = SavedState(rooms: [TeamRoom(title: "舊版")])
        let file = root.appendingPathComponent("state.aesgcm")
        let prefix = Data("AIROOM1\n".utf8)
        let legacy = try XCTUnwrap(AES.GCM.seal(JSONEncoder().encode(state), using: key).combined)
        try (prefix + legacy).write(to: file)
        XCTAssertEqual(try store.load(), state)

        var updated = state
        updated.settings.userName = "新版本"
        try store.save(updated)
        let bytes = try Data(contentsOf: file)
        XCTAssertTrue(bytes.starts(with: prefix))
        let box = try AES.GCM.SealedBox(combined: bytes.dropFirst(prefix.count))
        let decoded = try JSONDecoder().decode(SavedState.self, from: AES.GCM.open(box, using: key))
        XCTAssertEqual(decoded, updated)
        let locked = KeychainStateProtector(key: { throw StateProtectionError.keychain(-1) })
        let unavailable = try LocalStateStore(root: root, protector: locked, exportCrypto: nil)
        XCTAssertThrowsError(try unavailable.save(state))
        XCTAssertThrowsError(try unavailable.load())
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testWrongPasswordOrDamageLeavesBothFilesAndBackupsUnchanged() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector(), exportCrypto: AppleExportCryptography())
        let file = root.appendingPathComponent("test.airoomexport")
        let state = root.appendingPathComponent("state.aesgcm")
        try store.save(SavedState())
        try store.exportPortable(to: file, password: password, rounds: 10_000)
        let before = try Data(contentsOf: state)
        let good = try Data(contentsOf: file)
        var damaged = good
        damaged[damaged.count - 1] ^= 1
        for (data, attempt) in [(good, "wrong password"), (damaged, password)] {
            try data.write(to: file)
            XCTAssertThrowsError(try store.openPortable(file, password: attempt)) {
                XCTAssertEqual($0 as? PortableExportError, .wrongPasswordOrDamaged)
            }
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertEqual(try Data(contentsOf: state), before)
            XCTAssertTrue(store.backups().isEmpty)
        }
    }

    func testHeaderIsAuthenticatedEvenWithTheSameSaltAndRounds() throws {
        let cipher = AppleExportCryptography()
        let salt = try cipher.randomBytes(16)
        let payload = Data("synthetic".utf8)
        let header = Data("header".utf8)
        let box = try cipher.encrypt(payload, password: password, salt: salt, rounds: 10_000, header: header)
        XCTAssertEqual(try cipher.decrypt(box, password: password, salt: salt, rounds: 10_000, header: header), payload)
        XCTAssertThrowsError(try cipher.decrypt(box, password: password, salt: salt, rounds: 10_000, header: Data())) {
            XCTAssertEqual($0 as? PortableExportError, .wrongPasswordOrDamaged)
        }
    }
}
#endif
