import Foundation
import AIROOMCore

/// Production composition stays in the Mac target. Core-only clients choose their own services.
extension LocalStateStore {
    public convenience init(root: URL? = nil, protector: (any StateProtector)? = nil) throws {
        try self.init(root: root, protector: protector ?? KeychainStateProtector(), exportCrypto: AppleExportCryptography())
    }
}

extension PortableExportCodec {
    public static func seal(_ export: PortableExport, password: String, rounds: UInt32 = defaultRounds) throws -> Data {
        try seal(export, password: password, rounds: rounds, using: AppleExportCryptography())
    }

    public static func open(_ data: Data, password: String) throws -> PortableExport {
        try open(data, password: password, using: AppleExportCryptography())
    }
}
