import Foundation
#if os(macOS)
import CryptoKit
#else
import Crypto
#endif

/// SHA-256, for fingerprints, file digests and keys.
public protocol SHA256Hashing: Sendable {
    func hash(_ data: Data) -> Data
    /// For data read in pieces, such as a large file.
    func makeStream() -> any SHA256Stream
}

public protocol SHA256Stream: AnyObject {
    func update(_ data: Data)
    func finalize() -> Data
}

/// SHA-256 for both complete files and incremental reads.
public struct PlatformSHA256: SHA256Hashing {
    public init() {}

    public func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    public func makeStream() -> any SHA256Stream { Stream() }

    private final class Stream: SHA256Stream {
        private var hasher = SHA256()
        func update(_ data: Data) { hasher.update(data: data) }
        func finalize() -> Data { Data(hasher.finalize()) }
    }
}
