import Foundation
import AIROOMCore
#if canImport(AIROOMAppleStorage)
import AIROOMAppleStorage
let fixtureExportCrypto: any PortableExportCryptography = AppleExportCryptography()
#else
let fixtureExportCrypto: any PortableExportCryptography = FixtureExportCrypto()
#endif

/// For Core-only workflow tests. The Mac tests above use real password encryption.
struct FixtureExportCrypto: PortableExportCryptography {
    var saltLength = 16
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
