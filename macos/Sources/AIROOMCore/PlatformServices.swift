import Foundation
import AIROOMCrypto
import AIROOMFiles

// Preserve the Core API for clients that supply a hash service or consume a stream.
public typealias SHA256Hashing = AIROOMCrypto.SHA256Hashing
public typealias SHA256Stream = AIROOMCrypto.SHA256Stream

/// Hosts can still inject their own policy for owner-selected files.
public typealias ScopedFileAccess = AIROOMFiles.ScopedFileAccess

/// Supplies 1-based page numbers, selectable text and rendered JPEGs in order.
package protocol PDFPageRendering: Sendable {
    func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                receive: (Int, String, Data) throws -> Void) throws
}

/// The implementations used when a caller does not pass its own.
enum PlatformDefaults {
    static let sha256: any SHA256Hashing = PlatformSHA256()

    static let fileAccess: any ScopedFileAccess = SystemFileAccess()
}

/// SHA-256 through the platform's `SHA256Hashing`.
public enum ContentHash {
    public static func sha256(_ data: Data) -> Data { PlatformDefaults.sha256.hash(data) }
    public static func sha256Hex(_ data: Data) -> String { hex(sha256(data)) }
    public static func sha256Stream() -> any SHA256Stream { PlatformDefaults.sha256.makeStream() }
    public static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
