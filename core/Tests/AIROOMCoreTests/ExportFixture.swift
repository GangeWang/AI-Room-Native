import Foundation
import AIROOMCore
#if canImport(AIROOMAppleStorage)
import AIROOMAppleStorage
let fixtureExportCrypto: any PortableExportCryptography = AppleExportCryptography()
#elseif canImport(AIROOMWindowsStorage)
import AIROOMWindowsStorage
let fixtureExportCrypto: any PortableExportCryptography = WindowsExportCryptography()

/// `AIROOMAppleStorage` adds the same two for the Mac.
extension PortableExportCodec {
    static func seal(_ export: PortableExport, password: String, rounds: UInt32 = defaultRounds) throws -> Data {
        try seal(export, password: password, rounds: rounds, using: fixtureExportCrypto)
    }
    static func open(_ data: Data, password: String) throws -> PortableExport {
        try open(data, password: password, using: fixtureExportCrypto)
    }
}
#else
let fixtureExportCrypto: any PortableExportCryptography = FixtureExportCrypto()
#endif

/// For Core-only workflow tests. The Mac and Windows tests use real password encryption.
struct FixtureExportCrypto: PortableExportCryptography, EarlierPortableExportReading {
    var saltLength = 16
    var earlier: (@Sendable (Data) throws -> PortableExport?)?
    func earlierExport(from authenticatedJSON: Data) throws -> PortableExport? { try earlier?(authenticatedJSON) }

    func randomBytes(_ count: Int) throws -> Data { Data(repeating: 42, count: saltLength) }

    func encrypt(_ plaintext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data {
        try BackupTestProtector().seal(plaintext)
    }

    func decrypt(_ ciphertext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data {
        try BackupTestProtector().open(ciphertext)
    }
}

/// Existing tests inject a device key and use the test host's export service.
extension LocalStateStore {
    convenience init(root: URL, protector: any StateProtector) throws {
        try self.init(root: root, protector: protector, exportCrypto: fixtureExportCrypto)
    }
}

/// Only use for roots where a material transaction or recovery took the lock.
/// NTFS retains a stable lock file for waiting writers. Require that exact
/// extra entry rather than filtering files from the actual directory listing.
func expectedAfterMaterialLock(_ entries: [String]) -> [String] {
    #if os(Windows)
    return (entries + [".airoom-material.lock"]).sorted()
    #else
    return entries
    #endif
}
