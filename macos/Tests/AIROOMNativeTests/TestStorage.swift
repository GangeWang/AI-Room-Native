import Foundation
import AIROOMCore
import AIROOMAppleStorage

/// Keep the production password cipher when a UI test supplies a temporary device key.
extension LocalStateStore {
    convenience init(root: URL, protector: any StateProtector) throws {
        try self.init(root: root, protector: protector, exportCrypto: AppleExportCryptography())
    }
}
