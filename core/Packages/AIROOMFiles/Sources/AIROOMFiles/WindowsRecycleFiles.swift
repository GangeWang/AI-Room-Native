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

        init(_ handle: HANDLE, attributes: DWORD) throws {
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
        enum LinkUse { case refuse, rootDirectory, unlinkLeaf }
        let handle: HANDLE
        let stamp: Stamp
        let reparse: Bool
        let info: BY_HANDLE_FILE_INFORMATION

        init(_ path: Name, access: DWORD, share: DWORD, linkUse: LinkUse = .refuse,
             verifyLanding: Bool = false) throws {
            let flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_NO_RECALL)
                | (verifyLanding ? 0 : DWORD(FILE_FLAG_OPEN_REPARSE_POINT))
            let raw = (path + [0]).withUnsafeBufferPointer {
                CreateFileW($0.baseAddress!, access, share, nil, DWORD(OPEN_EXISTING), flags, nil)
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
                          tag.ReparseTag == 0xA000_0003 || tag.ReparseTag == 0xA000_000C,
                          linkUse == .unlinkLeaf || flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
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

    /// Read the substitute name, not the display name. Following the link to
    /// ask Windows where it landed could already contact a network server.
    /// Offsets and lengths in REPARSE_DATA_BUFFER are byte counts.
    private static func destination(_ pin: Pin, parent: String) throws -> (root: String, names: [String]) {
        var record = [WCHAR](repeating: 0, count: 8192)
        let capacity = DWORD(record.count * MemoryLayout<WCHAR>.size)
        var count: DWORD = 0
        guard DeviceIoControl(pin.handle, 0x0009_00A8, nil, 0, &record, capacity, &count, nil) else {
            throw WindowsFileCalls.failure()
        }
        return try localDestination(record, byteCount: Int(count), parent: parent)
    }

    static func localDestination(_ record: [UInt16], byteCount: Int, parent: String) throws -> (root: String, names: [String]) {
        guard byteCount >= 16, byteCount <= record.count * 2,
              Int(record[2]) + 8 == byteCount else { throw Failure.unsafe }
        let tag = DWORD(record[0]) | (DWORD(record[1]) << 16)
        let header: Int
        let relative: Bool
        switch tag {
        case 0xA000_0003: // IO_REPARSE_TAG_MOUNT_POINT
            header = 16
            relative = false
        case 0xA000_000C: // IO_REPARSE_TAG_SYMLINK
            guard byteCount >= 20, record[8] <= 1, record[9] == 0 else { throw Failure.unsafe }
            header = 20
            relative = record[8] == 1
        default: throw Failure.unsafe
        }
        let start = header + Int(record[4]), end = start + Int(record[5])
        guard start.isMultiple(of: 2), end.isMultiple(of: 2), end > start, end <= byteCount else { throw Failure.unsafe }
        let units = record[(start / 2)..<(end / 2)]
        let target = String(decoding: units, as: UTF16.self)
        guard target.utf16.elementsEqual(units) else { throw Failure.unsafe }
        return try localDestination(target, relative: relative, parent: parent)
    }

    private static func localDestination(_ target: String, relative: Bool, parent: String) throws -> (root: String, names: [String]) {
        let rules = PathRules.windows
        let path: String
        if relative {
            guard !target.isEmpty, !rules.startsWithSeparator(target) else { throw Failure.unsafe }
            path = rules.join(parent, target)
        } else {
            guard target.hasPrefix("\\??\\") else { throw Failure.unsafe }
            path = String(target.dropFirst(4))
        }
        let (drive, parts) = try localParts(path)
        var names: [String] = []
        for part in parts {
            if relative, part == "." { continue }
            if relative, part == ".." {
                guard !names.isEmpty else { throw Failure.unsafe }
                names.removeLast()
            } else {
                guard rules.isPlainName(part) else { throw Failure.unsafe }
                names.append(part)
            }
        }
        return (drive, names)
    }

    /// Accept a volume name only inside a local reparse record. Device
    /// namespaces in user URLs remain invalid. A mount may have no drive letter.
    private static func localParts(_ path: String) throws -> (String, [String]) {
        let rules = PathRules.windows
        if let (drive, names) = rules.rooted(path), !drive.hasPrefix("//") { return (drive, names) }
        let parts = rules.names(in: path)
        guard let first = parts.first, first.utf8.count == 44,
              first.lowercased().hasPrefix("volume{"), first.hasSuffix("}"),
              let id = Foundation.UUID(uuidString: String(first.dropFirst(7).dropLast())),
              first.lowercased() == "volume{\(id.uuidString.lowercased())}",
              path.hasPrefix(first + "\\") else { throw Failure.unsafe }
        return ("Volume{\(id.uuidString)}\\", Array(parts.dropFirst()))
    }

    /// Available only inside the scope of a fully pinned path traversal.
    struct MountedRoot {
        let path: String
        let identity: Stamp
        fileprivate init(_ path: String, _ identity: Stamp) {
            self.path = "\\\\?\\" + path
            self.identity = identity
        }
    }

    private static func driveKind(_ root: String) -> DWORD {
        root.withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }
    }

    /// OPEN_REPARSE_POINT only guards the last component of CreateFile.
    /// Open every ancestor in order without sharing delete, keeping all of
    /// them alive until the operation on the child has completed.
    public static func withDirectory<T>(_ folder: URL, _ action: (Stamp) throws -> T) throws -> T {
        try pinned(folder, allowRootLinks: false) { pins, _ in try action(pins[pins.count - 1].stamp) }
    }

    private static func pinned<T>(_ folder: URL, allowRootLinks: Bool, kindOf: (String) -> DWORD = driveKind,
                                  _ action: ([Pin], String) throws -> T) throws -> T {
        let rules = PathRules.windows
        guard folder.isFileURL, !folder.absoluteURL.path(percentEncoded: true).contains("%00"),
              let (drive, parts) = rules.rooted(folder.path), !drive.hasPrefix("//"),
              parts.allSatisfy(rules.isPlainName) else { throw Failure.unsafe }
        var pins: [Pin] = []
        func lock(_ path: String) throws -> Pin {
            let access = DWORD(FILE_LIST_DIRECTORY) | DWORD(FILE_READ_ATTRIBUTES)
            let pin = try Pin(Name(path.utf16), access: access, share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                              linkUse: allowRootLinks ? .rootDirectory : .refuse)
            guard pin.stamp.directory else { throw Failure.unsafe }
            pins.append(pin)
            if pin.reparse {
                // Block both renaming the link and changing its target in place.
                let frozen = try Pin(Name(path.utf16), access: access, share: DWORD(FILE_SHARE_READ), linkUse: .rootDirectory)
                guard frozen.reparse, frozen.stamp == pin.stamp else { throw Failure.unsafe }
                pins.append(frozen)
                return frozen
            }
            return pin
        }
        // Walk the target as well. An intervening link need not be visible
        // in either the selected name or the final normalized spelling.
        var hops = 0
        func walk(_ drive: String, _ names: [String]) throws -> String {
            var path = rules.native(drive)
            let kind = kindOf(drive.hasPrefix("Volume{") ? "\\\\?\\" + path : path)
            guard kind == DWORD(DRIVE_FIXED) || kind == DWORD(DRIVE_REMOVABLE) || kind == DWORD(DRIVE_RAMDISK),
                  try !lock("\\\\?\\" + path).reparse else { throw Failure.unsafe }
            for name in names {
                let link = try lock("\\\\?\\" + path + name)
                if link.reparse {
                    hops += 1
                    guard hops <= 31 else { throw Failure.unsafe }
                    let target = try destination(link, parent: path)
                    do { path = try walk(target.root, target.names) }
                    catch where failure(error) == .missing {
                        // Never authorize automatic restore through a dangling link.
                        throw Failure.unsafe
                    }
                } else {
                    path += name + "\\"
                }
            }
            return path
        }
        let physical = try walk(drive, parts)
        return try withExtendedLifetime(pins) { try action(pins, physical) }
    }

    /// Only the selected root prefix may use local directory symlinks and
    /// junctions. Keep every link and its physical target pinned.
    public static func withResolvedRoot<T>(_ root: URL, _ action: (URL) throws -> T) throws -> T {
        try withResolvedRoot(root, landing: WindowsLandingPath.of, action)
    }

    static func withResolvedRoot<T>(_ root: URL, landing: (String) -> String?,
                                    kindOf: (String) -> DWORD = driveKind, _ action: (URL) throws -> T) throws -> T {
        try verifiedRoot(root, landing: landing, kindOf: kindOf) { path, _ in try action(path) }
    }

    private static func verifiedRoot<T>(_ root: URL, landing: (String) -> String? = WindowsLandingPath.of,
                                       kindOf: (String) -> DWORD = driveKind,
                                       _ action: (URL, MountedRoot?) throws -> T) throws -> T {
        try pinned(root, allowRootLinks: true, kindOf: kindOf) { pins, physical in
            guard pins.contains(where: \.reparse) else { return try action(root, nil) }
            if physical.hasPrefix("Volume{") {
                // Verify the selected spelling against the pinned walk, without
                // depending on a DOS drive alias for the mounted volume.
                let end = try Pin(name(root), access: DWORD(FILE_READ_ATTRIBUTES),
                                  share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), verifyLanding: true)
                guard end.stamp == pins.last?.stamp else { throw Failure.unsafe }
                return try withExtendedLifetime(end) { try action(root, MountedRoot(physical, end.stamp)) }
            }
            guard let path = landing(root.path), !path.hasPrefix("//") else { throw Failure.unsafe }
            let actual = URL(fileURLWithPath: path, isDirectory: true)
            return try withDirectory(actual) { current in
                guard let last = pins.last, last.stamp == current,
                      landing(root.path)?.utf16.elementsEqual(path.utf16) == true else { throw Failure.unsafe }
                return try action(actual, nil)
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
        return try verifiedRoot(root) { actual, volume in
            if let volume {
                var path = volume.path
                var pins: [Pin] = []
                for part in parts {
                    path += part
                    let pin = try Pin(Name(path.utf16), access: DWORD(FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES),
                                      share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE))
                    guard pin.stamp.directory else { throw Failure.unsafe }
                    pins.append(pin)
                    path += "\\"
                }
                return try withExtendedLifetime(pins) { try action(pins.last?.stamp ?? volume.identity) }
            }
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
        return try verifiedRoot(root) { actual, volume in
            let directory = parts.reduce(actual) { $0.appendingPathComponent($1, isDirectory: true) }
            let writer = WindowsPrivateFiles(retaining: directory)
            if let volume {
                _ = try writer.write(data, named: name, in: directory, request: request, volume: volume, below: parts)
            } else {
                _ = try writer.write(data, named: name, in: directory, request: request)
            }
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
    /// file attributes shared by a hard link outside this tree. With `unread` an
    /// open reader, even one that shares everything, refuses it like any other.
    public static func erase(_ item: URL, matching expected: Stamp, unread: Bool = false) throws {
        let top = try name(item)
        let access = DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE)
        // Alone for a moment. A folder cannot be held like this while it is listed.
        func probe(_ path: Name) throws { if unread { _ = try Pin(path, access: access, share: 0, linkUse: .unlinkLeaf) } }
        try probe(top)
        let owner = try Pin(top, access: access, share: DWORD(FILE_SHARE_READ))
        guard owner.stamp == expected, expected.directory || owner.info.nNumberOfLinks == 1 else { throw Failure.unsafe }
        var checked: [Name: Stamp] = [:]
        func visit(unlink: Bool) throws {
            try WindowsFolderWalk.visit(top, enter: { child, _ in
                if !unlink { try probe(child) }
                // A file is held alone until it is gone, so nobody can have begun to read it since.
                let alone = unread && unlink && checked[child]?.directory == false
                let entry = try Pin(child, access: access, share: alone ? 0 : DWORD(FILE_SHARE_READ), linkUse: .unlinkLeaf)
                if unlink {
                    guard checked[child] == entry.stamp else { throw Failure.unsafe }
                } else {
                    checked[child] = entry.stamp
                }
                return (entry, entry.stamp.directory && !entry.reparse)
            }, leave: { entry in
                if unlink { try withExtendedLifetime(entry) { try WindowsRemoval.unlinkCopy(entry.handle) } }
            })
        }
        if owner.stamp.directory {
            try visit(unlink: false)
            try visit(unlink: true)
        }
        try WindowsRemoval.unlinkCopy(owner.handle)
    }
}
#endif
