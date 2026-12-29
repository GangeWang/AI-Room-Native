#if os(Windows)
import Foundation
import WinSDK

/// The original path, not the shell's internal recycle-bin name. Only promise
/// that the item is still there if its identity was checked after the failure.
public struct WindowsRecycleFailure: Error, Equatable, Sendable {
    public enum Reason: Error, Equatable, Sendable {
        case pathTooLong, inUse, accessDenied, unsafeName, unavailable, unconfirmed
    }

    public let reason: Reason
    public let path: String

    public init(reason: Reason, path: String) {
        self.reason = reason
        self.path = path
    }
}

/// Recycling must remain reversible in Explorer, which does not use the same
/// path rules as our file APIs. Never shorten a name just to get past the shell.
struct WindowsRecycleCheck {
    let item: URL
    let identity: TransactionFiles.Entry
    private let files: TransactionFiles

    init(_ item: URL, files: TransactionFiles) throws {
        self.item = item
        self.files = files
        guard let entry = try? files.entry(at: item) else {
            throw WindowsRecycleFailure(reason: .unconfirmed, path: PathRules.windows.native(item.path))
        }
        identity = entry
        do {
            guard entry.kind != .other, let (root, names) = PathRules.windows.rooted(item.path),
                  !names.isEmpty else { throw Reason.unsafeName }
            var path = root
            for name in names {
                path = PathRules.windows.join(path, name)
                guard WindowsLandingPath.canRecycle(name, at: path) else { throw Reason.unsafeName }
            }
            try WindowsTree.checkForRecycle(item)
        } catch { throw failure(error) }
    }

    typealias Reason = WindowsRecycleFailure.Reason

    func move(using recycle: () throws -> URL) throws -> URL {
        do {
            guard try files.entry(at: item) == identity else { throw Reason.unconfirmed }
            let destination = try recycle()
            guard try files.entry(at: item) == nil, try files.entry(at: destination) == identity else {
                throw Reason.unconfirmed
            }
            return destination
        } catch { throw failure(error) }
    }

    private func failure(_ error: any Error) -> WindowsRecycleFailure {
        var reason = Self.reason(error)
        if reason == .unavailable, files.hasSharingConflict(at: item, matching: identity) { reason = .inUse }
        let same = (try? files.entry(at: item)) == identity
        return WindowsRecycleFailure(reason: same ? reason : .unconfirmed, path: PathRules.windows.native(item.path))
    }

    fileprivate static func reason(_ error: any Error) -> Reason {
        if let reason = error as? Reason { return reason }
        let error = error as NSError
        var code = DWORD(truncatingIfNeeded: error.code)
        if error.domain == "HRESULT", code >> 16 == 0x8007 { code &= 0xffff }
        else if error.domain != "Win32" { return .unavailable }
        switch code {
        case DWORD(ERROR_SHARING_VIOLATION), DWORD(ERROR_LOCK_VIOLATION): return .inUse
        case DWORD(ERROR_ACCESS_DENIED): return .accessDenied
        case DWORD(ERROR_FILENAME_EXCED_RANGE): return .pathTooLong
        default: return .unavailable
        }
    }
}

extension TransactionFiles {
    /// A fully sharing directory handle can block a parent move while the
    /// shell reports only cancellation. Never diagnose an unknown replacement.
    public func hasSharingConflict(at item: URL, matching original: Entry) -> Bool {
        guard original.kind == .directory, (try? entry(at: item)) == original else { return false }
        do { try WindowsTree.checkForRecycle(item, checkingReaders: true) }
        catch {
            return WindowsRecycleCheck.reason(error) == .inUse && (try? entry(at: item)) == original
        }
        return false
    }
}

#endif
