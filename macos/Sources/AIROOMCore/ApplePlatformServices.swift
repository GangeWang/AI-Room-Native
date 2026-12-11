import Foundation
#if canImport(CryptoKit)
import CryptoKit

/// SHA-256 from CryptoKit.
struct CryptoKitSHA256: SHA256Hashing {
    func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    func makeStream() -> any SHA256Stream { Stream() }

    private final class Stream: SHA256Stream {
        private var hasher = SHA256()
        func update(_ data: Data) { hasher.update(data: data) }
        func finalize() -> Data { Data(hasher.finalize()) }
    }
}
#endif

#if canImport(Darwin)
/// Opens the security scope of a file the owner picked (sandbox, bookmarks) while `body` runs.
/// A URL without a scope is read as it is.
struct SecurityScopedFileAccess: ScopedFileAccess {
    func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try body()
    }
}
#endif
