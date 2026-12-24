import AIROOMCore
@testable import AIROOMFiles
@testable import AIROOMWindowsStorage
import Foundation
import WinSDK
import XCTest

final class WindowsStorageTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var state: URL { root.appendingPathComponent("state.aesgcm") }
    private var key: URL { root.appendingPathComponent(DeviceKeyProtector.fileName) }
    private var spare: URL { root.appendingPathComponent(DeviceKeyProtector.spareName) }

    override func setUpWithError() throws { root = fm.temporaryDirectory.appendingPathComponent("airoom-storage-\(UUID())", isDirectory: true) }
    override func tearDownWithError() throws { if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) } }

    private func store() throws -> LocalStateStore {
        try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: WindowsExportCryptography())
    }

    func testSavedWorkOpensAgainAndIsNotReadableOnTheDisk() throws {
        var saved = SavedState()
        saved.settings.userName = "合成使用者"
        try store().save(saved)
        XCTAssertEqual(try store().load(), saved)
        let bytes = try Data(contentsOf: state)
        XCTAssertNil(bytes.range(of: Data("合成使用者".utf8)))
        XCTAssertNil(bytes.range(of: Data("userName".utf8)))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".key-") }, [])
        var damaged = bytes
        damaged[damaged.count - 1] ^= 1
        try damaged.write(to: state)
        XCTAssertThrowsError(try store().load())
    }

    /// Either of the two files is enough, and the other one comes back.
    func testOneLostOrDamagedKeyFileCostsNothing() throws {
        let saved = SavedState()
        try store().save(saved)
        let wrapped = try Data(contentsOf: key)
        XCTAssertEqual(try Data(contentsOf: spare), wrapped)
        for (file, content) in [(key, nil), (spare, nil), (key, Data()), (spare, Data("damaged".utf8)), (key, Data(count: wrapped.count))] as [(URL, Data?)] {
            if let content { try content.write(to: file) } else { try fm.removeItem(at: file) }
            XCTAssertEqual(try store().load(), saved)
            XCTAssertEqual(try Data(contentsOf: key), wrapped)
            XCTAssertEqual(try Data(contentsOf: spare), wrapped)
        }
    }

    /// A new key would make the saved work unreadable for good.
    func testNoNewKeyIsMadeWhileSavedWorkNeedsTheOldOne() throws {
        try store().save(SavedState())
        let bytes = try Data(contentsOf: state)
        for file in [key, spare] { try Data("damaged".utf8).write(to: file) }
        XCTAssertThrowsError(try DeviceKeyProtector(root: root)) {
            guard case DeviceKeyError.locked = $0 else { return XCTFail("\($0)") }
        }
        for file in [key, spare] { try fm.removeItem(at: file) }
        XCTAssertThrowsError(try DeviceKeyProtector(root: root)) { XCTAssertEqual($0 as? DeviceKeyError, .missing(self.key)) }
        XCTAssertFalse(fm.fileExists(atPath: key.path))
        XCTAssertEqual(try Data(contentsOf: state), bytes)
        // Attachments and backups are sealed with it as well.
        for name in ["backups", "attachments"] {
            try fm.removeItem(at: root)
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
            XCTAssertThrowsError(try DeviceKeyProtector(root: root), name)
        }
    }

    func testEveryFolderHasItsOwnKey() throws {
        let sealed = try DeviceKeyProtector(root: root).seal(Data("a".utf8))
        let other = root.appendingPathComponent("other", isDirectory: true)
        XCTAssertThrowsError(try DeviceKeyProtector(root: other).open(sealed))
    }

    /// Made with .NET's own functions, password in composed form. The Mac's differ only in who computes it.
    func testAnExportMadeElsewhereOpens() throws {
        let cipher = WindowsExportCryptography(), salt = Data((1...16).map { UInt8($0) }), header = Data("AIROOMX1\n".utf8)
        let box = try XCTUnwrap(Data(base64Encoded: "ZWZnaGlqa2xtbm9w76ev/Nev/AFKmsGDrKns6gF0pCoOCi02KElEhZASEO+xQLt8EU+MNQ=="))
        func open(_ password: String, rounds: UInt32 = 10_000, header: Data) throws -> String {
            String(decoding: try cipher.decrypt(box, password: password, salt: salt, rounds: rounds, header: header), as: UTF8.self)
        }
        for password in ["caf\u{E9} 密碼 42", "cafe\u{301} 密碼 42"] { XCTAssertEqual(try open(password, header: header), "由 .NET 寫出的內容") }
        XCTAssertThrowsError(try open("cafe 密碼 42", header: header))
        XCTAssertThrowsError(try open("caf\u{E9} 密碼 42", rounds: 10_001, header: header))
        XCTAssertThrowsError(try open("caf\u{E9} 密碼 42", header: Data())) { XCTAssertEqual($0 as? PortableExportError, .wrongPasswordOrDamaged) }
        XCTAssertNotEqual(try cipher.randomBytes(16), try cipher.randomBytes(16))
    }

    func testOnlyOneProgramUsesAFolder() throws {
        var lock: DataFolderLock? = try DataFolderLock(root: root)
        XCTAssertThrowsError(try DataFolderLock(root: root)) { XCTAssertEqual($0 as? DataFolderError, .inUse) }
        let other = root.appendingPathComponent("other")
        XCTAssertNoThrow(try DataFolderLock(root: other))
        XCTAssertNoThrow(try store().save(SavedState()), "The lock does not stand in its own program's way.")
        withExtendedLifetime(lock) {}
        lock = nil
        XCTAssertNoThrow(try DataFolderLock(root: root))
    }
}
