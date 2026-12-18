import Foundation
#if os(Windows)
import WinSDK
#elseif os(Linux)
import CFileBirth
import Glibc
#else
import Darwin
#endif

/// The four fields used in existing project deletion receipts. Never use
/// modification or change time in place of the directory's creation time.
public struct DirectoryIdentity: Equatable {
    public let device: Int64
    public let inode: UInt64
    public let birthSeconds: Int
    public let birthNanoseconds: Int

    /// Only a confirmed absence returns nil. A link or an unidentifiable
    /// directory must not authorize dismissal of a recovery receipt.
    public static func read(_ folder: URL) throws -> DirectoryIdentity? {
        let path = try filePath(folder)
        #if os(Windows)
        return try path.withCString(encodedAs: UTF16.self) { name in
            let flags = DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
            let raw = CreateFileW(name, DWORD(FILE_READ_ATTRIBUTES), share, nil, DWORD(OPEN_EXISTING), flags, nil)
            guard raw != INVALID_HANDLE_VALUE, let raw else {
                let code = GetLastError()
                if code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND { return nil }
                throw NSError(domain: "Win32", code: Int(code))
            }
            defer { CloseHandle(raw) }
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(raw, &info) else {
                throw NSError(domain: "Win32", code: Int(GetLastError()))
            }
            guard info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
                  info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 else {
                throw CocoaError(.fileReadUnknown)
            }
            // A 128-bit identifier must fit the original receipt losslessly.
            var identity = FILE_ID_INFO()
            guard GetFileInformationByHandleEx(raw, FileIdInfo, &identity, DWORD(MemoryLayout<FILE_ID_INFO>.size)) else {
                throw NSError(domain: "Win32", code: Int(GetLastError()))
            }
            let bytes = withUnsafeBytes(of: identity.FileId) { Array($0) }
            guard bytes.dropFirst(8).allSatisfy({ $0 == 0 }) else { throw CocoaError(.featureUnsupported) }
            let number = bytes.prefix(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let time = info.ftCreationTime
            let ticks = UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
            guard ticks != 0 else { throw CocoaError(.featureUnsupported) }
            return DirectoryIdentity(device: Int64(bitPattern: identity.VolumeSerialNumber), inode: number,
                                     birthSeconds: Int(ticks / 10_000_000) - 11_644_473_600,
                                     birthNanoseconds: Int(ticks % 10_000_000) * 100)
        }
        #elseif os(Linux)
        var info = AIROOMDirectoryInfo()
        let code = airoom_directory_info(path, &info)
        if code == ENOENT { return nil }
        guard code == 0 else { throw POSIXError(.init(rawValue: code) ?? .EIO) }
        return DirectoryIdentity(device: Int64(bitPattern: info.device), inode: info.inode,
                                 birthSeconds: Int(info.seconds), birthNanoseconds: Int(info.nanoseconds))
        #else
        var value = stat()
        guard lstat(path, &value) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        guard value.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadUnknown) }
        return DirectoryIdentity(device: Int64(value.st_dev), inode: UInt64(value.st_ino),
                                 birthSeconds: value.st_birthtimespec.tv_sec, birthNanoseconds: value.st_birthtimespec.tv_nsec)
        #endif
    }
}
