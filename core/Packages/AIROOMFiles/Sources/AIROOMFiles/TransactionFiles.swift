import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Filesystem primitives for a transaction within one directory. Ownership,
/// the commit point and which entries to remove are decisions for the caller.
public struct TransactionFiles {
    public struct Entry: Equatable {
        public enum Kind { case directory, regular, other }
        public let kind: Kind
        public let volume: UInt64
        /// The low half alone must never establish ownership on ReFS.
        public let number: UInt64
        public let upperNumber: UInt64
        public let acceptsLegacyDirectoryNumber: Bool

        public init(kind: Kind, volume: UInt64, number: UInt64) {
            self.kind = kind
            self.volume = volume
            self.number = number
            self.upperNumber = 0
            self.acceptsLegacyDirectoryNumber = kind == .directory
        }

        public init(kind: Kind, volume: UInt64, number: UInt64, upperNumber: UInt64) {
            self.kind = kind
            self.volume = volume
            self.number = number
            self.upperNumber = upperNumber
            self.acceptsLegacyDirectoryNumber = false
        }
    }

    private let manager: FileManager

    public init(manager: FileManager = .default) {
        self.manager = manager
    }

    public enum AccessError: Error {
        case busy
        case reentrant
    }

    public func withExclusiveAccess<T>(to root: URL, _ body: () throws -> T) throws -> T {
        try withExclusiveAccess(to: root, waiting: true, body)
    }

    // The kernel lock still orders all threads and processes. A synchronous
    // callback on this thread must not wait for its own descriptor, even
    // through a second store or a different spelling of the same path.
    private func withOwner<T>(_ identity: Entry, _ body: () throws -> T) throws -> T {
        let key = "AIROOMFiles.material.\(identity.volume).\(identity.number).\(identity.upperNumber)"
        let held = Thread.current.threadDictionary
        guard held[key] == nil else { throw AccessError.reentrant }
        held[key] = true
        defer { held.removeObject(forKey: key) }
        return try body()
    }

    public func createPrivateDirectory(_ directory: URL) throws {
        _ = try filePath(directory)
        #if os(Windows)
        // Inherit the ACL of the caller's private storage root.
        try manager.createDirectory(at: FileAccessPath.url(directory), withIntermediateDirectories: false)
        #else
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        #endif
    }

    public func children(of directory: URL) throws -> [URL] {
        #if os(Windows)
        return try WindowsTree.children(of: directory)
        #else
        _ = try filePath(directory)
        return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #endif
    }

    #if os(Windows)
    /// Bounded by the number of matches, also in a folder with many other entries.
    public func names(in directory: URL, startingWith prefix: String) throws -> [String] {
        try WindowsTree.names(in: directory, startingWith: prefix)
    }
    #endif

    public func removeDirectory(_ directory: URL) throws {
        _ = try filePath(directory)
        #if os(Windows)
        try WindowsTree.remove(directory)
        #else
        try manager.removeItem(at: directory)
        #endif
    }

    /// Never recursively clean a directory used to retain an owner's files.
    public func removeEmptyDirectory(_ directory: URL) throws {
        #if os(Windows)
        try native(directory).withCString(encodedAs: UTF16.self) { name in
            guard RemoveDirectoryW(name) else { throw failure(GetLastError()) }
        }
        #else
        guard rmdir(try filePath(directory)) == 0 else { throw failure(errno) }
        #endif
    }

    public func read(_ file: URL) throws -> Data {
        _ = try filePath(file)
        return try Data(contentsOf: FileAccessPath.url(file))
    }

    public func writeNew(_ data: Data, to file: URL) throws {
        _ = try filePath(file)
        try data.write(to: FileAccessPath.url(file), options: .withoutOverwriting)
    }

    /// Drop one transaction name only while the same regular file has a
    /// distinct surviving name. Never change attributes shared by its links.
    public func unlinkDuplicate(_ url: URL, keeping other: URL, matching expected: Entry) throws {
        guard expected.kind == .regular else { throw CocoaError(.fileWriteNoPermission) }
        #if os(Windows)
        let drop = try openLink(url, deleting: true)
        defer { CloseHandle(drop) }
        let keep = try openLink(other, deleting: false)
        defer { CloseHandle(keep) }
        let removedName = try verifiedName(drop, matching: expected)
        let retainedName = try verifiedName(keep, matching: expected)
        guard !WindowsLandingPath.isSameName(removedName, retainedName) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try WindowsRemoval.unlinkCopy(drop)
        #else
        guard try entry(at: url) == expected, try entry(at: other) == expected,
              url.resolvingSymlinksInPath().path.caseInsensitiveCompare(other.resolvingSymlinksInPath().path) != .orderedSame
        else { throw CocoaError(.fileWriteNoPermission) }
        try unlinkIfPresent(url)
        #endif
    }

    #if os(Windows)
    private func failure(_ code: DWORD) -> NSError { WindowsFileCalls.failure(code) }

    private func native(_ url: URL) throws -> String {
        guard let native = try WindowsLandingPath.extended(url) else { throw CocoaError(.fileWriteInvalidFileName) }
        return native
    }

    private func info(_ handle: HANDLE) throws -> BY_HANDLE_FILE_INFORMATION {
        var value = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &value) else { throw failure(GetLastError()) }
        return value
    }

    private func openLink(_ url: URL, deleting: Bool) throws -> HANDLE {
        guard let path = PathRules.windows.rooted(url.path), !path.names.isEmpty,
              path.names.allSatisfy(PathRules.windows.isPlainName) else { throw CocoaError(.fileWriteInvalidFileName) }
        // The first handle denies concurrent writers and removers. The second
        // must share the DELETE access already granted to this transaction.
        let access = DWORD(FILE_READ_ATTRIBUTES) | (deleting ? DWORD(DELETE) : 0)
        let share = DWORD(FILE_SHARE_READ) | (deleting ? 0 : DWORD(FILE_SHARE_DELETE))
        return try native(url).withCString(encodedAs: UTF16.self) { name in
            let handle = CreateFileW(name, access, share, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw failure(GetLastError()) }
            return handle
        }
    }

    private func verifiedName(_ handle: HANDLE, matching expected: Entry) throws -> String {
        let metadata = try info(handle)
        let forbidden = DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE | FILE_ATTRIBUTE_REPARSE_POINT)
        guard GetFileType(handle) == FILE_TYPE_DISK, metadata.dwFileAttributes & forbidden == 0,
              metadata.nNumberOfLinks > 1,
              try WindowsFileID(handle: handle).entry(kind: .regular, fileSystem: nil, legacyIndex: nil) == expected,
              let name = WindowsLandingPath.finalName(handle, volume: DWORD(VOLUME_NAME_NT))
        else { throw CocoaError(.fileWriteNoPermission) }
        return name
    }

    /// Inspect the final component itself, never its reparse target.
    public func entry(at url: URL) throws -> Entry? {
        return try native(url).withCString(encodedAs: UTF16.self) { name in
            let flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
            let handle = CreateFileW(name, DWORD(FILE_READ_ATTRIBUTES), share, nil, DWORD(OPEN_EXISTING), flags, nil)
            guard handle != INVALID_HANDLE_VALUE, let handle else {
                let code = GetLastError()
                if code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND { return nil }
                throw failure(code)
            }
            defer { CloseHandle(handle) }
            let value = try info(handle)
            let attributes = value.dwFileAttributes
            let kind: Entry.Kind
            if try attributes & DWORD(FILE_ATTRIBUTE_DEVICE) != 0 || WindowsFileCalls.isLink(handle, attributes: attributes) { kind = .other }
            else if attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 { kind = .directory }
            else { kind = .regular }
            let identity = try WindowsFileID(handle: handle)
            let fileSystem = kind == .directory ? WindowsFileID.fileSystem(of: handle) : nil
            let previous = UInt64(value.nFileIndexHigh) << 32 | UInt64(value.nFileIndexLow)
            return identity.entry(kind: kind, fileSystem: fileSystem, legacyIndex: previous)
        }
    }

    public func linkExclusive(from source: URL, to target: URL) throws {
        let from = try native(source), to = try native(target)
        try from.withCString(encodedAs: UTF16.self) { old in
            try to.withCString(encodedAs: UTF16.self) { new in
                guard CreateHardLinkW(new, old, nil) else { throw failure(GetLastError()) }
            }
        }
    }

    public func unlinkIfPresent(_ url: URL) throws {
        try native(url).withCString(encodedAs: UTF16.self) { name in
            if !DeleteFileW(name) {
                let code = GetLastError()
                if code != ERROR_FILE_NOT_FOUND && code != ERROR_PATH_NOT_FOUND { throw failure(code) }
            }
        }
    }

    /// Windows cannot byte-lock a directory. Keep a stable lock file per root.
    /// Never delete it on release: waiting writers must lock the same file.
    public func withExclusiveAccess<T>(to root: URL, waiting: Bool, _ body: () throws -> T) throws -> T {
        _ = try filePath(root)
        let path = root.appendingPathComponent(".airoom-material.lock")
        let handle = try native(path).withCString(encodedAs: UTF16.self) { name -> HANDLE in
            let access = DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE)
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE)
            let result = CreateFileW(name, access, share, nil, DWORD(OPEN_ALWAYS),
                                     DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
            guard result != INVALID_HANDLE_VALUE, let result else { throw failure(GetLastError()) }
            return result
        }
        defer { CloseHandle(handle) }
        let metadata = try info(handle)
        guard metadata.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY) == 0,
              metadata.nNumberOfLinks == 1 else { throw CocoaError(.fileWriteNoPermission) }
        let identity = try WindowsFileID(handle: handle).entry(kind: .regular, fileSystem: nil, legacyIndex: nil)
        return try withOwner(identity) {
            var offset = OVERLAPPED()
            let flags = DWORD(LOCKFILE_EXCLUSIVE_LOCK) | (waiting ? 0 : DWORD(LOCKFILE_FAIL_IMMEDIATELY))
            guard LockFileEx(handle, flags, 0, 1, 0, &offset) else {
                let code = GetLastError()
                if !waiting, code == ERROR_LOCK_VIOLATION { throw AccessError.busy }
                throw failure(code)
            }
            defer { UnlockFileEx(handle, 0, 1, 0, &offset) }
            return try body()
        }
    }
    #else
    private func failure(_ code: Int32) -> POSIXError { POSIXError(.init(rawValue: code) ?? .EIO) }

    public func entry(at url: URL) throws -> Entry? {
        var value = stat()
        if lstat(try filePath(url), &value) != 0 {
            if errno == ENOENT { return nil }
            throw failure(errno)
        }
        let mode = value.st_mode & S_IFMT
        let kind: Entry.Kind = mode == S_IFDIR ? .directory : (mode == S_IFREG ? .regular : .other)
        return Entry(kind: kind, volume: UInt64(truncatingIfNeeded: value.st_dev), number: UInt64(value.st_ino))
    }

    public func linkExclusive(from source: URL, to target: URL) throws {
        guard link(try filePath(source), try filePath(target)) == 0 else { throw failure(errno) }
    }

    public func unlinkIfPresent(_ url: URL) throws {
        if unlink(try filePath(url)) != 0 && errno != ENOENT { throw failure(errno) }
    }

    public func withExclusiveAccess<T>(to root: URL, waiting: Bool, _ body: () throws -> T) throws -> T {
        let fd = open(try filePath(root), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw failure(errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw failure(errno) }
        let identity = Entry(kind: .directory, volume: UInt64(truncatingIfNeeded: info.st_dev), number: UInt64(info.st_ino))
        return try withOwner(identity) {
            guard flock(fd, waiting ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                if !waiting, code == EWOULDBLOCK { throw AccessError.busy }
                throw failure(code)
            }
            return try body()
        }
    }
    #endif
}
