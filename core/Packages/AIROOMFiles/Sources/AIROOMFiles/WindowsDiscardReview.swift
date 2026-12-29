#if os(Windows)
import Foundation
import WinSDK

/// One refused desk copy, including files omitted from a workspace comparison.
/// No handle is kept open while the owner decides. On confirmation the entire
/// inventory must still match before we can move the copy out of service.
public struct WindowsDiscardReview {
    private typealias Name = [WCHAR]
    private struct Item: Equatable {
        let identity: WindowsFileID
        let size: UInt64
        let links: DWORD
        let revision: WindowsRemoval.Revision
        let directory: Bool

        init(_ handle: HANDLE) throws {
            identity = try WindowsFileID(handle: handle)
            revision = try WindowsRemoval.Revision(handle)
            let flags = revision.attributes
            // The handle was opened with OPEN_REPARSE_POINT. Never enumerate
            // a junction or symlink, even if its directory bit is set.
            if flags & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
                var tag = FILE_ATTRIBUTE_TAG_INFO()
                guard GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &tag, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size)),
                      tag.ReparseTag == 0xA000_0003 || tag.ReparseTag == 0xA000_000C
                else { throw CocoaError(.fileWriteNoPermission) }
                directory = false
            } else {
                directory = flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            }
            var info = BY_HANDLE_FILE_INFORMATION()
            guard flags & DWORD(FILE_ATTRIBUTE_DEVICE) == 0, GetFileInformationByHandle(handle, &info),
                  info.nNumberOfLinks > 0
            else { throw CocoaError(.fileWriteNoPermission) }
            links = info.nNumberOfLinks
            size = UInt64(info.nFileSizeHigh) << 32 | UInt64(info.nFileSizeLow)
        }

        /// Unlinking an earlier name for this very file changes its link
        /// count and NTFS change time. No other difference is expected.
        func matches(_ approved: Item, alreadyRemoved: DWORD) -> Bool {
            guard alreadyRemoved > 0 else { return self == approved }
            return !directory && !approved.directory && identity == approved.identity
                && approved.links > alreadyRemoved && links == approved.links - alreadyRemoved
                && size == approved.size && revision.created == approved.revision.created
                && revision.modified == approved.revision.modified && revision.attributes == approved.revision.attributes
        }
    }

    public struct Incomplete: Error {
        public let path: String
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
        try discard(folder, settingAsideAt: destination, unlink: WindowsRemoval.unlinkCopy)
    }

    func discard(_ folder: URL, settingAsideAt destination: URL, unlink: (HANDLE) throws -> Void) throws -> Bool {
        guard let path = try WindowsLandingPath.extended(folder), source.elementsEqual(path.utf16),
              let moved = try WindowsLandingPath.extended(destination) else { return false }
        return try Self.inspect(source) { handle, current in
            guard current == inventory else { return false }
            try WindowsRemoval.move(handle, to: destination)
            // The name has changed. Never sweep a directory by its path:
            // remove only entries we recognize, using their own handles.
            do {
                var removed: [WindowsFileID: DWORD] = [:]
                try removeChildren(of: Name(moved.utf16), relative: [], removed: &removed, unlink: unlink)
                try unlink(handle)
            } catch {
                throw Incomplete(path: PathRules.windows.native(destination.path))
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

    private func removeChildren(of directory: Name, relative: Name, removed: inout [WindowsFileID: DWORD],
                                unlink: (HANDLE) throws -> Void) throws {
        for name in try WindowsTree.names(in: directory) {
            let child = directory + [92] + name
            let key = relative + [92] + name
            try Self.open(child) { handle, item in
                guard let approved = inventory[key], item.matches(approved, alreadyRemoved: removed[item.identity] ?? 0)
                else { throw CocoaError(.fileWriteFileExists) }
                if item.directory { try removeChildren(of: child, relative: key, removed: &removed, unlink: unlink) }
                try unlink(handle)
                if item.links > 1 { removed[item.identity, default: 0] += 1 }
            }
        }
    }
}
#endif
