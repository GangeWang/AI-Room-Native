import Foundation
#if os(Windows)
import WinSDK
#elseif os(Linux)
import CFileBirth
import Glibc
#else
import Darwin
#endif

/// A single ordinary file or an empty directory, never a tree. The caller
/// authenticates the receipt and the contents. Keep the same file open
/// throughout that decision and refuse aliases and shared hard links.
public enum ArchiveStagingFiles {
    public struct Identity: Codable, Equatable, Sendable {
        private let volume, low, high: UInt64
        private let birth, fraction: Int64
        private let directory: Bool

        /// Setting the creation date of a backup can replace the birth time.
        /// Accept only the exact timestamp prescribed before that operation,
        /// never a timestamp learned from the object found on reopening.
        public func matches(_ original: Identity, settingCreationTo planned: Date?) -> Bool {
            if self == original { return true }
            guard let planned, !directory, !original.directory, volume == original.volume,
                  low == original.low, high == original.high else { return false }
            #if os(Windows)
            let millis = (planned.timeIntervalSince1970 * 1_000).rounded()
            return Double(birth) == (millis + 11_644_473_600_000) * 10_000
            #elseif os(macOS)
            return Double(birth) + Double(fraction) / 1_000_000_000 == planned.timeIntervalSince1970
            #else
            return false
            #endif
        }

        #if os(Windows)
        fileprivate init(_ file: HANDLE, directory: Bool) throws {
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(file, &info),
                  info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE) == 0,
                  (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0) == directory,
                  directory || info.nNumberOfLinks == 1 else { throw invalid }
            let id = try WindowsFileID(handle: file)
            volume = id.volume
            low = id.low
            high = id.high
            birth = try WindowsRemoval.Revision(file).created
            fraction = 0
            self.directory = directory
            guard birth != 0 else { throw invalid }
        }
        #else
        fileprivate init(_ fd: Int32, directory: Bool) throws {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
                  directory || info.st_nlink == 1 else { throw invalid }
            volume = UInt64(truncatingIfNeeded: info.st_dev)
            low = UInt64(info.st_ino)
            high = 0
            self.directory = directory
            #if os(Linux)
            var value = AIROOMDirectoryInfo()
            guard airoom_open_birth(fd, &value) == 0 else { throw invalid }
            birth = value.seconds
            fraction = Int64(value.nanoseconds)
            #else
            birth = Int64(info.st_birthtimespec.tv_sec)
            fraction = Int64(info.st_birthtimespec.tv_nsec)
            #endif
            guard birth != 0 || fraction != 0 else { throw invalid }
        }

        fileprivate func matches(_ owner: Int32, _ name: String) -> Bool {
            var info = stat()
            return fstatat(owner, name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
                info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) &&
                UInt64(truncatingIfNeeded: info.st_dev) == volume && UInt64(info.st_ino) == low &&
                (directory || info.st_nlink == 1)
        }
        #endif
    }

    private static var invalid: CocoaError { CocoaError(.fileReadUnknown) }

    public static func identity(_ item: URL, directory: Bool) throws -> Identity {
        try access(item, directory: directory, deleting: false) { _, _ in false }
    }

    public static func removeEmptyDirectory(_ item: URL, matching expected: Identity) throws {
        _ = try access(item, directory: true, deleting: true) { actual, _ in
            guard actual == expected else { throw invalid }
            return true
        }
    }

    /// Read in bounded chunks. A caller may unlink only a verified regular
    /// file and only on a connection explicitly opened for that purpose.
    @discardableResult
    public static func inspect(_ item: URL, deleting: Bool,
                               _ consume: (Identity, () throws -> Data) throws -> Bool) throws -> Identity {
        try access(item, directory: false, deleting: deleting, consume)
    }

    #if os(Windows)
    private static func openItem(_ item: URL, directory: Bool, deleting: Bool, create: Bool = false) throws -> HANDLE {
        var rights = DWORD(FILE_READ_ATTRIBUTES)
        if !directory { rights |= create ? DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ) }
        if deleting { rights |= DWORD(DELETE) }
        let share = directory ? DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE) : DWORD(FILE_SHARE_READ)
        let flags = DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS)
        return try filePath(item).withCString(encodedAs: UTF16.self) { name in
            let file = CreateFileW(name, rights, share, nil, create ? DWORD(CREATE_NEW) : DWORD(OPEN_EXISTING), flags, nil)
            guard let file, file != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            return file
        }
    }

    private static func access(_ item: URL, directory: Bool, deleting: Bool,
                               _ consume: (Identity, () throws -> Data) throws -> Bool) throws -> Identity {
        let file = try openItem(item, directory: directory, deleting: deleting)
        defer { CloseHandle(file) }
        let identity = try Identity(file, directory: directory)
        let revision = try WindowsRemoval.Revision(file)
        let remove = try consume(identity) {
            var part = Data(count: 65_536)
            var count: DWORD = 0
            try part.withUnsafeMutableBytes { bytes in
                guard ReadFile(file, bytes.baseAddress, DWORD(bytes.count), &count, nil) else {
                    throw WindowsFileCalls.failure()
                }
            }
            return part.prefix(Int(count))
        }
        if remove {
            guard deleting, try Identity(file, directory: directory) == identity,
                  try WindowsRemoval.Revision(file) == revision else { throw invalid }
            if !directory { try WindowsUndoMetadata.requireRestorable(file, at: item.path) }
            try WindowsRemoval.remove(file)
        }
        return identity
    }

    /// Do not use the archive writer to write its own proof. Bind the proof
    /// to the exclusively created file, including both halves of its ID.
    public static func createReceipt(at item: URL, seal: (Identity) throws -> Data) throws -> Identity {
        let file = try openItem(item, directory: false, deleting: true, create: true)
        defer { CloseHandle(file) }
        do {
            let id = try Identity(file, directory: false)
            let data = try seal(id)
            guard (1...65_536).contains(data.count) else { throw invalid }
            try data.withUnsafeBytes { bytes in
                var written: DWORD = 0
                guard WriteFile(file, bytes.baseAddress, DWORD(bytes.count), &written, nil),
                      Int(written) == bytes.count else { throw invalid }
            }
            return id
        } catch {
            try? WindowsRemoval.remove(file)
            throw error
        }
    }
    #else
    private static func withParent<T>(_ item: URL, _ body: (Int32, String) throws -> T) throws -> T {
        let path = try filePath(item.deletingLastPathComponent())
        let name = item.lastPathComponent
        guard PathRules.current.isPlainName(name) else { throw invalid }
        let owner = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard owner >= 0 else { throw invalid }
        defer { close(owner) }
        return try body(owner, name)
    }

    private static func access(_ item: URL, directory: Bool, deleting: Bool,
                               _ consume: (Identity, () throws -> Data) throws -> Bool) throws -> Identity {
        try withParent(item) { owner, name in
            let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (directory ? O_DIRECTORY : 0)
            let fd = openat(owner, name, flags)
            guard fd >= 0 else { throw invalid }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            defer { close(fd) }
            let identity = try Identity(fd, directory: directory)
            guard directory || flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw invalid }
            var before = stat()
            guard fstat(fd, &before) == 0 else { throw invalid }
            let remove = try consume(identity) { try file.read(upToCount: 65_536) ?? Data() }
            if remove {
                var after = stat()
                guard deleting, try Identity(fd, directory: directory) == identity, fstat(fd, &after) == 0,
                      sameRevision(before, after), identity.matches(owner, name),
                      unlinkat(owner, name, directory ? AT_REMOVEDIR : 0) == 0 else { throw invalid }
            }
            return identity
        }
    }

    private static func sameRevision(_ first: stat, _ last: stat) -> Bool {
        #if os(Linux)
        first.st_ctim.tv_sec == last.st_ctim.tv_sec && first.st_ctim.tv_nsec == last.st_ctim.tv_nsec
        #else
        first.st_ctimespec.tv_sec == last.st_ctimespec.tv_sec && first.st_ctimespec.tv_nsec == last.st_ctimespec.tv_nsec
        #endif
    }

    public static func createReceipt(at item: URL, seal: (Identity) throws -> Data) throws -> Identity {
        try withParent(item) { owner, name in
            let fd = openat(owner, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw invalid }
            defer { close(fd) }
            let id = try Identity(fd, directory: false)
            do {
                let data = try seal(id)
                guard (1...65_536).contains(data.count), id.matches(owner, name) else { throw invalid }
                try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
                return id
            } catch {
                if id.matches(owner, name) { _ = unlinkat(owner, name, 0) }
                throw error
            }
        }
    }
    #endif
}
