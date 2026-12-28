import Foundation
#if os(Windows)
import CWindowsTrash
import WinSDK
#endif

/// The Trash on a Mac and the Recycle Bin on Windows. Other hosts must supply a
/// reversible move. Never fall back to deleting the item when no trash is
/// available: `featureUnsupported` leaves it where it is.
public struct SystemTrash {
    private let manager: FileManager

    public init(manager: FileManager = .default) { self.manager = manager }

    @discardableResult
    public func move(_ item: URL) throws -> URL {
        #if os(macOS)
        _ = try filePath(item)
        var destination: NSURL?
        try manager.trashItem(at: item, resultingItemURL: &destination)
        return destination.map { $0 as URL } ?? manager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        #elseif os(Windows)
        let check = try prepare(item)
        return try check.move { try move(item, recycle: true) }
        #else
        _ = try filePath(item)
        throw CocoaError(.featureUnsupported)
        #endif
    }

    #if os(Windows)
    /// For a group such as a worktree and its Git data. Check every root
    /// before moving the first one. A later move still checks its own item.
    public func checkForRecycle(_ item: URL) throws {
        _ = try prepare(item)
    }

    private func prepare(_ item: URL) throws -> WindowsRecycleCheck {
        _ = try filePath(item)
        return try WindowsRecycleCheck(item, files: TransactionFiles(manager: manager))
    }

    func move(_ item: URL, recycle: Bool) throws -> URL {
        _ = try filePath(item)
        let path = PathRules.windows.native(item.path)
        var destination = [WCHAR](repeating: 0, count: 32_768)
        let code = path.withCString(encodedAs: UTF16.self) {
            airoom_move_to_recycle_bin($0, recycle ? 1 : 0, &destination, destination.count)
        }
        let aborted = Int32(bitPattern: 0x8000_4004), cancelled = Int32(bitPattern: 0x8007_04C7)
        if code == aborted || code == cancelled { throw CocoaError(.featureUnsupported) }
        guard code == 0 else { throw NSError(domain: "HRESULT", code: Int(code)) }
        return URL(fileURLWithPath: String(decodingCString: destination, as: UTF16.self))
    }
    #endif
}
