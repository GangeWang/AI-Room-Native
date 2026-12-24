import Foundation

/// Give the operation access to a file picked by the owner for its duration.
public protocol ScopedFileAccess: Sendable {
    func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T
}

public struct SystemFileAccess: ScopedFileAccess {
    private struct Scope: Sendable {
        let start: @Sendable (URL) -> Bool
        let stop: @Sendable (URL) -> Void
    }
    private let scope: Scope?

    public init() {
        #if os(macOS)
        scope = Scope(start: { $0.startAccessingSecurityScopedResource() },
                      stop: { $0.stopAccessingSecurityScopedResource() })
        #else
        // Ordinary filesystem paths use the process's existing permissions.
        // The read itself determines access, including permission failures.
        scope = nil
        #endif
    }

    init(start: @escaping @Sendable (URL) -> Bool, stop: @escaping @Sendable (URL) -> Void) {
        scope = Scope(start: start, stop: stop)
    }

    public func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
        // A normal URL can return false even when the caller may read it.
        guard let scope, scope.start(url) else { return try body() }
        defer { scope.stop(url) }
        return try body()
    }
}
