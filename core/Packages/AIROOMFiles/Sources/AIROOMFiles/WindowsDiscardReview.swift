#if os(Windows)
import Foundation
import WinSDK

/// One refused desk copy, including files omitted from a workspace comparison.
/// No handle is kept open while the owner decides. On confirmation the entire
/// inventory must still match before we can move the copy out of service.
public struct WindowsDiscardReview {
    private typealias Name = [WCHAR]
    private struct Item: Equatable {
        let volume, low, high, size: UInt64
        let revision: WindowsRemoval.Revision
        let directory: Bool

        init(_ handle: HANDLE) throws {
            let id = try WindowsFileID(handle: handle)
            volume = id.volume
            low = id.low
            high = id.high
            revision = try WindowsRemoval.Revision(handle)
            let flags = revision.attributes
            directory = flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            var info = BY_HANDLE_FILE_INFORMATION()
            // Don't follow links, change permissions, or modify a shared file.
            guard flags & DWORD(FILE_ATTRIBUTE_DEVICE | FILE_ATTRIBUTE_REPARSE_POINT) == 0,
                  GetFileInformationByHandle(handle, &info),
                  directory || (info.nNumberOfLinks == 1 && flags & DWORD(FILE_ATTRIBUTE_READONLY) == 0)
            else { throw CocoaError(.fileWriteNoPermission) }
            size = UInt64(info.nFileSizeHigh) << 32 | UInt64(info.nFileSizeLow)
        }
    }

    public let refusal: WindowsRecycleFailure
    private let source: Name
    private let inventory: [Name: Item]

    public init?(_ folder: URL, after refusal: WindowsRecycleFailure) {
        guard [.pathTooLong, .unsafeName, .unavailable].contains(refusal.reason),
              refusal.path.utf16.elementsEqual(PathRules.windows.native(folder.path).utf16),
              let path = try? WindowsLandingPath.extended(folder) else { return nil }
        let name = Name(path.utf16)
        guard let observed = try? Self.inspect(name, action: { _, items in items }) else { return nil }
        self.refusal = refusal
        source = name
        inventory = observed
    }

    /// Only the root handle we just compared can be renamed. A partial delete
    /// must never leave a valid-looking task copy that could be written back.
    public func discard(_ folder: URL, settingAsideAt destination: URL) throws -> Bool {
        guard let path = try WindowsLandingPath.extended(folder), source.elementsEqual(path.utf16),
              let moved = try WindowsLandingPath.extended(destination) else { return false }
        return try Self.inspect(source) { handle, current in
            guard current == inventory else { return false }
            try WindowsRemoval.move(handle, to: destination)
            // The name has changed. Never sweep a directory by its path:
            // remove only entries we recognize, using their own handles.
            do {
                try removeChildren(of: Name(moved.utf16), relative: [])
                try WindowsRemoval.remove(handle)
            } catch {
                throw WorkspaceFileError.unsafeFile(destination.path)
            }
            return true
        }
    }

    private static func open<T>(_ path: Name, action: (HANDLE, Item) throws -> T) throws -> T {
        func acquire(sharing: DWORD) throws -> HANDLE {
            let handle = (path + [0]).withUnsafeBufferPointer {
                CreateFileW($0.baseAddress!, DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE),
                            sharing, nil, DWORD(OPEN_EXISTING),
                            DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            return handle
        }
        // A directory watcher can share delete and still prevent moving the
        // parent. Check for active readers too, then allow directory listing.
        let exclusive = try acquire(sharing: 0)
        let entry: Item
        do {
            defer { CloseHandle(exclusive) }
            entry = try Item(exclusive)
            if !entry.directory { return try action(exclusive, entry) }
        }
        let handle = try acquire(sharing: DWORD(FILE_SHARE_READ))
        defer { CloseHandle(handle) }
        guard try Item(handle) == entry else { throw CocoaError(.fileWriteFileExists) }
        return try action(handle, entry)
    }

    private static func inspect<T>(_ root: Name, action: (HANDLE, [Name: Item]) throws -> T) throws -> T {
        var items: [Name: Item] = [:]
        func record(_ directory: Name, _ relative: Name) throws {
            for name in try WindowsTree.names(in: directory) {
                let child = directory + [92] + name
                let key = relative + [92] + name
                try open(child) { _, item in
                    items[key] = item
                    if item.directory { try record(child, key) }
                }
            }
        }
        return try open(root) { handle, item in
            guard item.directory else { throw CocoaError(.fileWriteInvalidFileName) }
            items[[]] = item
            try record(root, [])
            return try action(handle, items)
        }
    }

    private func removeChildren(of directory: Name, relative: Name) throws {
        for name in try WindowsTree.names(in: directory) {
            let child = directory + [92] + name
            let key = relative + [92] + name
            try Self.open(child) { handle, item in
                guard inventory[key] == item else { throw CocoaError(.fileWriteFileExists) }
                if item.directory { try removeChildren(of: child, relative: key) }
                try WindowsRemoval.remove(handle)
            }
        }
    }
}
#endif
