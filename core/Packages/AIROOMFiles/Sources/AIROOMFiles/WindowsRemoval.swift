#if os(Windows)
import Foundation
import WinSDK

/// Only the handle on which the original was compared may be moved or removed.
/// A path that later belongs to a different file is never used for cleanup.
enum WindowsRemoval {
    struct Revision: Equatable {
        let created, modified, changed: Int64
        let attributes: DWORD

        init(_ file: HANDLE) throws {
            var info = FILE_BASIC_INFO()
            guard GetFileInformationByHandleEx(file, FileBasicInfo, &info, DWORD(MemoryLayout<FILE_BASIC_INFO>.size)) else {
                throw WindowsFileCalls.failure()
            }
            created = info.CreationTime.QuadPart
            modified = info.LastWriteTime.QuadPart
            changed = info.ChangeTime.QuadPart
            attributes = info.FileAttributes
        }
    }

    /// FILE_RENAME_INFO ends with a variable-length UTF-16 name.
    /// Its zeroed ReplaceIfExists flag is essential in both directions.
    static func move(_ file: HANDLE, to destination: URL) throws {
        guard let path = try WindowsLandingPath.extended(destination),
              let offset = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileName) else {
            throw WorkspaceFileError.unsafeFile(destination.path)
        }
        let length = path.utf16.count * MemoryLayout<WCHAR>.stride
        var header = FILE_RENAME_INFO()
        header.FileNameLength = DWORD(length)
        var record = Data(count: MemoryLayout<FILE_RENAME_INFO>.size + length)
        let size = DWORD(record.count)
        try record.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            withUnsafeBytes(of: header) { bytes.copyMemory(from: $0) }
            path.withCString(encodedAs: UTF16.self) {
                bytes.baseAddress!.advanced(by: offset).copyMemory(from: $0, byteCount: length)
            }
            guard SetFileInformationByHandle(file, FileRenameInfo, bytes.baseAddress, size) else {
                throw WindowsFileCalls.failure()
            }
        }
    }

    /// Remove the name immediately even when a sharing reader remains open.
    /// Leave its handle and other hard links intact. This is for disposable
    /// copies only, never for removing an original during write-back.
    static func unlinkCopy(_ file: HANDLE) throws {
        var info = FILE_DISPOSITION_INFO_EX()
        info.Flags = DWORD(FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_POSIX_SEMANTICS
                           | FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE)
        guard SetFileInformationByHandle(file, FileDispositionInfoEx, &info, DWORD(MemoryLayout<FILE_DISPOSITION_INFO_EX>.size)) else {
            throw WindowsFileCalls.failure()
        }
    }

    /// Takes back FILE_FLAG_DELETE_ON_CLOSE from the handle that was opened with it.
    static func keepAfterClosing(_ file: HANDLE) throws {
        var info = FILE_DISPOSITION_INFO_EX()
        info.Flags = DWORD(FILE_DISPOSITION_FLAG_ON_CLOSE)
        guard SetFileInformationByHandle(file, FileDispositionInfoEx, &info, DWORD(MemoryLayout<FILE_DISPOSITION_INFO_EX>.size)) else {
            throw WindowsFileCalls.failure()
        }
    }

    /// Called explicitly only after the enclosing transaction has committed.
    static func remove(_ file: HANDLE) throws {
        var info = FILE_DISPOSITION_INFO()
        info.DeleteFileA = 1
        guard SetFileInformationByHandle(file, FileDispositionInfo, &info, DWORD(MemoryLayout<FILE_DISPOSITION_INFO>.size)) else {
            throw WindowsFileCalls.failure()
        }
    }
}
#endif
