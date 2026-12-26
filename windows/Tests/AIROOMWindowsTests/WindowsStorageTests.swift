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

    func testRepairRetainsUnreadableBytesForTheirOriginalAccount() throws {
        let saved = SavedState()
        try store().save(saved)
        let first = try Data(contentsOf: spare)
        for file in [key, spare] {
            let original = Data("other account \(file.lastPathComponent)".utf8)
            try original.write(to: file)
            let identity = try WorkspaceRoot.readRegularFile(file).identity
            XCTAssertEqual(try store().load(), saved)
            let names = try fm.contentsOfDirectory(atPath: root.path)
                .filter { $0.hasPrefix(file.lastPathComponent + ".unreadable-") }
            XCTAssertEqual(names.count, 1)
            if let name = names.first {
                let retained = try WorkspaceRoot.readRegularFile(root.appendingPathComponent(name))
                XCTAssertEqual(retained.data, original)
                XCTAssertEqual(retained.identity, identity)
            }
            XCTAssertEqual(try Data(contentsOf: file), first)
        }
    }

    func testAPreviouslyMissingKeyThatAppearsIsNeverOverwritten() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for file in [spare, key] {
            let arrived = Data("arrived since inspection".utf8)
            try arrived.write(to: file)
            let identity = try WorkspaceRoot.readRegularFile(file).identity
            XCTAssertThrowsError(try DeviceKeyProtector.save(Data("replacement".utf8), to: file))
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).identity, identity)
            XCTAssertEqual(try Data(contentsOf: file), arrived)
        }
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".key-") })
    }

    func testRepairRefusesAChangedFileOrIdenticalBytesFromAnotherFile() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let before = Data("initial".utf8)
        try before.write(to: key)
        let old = try WorkspaceRoot.readRegularFile(key)
        let updated = Data("changed".utf8)
        try updated.write(to: key)
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(key).identity, old.identity)
        XCTAssertThrowsError(try DeviceKeyProtector.save(Data(), to: key, preserving: old))
        XCTAssertEqual(try Data(contentsOf: key), updated)
        try fm.moveItem(at: key, to: spare)
        try before.write(to: key)
        XCTAssertNotEqual(try WorkspaceRoot.readRegularFile(key).identity, old.identity)
        XCTAssertThrowsError(try DeviceKeyProtector.save(Data(), to: key, preserving: old))
        XCTAssertEqual(try Data(contentsOf: key), before)
        XCTAssertEqual(try Data(contentsOf: spare), updated)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).count, 2)
    }

    func testPreservationNameCollisionLeavesBothOriginalsAndNoTemporaryFile() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let before = Data("first".utf8)
        let other = Data("second".utf8)
        try before.write(to: key)
        try other.write(to: spare)
        let old = try WorkspaceRoot.readRegularFile(key)
        let container = try WorkspaceRoot(root)
        XCTAssertThrowsError(try container.publishNew(Data(), at: key.lastPathComponent,
                                                      preserving: (old.data, old.identity, spare.lastPathComponent)))
        XCTAssertEqual(try Data(contentsOf: key), before)
        XCTAssertEqual(try Data(contentsOf: spare), other)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).count, 2)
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
        for name in ["backups", "attachments", ".pending-project-x", ".material-x"] {
            try fm.removeItem(at: root)
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
            XCTAssertThrowsError(try DeviceKeyProtector(root: root), name)
        }
    }

    /// One of the two files came from another folder, on either side.
    func testAKeyFromAnotherFolderReplacesNothing() throws {
        let other = fm.temporaryDirectory.appendingPathComponent("airoom-storage-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: other) }
        _ = try DeviceKeyProtector(root: other)
        let foreign = try Data(contentsOf: other.appendingPathComponent(DeviceKeyProtector.fileName))
        let saved = SavedState()
        try store().save(saved)
        let own = try Data(contentsOf: key)
        for (replaced, kept) in [(key, spare), (spare, key)] {
            try foreign.write(to: replaced)
            XCTAssertEqual(try store().load(), saved)
            XCTAssertEqual(try Data(contentsOf: replaced), foreign)
            XCTAssertEqual(try Data(contentsOf: kept), own)
            try own.write(to: replaced)
        }
        // Without saved work there is nothing to tell them apart by.
        try foreign.write(to: key)
        try fm.removeItem(at: state)
        XCTAssertThrowsError(try DeviceKeyProtector(root: root)) { XCTAssertEqual($0 as? DeviceKeyError, .conflicting(self.key)) }
        XCTAssertEqual(try Data(contentsOf: spare), own)
    }

    func testAnUnrelatedKeyCannotRepairAnUnreadableCopy() throws {
        let other = fm.temporaryDirectory.appendingPathComponent("airoom-storage-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: other) }
        _ = try DeviceKeyProtector(root: other)
        let foreign = try Data(contentsOf: other.appendingPathComponent(DeviceKeyProtector.fileName))
        try store().save(SavedState())
        let locked = Data("unavailable for this account".utf8)
        for (unreadable, valid) in [(key, spare), (spare, key)] {
            try locked.write(to: unreadable)
            try foreign.write(to: valid)
            XCTAssertThrowsError(try DeviceKeyProtector(root: root)) {
                XCTAssertEqual($0 as? DeviceKeyError, .conflicting(self.key))
            }
            XCTAssertEqual(try Data(contentsOf: unreadable), locked)
            XCTAssertEqual(try Data(contentsOf: valid), foreign)
        }
    }

    func testUppercaseStateAndPendingWorkAlsoNeedTheirOriginalKeys() throws {
        for name in ["STATE.AESGCM", "Backups", "ATTACHMENTS", ".Pending-Project-X", ".MATERIAL-Y",
                     "device-key.dpapi.unreadable-A", "DEVICE-KEY.SPARE.DPAPI.UNREADABLE-B"] {
            let file = root.appendingPathComponent(name)
            if name == "STATE.AESGCM" {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                try Data("saved".utf8).write(to: file)
            } else {
                try fm.createDirectory(at: file, withIntermediateDirectories: true)
            }
            XCTAssertThrowsError(try DeviceKeyProtector(root: root), name) {
                XCTAssertEqual($0 as? DeviceKeyError, .missing(self.key))
            }
            XCTAssertFalse(fm.fileExists(atPath: key.path))
            XCTAssertFalse(fm.fileExists(atPath: spare.path))
            try fm.removeItem(at: root)
        }
    }

    /// Written by the Mac app's own export code, with made-up content.
    func testAnExportFromAMacOpens() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/mac-sample.airoomexport")
        let export = try PortableExportCodec.open(Data(contentsOf: file), password: "cafe\u{301} 樣本密碼 42", using: WindowsExportCryptography())
        XCTAssertEqual(export.state.settings.userName, "合成使用者")
        XCTAssertEqual(export.state.conversations.map(\.title), ["樣本話題"])
        XCTAssertEqual(Array(export.attachments.values), [Data("附件內容".utf8)])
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

    func testAPreparationLockCannotBeReusedForADifferentFolder() throws {
        let second = root.appendingPathComponent("second")
        let held = try DataFolderLock(root: root)
        XCTAssertTrue(try DataFolderLock.acquire(root: root, reusing: held) === held)
        let other = try DataFolderLock(root: second)
        try withExtendedLifetime(other) {
            XCTAssertThrowsError(try DataFolderLock.acquire(root: second, reusing: held)) {
                XCTAssertEqual($0 as? DataFolderError, .inUse)
            }
        }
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
