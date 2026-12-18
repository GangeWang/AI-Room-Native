import Foundation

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
