#if os(Windows)
import Foundation
import WinSDK

/// Handle operations for the private workspace bin. The Core decides which
/// copies are eligible and which receipt authorizes each operation.
public enum WindowsRecycleFiles {
    public enum Failure: Error, Equatable {
        case unsafe, missing, occupied, busy, denied, incomplete, unavailable
    }

    /// A file number alone can be reused. Keep the volume, the full Windows
    /// file ID and the creation time across an in-volume rename.
    public struct Stamp: Codable, Equatable, Sendable {
        private let volume, low, high: UInt64
        private let created: Int64
        public let directory: Bool

        fileprivate init(_ handle: HANDLE, attributes: DWORD) throws {
            let id = try WindowsFileID(handle: handle)
            volume = id.volume
            low = id.low
            high = id.high
            created = try WindowsRemoval.Revision(handle).created
            directory = attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            guard created != 0 else { throw Failure.unsafe }
        }

        public func matches(_ entry: TransactionFiles.Entry) -> Bool {
            entry.kind == (directory ? .directory : .regular) && entry.volume == volume
                && entry.number == low && entry.upperNumber == high
        }
    }

    public static func failure(_ error: any Error) -> Failure {
        if let issue = error as? Failure { return issue }
        if error is WorkspaceFileError || error is DecodingError { return .unsafe }
        let value = error as NSError
        guard value.domain == "Win32" else { return .unavailable }
        switch DWORD(truncatingIfNeeded: value.code) {
        case DWORD(ERROR_SHARING_VIOLATION), DWORD(ERROR_LOCK_VIOLATION): return .busy
        case DWORD(ERROR_ACCESS_DENIED): return .denied
        case DWORD(ERROR_ALREADY_EXISTS), DWORD(ERROR_FILE_EXISTS): return .occupied
        case DWORD(ERROR_PATH_NOT_FOUND), DWORD(ERROR_FILE_NOT_FOUND): return .missing
        default: return .unavailable
        }
    }

    private typealias Name = [WCHAR]

    private static func name(_ file: URL) throws -> Name {
        guard let path = try WindowsLandingPath.extended(file) else { throw Failure.unsafe }
        return Array(path.utf16)
    }

    private final class Pin {
        enum LinkUse { case refuse, rootJunction, unlinkLeaf }
        let handle: HANDLE
        let stamp: Stamp
        let reparse: Bool
        let info: BY_HANDLE_FILE_INFORMATION

        init(_ path: Name, access: DWORD, share: DWORD, linkUse: LinkUse = .refuse) throws {
            let raw = (path + [0]).withUnsafeBufferPointer {
                CreateFileW($0.baseAddress!, access, share, nil, DWORD(OPEN_EXISTING),
                            DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_OPEN_NO_RECALL), nil)
            }
            guard let raw, raw != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            do {
                var details = BY_HANDLE_FILE_INFORMATION()
                guard GetFileInformationByHandle(raw, &details) else { throw WindowsFileCalls.failure() }
                let flags = details.dwFileAttributes
                guard GetFileType(raw) == FILE_TYPE_DISK, flags & DWORD(FILE_ATTRIBUTE_DEVICE) == 0 else { throw Failure.unsafe }
                let link = flags & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
                if link {
                    var tag = FILE_ATTRIBUTE_TAG_INFO()
                    guard linkUse != .refuse,
                          GetFileInformationByHandleEx(raw, FileAttributeTagInfo, &tag, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size)),
                          tag.ReparseTag == 0xA000_0003 || (linkUse == .unlinkLeaf && tag.ReparseTag == 0xA000_000C)
                    else { throw Failure.unsafe }
                }
                stamp = try Stamp(raw, attributes: flags)
                reparse = link
                info = details
                handle = raw
            } catch {
                CloseHandle(raw)
                throw error
            }
        }

        deinit { CloseHandle(handle) }
    }

    /// OPEN_REPARSE_POINT only guards the last component of CreateFile.
    /// Open every ancestor in order without sharing delete, keeping all of
    /// them alive until the operation on the child has completed.
    public static func withDirectory<T>(_ folder: URL, _ action: (Stamp) throws -> T) throws -> T {
        try pinned(folder, rootJunctions: false) { pins in try action(pins[pins.count - 1].stamp) }
    }

    private static func pinned<T>(_ folder: URL, rootJunctions: Bool, _ action: ([Pin]) throws -> T) throws -> T {
        let rules = PathRules.windows
        guard folder.isFileURL, !folder.absoluteURL.path(percentEncoded: true).contains("%00"),
              let (drive, parts) = rules.rooted(folder.path), !drive.hasPrefix("//"),
              (rootJunctions || !parts.isEmpty), parts.allSatisfy(rules.isPlainName) else { throw Failure.unsafe }
        var pins: [Pin] = []
        func lock(_ path: String) throws {
            let access = DWORD(FILE_LIST_DIRECTORY) | DWORD(FILE_READ_ATTRIBUTES)
            let pin = try Pin(Name(path.utf16), access: access, share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                              linkUse: rootJunctions ? .rootJunction : .refuse)
            guard pin.stamp.directory else { throw Failure.unsafe }
            pins.append(pin)
            if pin.reparse {
                // Prevent changing the mount point in place as well as renaming it.
                let frozen = try Pin(Name(path.utf16), access: access, share: DWORD(FILE_SHARE_READ), linkUse: .rootJunction)
                guard frozen.reparse, frozen.stamp == pin.stamp else { throw Failure.unsafe }
                pins.append(frozen)
            }
        }
        var path = "\\\\?\\" + rules.native(drive)
        try lock(path)
        for part in parts {
            path += part
            try lock(path)
            path += "\\"
        }
        return try withExtendedLifetime(pins) { try action(pins) }
    }

    /// A selected data root or an external project's ancestor may be a local
    /// junction. Resolve *only* that prefix. Hold both the spelling selected
    /// by the user and the physical target through the operation.
    public static func withResolvedRoot<T>(_ root: URL, _ action: (URL) throws -> T) throws -> T {
        try pinned(root, rootJunctions: true) { pins in
            guard pins.contains(where: \.reparse) else { return try action(root) }
            guard let path = WindowsLandingPath.of(root.path), !path.hasPrefix("//") else { throw Failure.unsafe }
            let actual = URL(fileURLWithPath: path, isDirectory: true)
            return try withDirectory(actual) { current in
                guard let last = pins.last, last.reparse || last.stamp == current,
                      WindowsLandingPath.of(root.path)?.utf16.elementsEqual(path.utf16) == true else { throw Failure.unsafe }
                return try action(actual)
            }
        }
    }

    private static func relativeNames(_ folder: URL, under root: URL) throws -> [String] {
        let rules = PathRules.windows
        guard folder.isFileURL, !folder.absoluteURL.path(percentEncoded: true).contains("%00") else { throw Failure.unsafe }
        let path = folder.path.replacingOccurrences(of: "\\", with: "/")
        let prefix = root.path.replacingOccurrences(of: "\\", with: "/")
        if path.utf16.elementsEqual(prefix.utf16) { return [] }
        guard let tail = rules.relative(path, to: prefix) else { throw Failure.unsafe }
        let parts = rules.names(in: tail)
        guard !parts.isEmpty, parts.allSatisfy(rules.isPlainName) else { throw Failure.unsafe }
        return parts
    }

    /// The app owns the remainder, including .airoom-wip, the bin, the slot
    /// and all receipt parents. Never canonicalize a link in that remainder.
    public static func withDirectory<T>(_ folder: URL, under root: URL, _ action: (Stamp) throws -> T) throws -> T {
        let parts = try relativeNames(folder, under: root)
        return try withResolvedRoot(root) { actual in
            let directory = parts.reduce(actual) { $0.appendingPathComponent($1, isDirectory: true) }
            return try withDirectory(directory, action)
        }
    }

    /// The existing private writer requires a physical route and checks its
    /// owner-only ACL itself. Keep the original spelling in the resulting URL.
    public static func writeReceipt(_ data: Data, named name: String, in folder: URL, under root: URL,
                                    request: Foundation.UUID) throws -> URL {
        let parts = try relativeNames(folder, under: root)
        guard !parts.isEmpty else { throw Failure.unsafe }
        return try withResolvedRoot(root) { actual in
            let directory = parts.reduce(actual) { $0.appendingPathComponent($1, isDirectory: true) }
            let writer = WindowsPrivateFiles(retaining: directory)
            _ = try writer.write(data, named: name, in: directory, request: request)
            return folder.appendingPathComponent(request.uuidString, isDirectory: true).appendingPathComponent(name, isDirectory: false)
        }
    }

    /// All operations on a child are performed inside its pinned parent.
    public static func identity(of file: URL) throws -> Stamp {
        let path = try name(file)
        let pin = try Pin(path, access: DWORD(FILE_READ_ATTRIBUTES), share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE))
        guard pin.stamp.directory || pin.info.nNumberOfLinks == 1 else { throw Failure.unsafe }
        var found = WIN32_FIND_DATAW()
        let search = (path + [0]).withUnsafeBufferPointer { FindFirstFileW($0.baseAddress!, &found) }
        guard let search, search != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        defer { FindClose(search) }
        let exact = withUnsafeBytes(of: found.cFileName) { bytes in
            file.lastPathComponent.utf16.elementsEqual(bytes.bindMemory(to: WCHAR.self).prefix { $0 != 0 })
        }
        guard exact else { throw Failure.unsafe }
        return pin.stamp
    }

    public static func move(_ file: URL, to destination: URL, matching expected: Stamp) throws {
        let pin = try Pin(name(file), access: DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE), share: DWORD(FILE_SHARE_READ))
        guard pin.stamp == expected, expected.directory || pin.info.nNumberOfLinks == 1 else { throw Failure.unsafe }
        try withExtendedLifetime(pin) {
            try WindowsRemoval.move(pin.handle, to: destination)
            let landed = try Pin(name(destination), access: DWORD(FILE_READ_ATTRIBUTES),
                                 share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE))
            guard landed.stamp == expected else { throw Failure.unsafe }
        }
    }

    /// No shell name or length limits apply to a private move. Probe for
    /// watchers and shared readers before either side of a handover moves.
    public static func checkReaders(_ item: URL) throws {
        try WindowsTree.checkForRecycle(item, checkingReaders: true)
    }

    /// Logical sizes from directory entries only. Never read a child file's
    /// contents, open a cloud placeholder, or count the target of a link.
    /// An inaccessible or changing subtree yields an unknown size.
    public static func size(_ item: URL, matching expected: Stamp) -> Int64? {
        do {
            let path = try name(item)
            let access = DWORD(FILE_READ_ATTRIBUTES) | (expected.directory ? DWORD(FILE_LIST_DIRECTORY) : 0)
            let pin = try Pin(path, access: access, share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE))
            guard pin.stamp == expected else { return nil }
            if !expected.directory {
                return Int64(exactly: UInt64(pin.info.nFileSizeHigh) << 32 | UInt64(pin.info.nFileSizeLow))
            }
            return try withExtendedLifetime(pin) { try directoryBytes(path, depth: 0) }
        } catch { return nil }
    }

    private static func directoryBytes(_ path: Name, depth: Int) throws -> Int64 {
        // Stay bounded on a deeply nested tree. The size is optional and
        // its availability must never determine whether a copy can return.
        guard depth < 128 else { throw Failure.unavailable }
        var found = WIN32_FIND_DATAW()
        let search = (path + [92, 42, 0]).withUnsafeBufferPointer { FindFirstFileW($0.baseAddress!, &found) }
        guard let search, search != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            if code == ERROR_FILE_NOT_FOUND || code == ERROR_NO_MORE_FILES { return 0 }
            throw WindowsFileCalls.failure(code)
        }
        defer { FindClose(search) }
        var total: Int64 = 0
        repeat {
            let component = withUnsafeBytes(of: found.cFileName) { Array($0.bindMemory(to: WCHAR.self).prefix { $0 != 0 }) }
            if component == [46] || component == [46, 46] { continue }
            let flags = found.dwFileAttributes
            if flags & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
                guard found.dwReserved0 == 0xA000_0003 || found.dwReserved0 == 0xA000_000C else { throw Failure.unsafe }
                continue
            }
            guard flags & DWORD(FILE_ATTRIBUTE_DEVICE | FILE_ATTRIBUTE_OFFLINE) == 0 else { throw Failure.unsafe }
            let bytes: Int64
            if flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 {
                let child = path + [92] + component
                let directory = try Pin(child, access: DWORD(FILE_LIST_DIRECTORY) | DWORD(FILE_READ_ATTRIBUTES),
                                        share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE))
                guard directory.stamp.directory else { throw Failure.unsafe }
                bytes = try withExtendedLifetime(directory) { try directoryBytes(child, depth: depth + 1) }
            } else {
                let length = UInt64(found.nFileSizeHigh) << 32 | UInt64(found.nFileSizeLow)
                guard let count = Int64(exactly: length) else { throw Failure.unavailable }
                bytes = count
            }
            guard bytes <= Int64.max - total else { throw Failure.unavailable }
            total += bytes
        } while FindNextFileW(search, &found)
        let code = GetLastError()
        guard code == ERROR_NO_MORE_FILES else { throw WindowsFileCalls.failure(code) }
        return total
    }

    private static func metadata(_ pin: Pin) throws -> Data {
        let info = pin.info
        guard !pin.stamp.directory, info.nNumberOfLinks == 1, info.nFileSizeHigh == 0,
              info.nFileSizeLow > 0, info.nFileSizeLow <= 262_144 else { throw Failure.unsafe }
        var data = Data(count: Int(info.nFileSizeLow))
        try data.withUnsafeMutableBytes { buffer in
            var count: DWORD = 0
            guard ReadFile(pin.handle, buffer.baseAddress, info.nFileSizeLow, &count, nil),
                  count == info.nFileSizeLow else { throw Failure.unsafe }
        }
        return data
    }

    /// A short name can be reused only by the owner recorded in its marker.
    /// Keep the marker readable by the workspace resolver, but deny changes.
    public static func withOwner<T>(_ url: URL, _ action: (Data) throws -> T) throws -> T {
        let pin = try Pin(name(url), access: DWORD(GENERIC_READ), share: DWORD(FILE_SHARE_READ))
        return try withExtendedLifetime(pin) { try action(metadata(pin)) }
    }

    /// Read only a bounded, single-link receipt. Its bytes cannot be changed
    /// or its name replaced between validation and the authorized move.
    public static func withReceipt<T>(_ url: URL, _ action: (Data) throws -> (result: T, consumed: Bool)) throws -> T {
        let pin = try Pin(name(url), access: DWORD(GENERIC_READ) | DWORD(DELETE), share: DWORD(FILE_SHARE_READ))
        let response = try action(metadata(pin))
        // Failure to retire metadata must not turn a completed restore into
        // an apparent failure. A receipt with no payload is never actionable.
        if response.consumed { try? WindowsRemoval.remove(pin.handle) }
        return response.result
    }

    /// This removes only an empty receipt directory, never its contents.
    public static func removeEmptyDirectory(_ directory: URL, matching expected: Stamp) throws {
        let pin = try Pin(name(directory), access: DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE), share: DWORD(FILE_SHARE_READ))
        guard pin.stamp == expected, expected.directory else { throw Failure.unsafe }
        try WindowsRemoval.remove(pin.handle)
    }

    /// Permanent removal applies only after the owner's explicit confirmation.
    /// Check the full tree before unlinking anything, then verify every child on
    /// its own handle. Never reopen a reparse point as a directory or change
    /// file attributes shared by a hard link outside this tree.
    public static func erase(_ item: URL, matching expected: Stamp) throws {
        let top = try name(item)
        let access = DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE)
        let owner = try Pin(top, access: access, share: DWORD(FILE_SHARE_READ))
        guard owner.stamp == expected, expected.directory || owner.info.nNumberOfLinks == 1 else { throw Failure.unsafe }
        var checked: [Name: Stamp] = [:]
        func visit(_ path: Name, unlink: Bool) throws {
            for component in try WindowsTree.names(in: path) {
                let child = path + [92] + component
                let entry = try Pin(child, access: access, share: DWORD(FILE_SHARE_READ), linkUse: .unlinkLeaf)
                try withExtendedLifetime(entry) {
                    if unlink {
                        guard checked[child] == entry.stamp else { throw Failure.unsafe }
                    } else {
                        checked[child] = entry.stamp
                    }
                    if entry.stamp.directory && !entry.reparse { try visit(child, unlink: unlink) }
                    if unlink { try WindowsRemoval.unlinkCopy(entry.handle) }
                }
            }
        }
        if owner.stamp.directory {
            try visit(top, unlink: false)
            try visit(top, unlink: true)
        }
        try WindowsRemoval.unlinkCopy(owner.handle)
    }
}
#endif
