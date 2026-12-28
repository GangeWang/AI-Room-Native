#if os(Windows)
import Foundation
import WinSDK

/// A disk snapshot can restore a regular file with inherited permissions.
/// Keep the original in place if recreating it could drop extra information.
public struct WindowsOriginalKept: LocalizedError {
    public enum Reason: Equatable { case streams, customAccess, links, attributes, inspection }
    public let path: String
    public let reason: Reason
    public var errorDescription: String? { "Cannot safely undo this deletion. The original remains at \(path)." }
}

enum WindowsUndoMetadata {
    private static let ordinary = DWORD(FILE_ATTRIBUTE_NORMAL | FILE_ATTRIBUTE_ARCHIVE | FILE_ATTRIBUTE_HIDDEN)

    /// Inspect the original before preparing a journal and again on the exact
    /// handle which is about to move the file. Never guess from an extension.
    static func requireRestorable(_ file: HANDLE, at path: String) throws {
        func refuse(_ reason: WindowsOriginalKept.Reason) -> WindowsOriginalKept {
            WindowsOriginalKept(path: path, reason: reason)
        }
        var flags: DWORD = 0
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(file, &info),
              GetVolumeInformationByHandleW(file, nil, 0, nil, nil, &flags, nil, 0) else { throw refuse(.inspection) }
        guard info.nNumberOfLinks == 1 else { throw refuse(.links) }
        guard info.dwFileAttributes & ~ordinary == 0 else { throw refuse(.attributes) }

        if flags & DWORD(FILE_NAMED_STREAMS) != 0 {
            // Only the unnamed ::$DATA stream can be round-tripped by the
            // byte snapshot. A second stream, even an empty one, must stay.
            var storage = [UInt64](repeating: 0, count: 128)
            let ok = storage.withUnsafeMutableBytes {
                GetFileInformationByHandleEx(file, FileStreamInfo, $0.baseAddress, DWORD($0.count))
            }
            guard ok else { throw refuse(GetLastError() == ERROR_MORE_DATA ? .streams : .inspection) }
            guard DWORD(truncatingIfNeeded: storage[0]) == 0 else { throw refuse(.streams) }
        }
        guard flags & DWORD(FILE_PERSISTENT_ACLS) != 0 else { return }
        var acl: PACL?, descriptor: PSECURITY_DESCRIPTOR?
        let code = GetSecurityInfo(file, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION), nil, nil, &acl, nil, &descriptor)
        guard code == DWORD(ERROR_SUCCESS), let descriptor else { throw refuse(.inspection) }
        defer { LocalFree(descriptor) }
        var control: SECURITY_DESCRIPTOR_CONTROL = 0, revision: DWORD = 0
        guard GetSecurityDescriptorControl(descriptor, &control, &revision) else { throw refuse(.inspection) }
        guard let acl, acl.pointee.AceCount > 0, control & SECURITY_DESCRIPTOR_CONTROL(SE_DACL_PROTECTED) == 0 else {
            throw refuse(.customAccess)
        }
        for index in 0..<DWORD(acl.pointee.AceCount) {
            var rule: UnsafeMutableRawPointer?
            guard GetAce(acl, index, &rule), let rule else { throw refuse(.inspection) }
            let header = rule.load(as: ACE_HEADER.self)
            guard header.AceFlags & BYTE(INHERITED_ACE) != 0 else { throw refuse(.customAccess) }
        }
    }

    /// Write timestamps only after the last byte. A new replacement for a
    /// still-existing file continues to take its attributes from ReplaceFileW.
    static func transfer(from source: HANDLE, to target: HANDLE) throws {
        var info = FILE_BASIC_INFO()
        let size = DWORD(MemoryLayout<FILE_BASIC_INFO>.size)
        guard GetFileInformationByHandleEx(source, FileBasicInfo, &info, size) else { throw WindowsFileCalls.failure() }
        info.ChangeTime = LARGE_INTEGER()
        info.LastAccessTime = LARGE_INTEGER()
        info.FileAttributes &= ordinary
        guard SetFileInformationByHandle(target, FileBasicInfo, &info, size) else { throw WindowsFileCalls.failure() }
    }

    /// CopyFileW already copies the attributes but resets the creation time.
    /// Desk snapshots can be copied several times before a later Undo.
    static func preserveDates(from source: UnsafePointer<WCHAR>, to target: UnsafePointer<WCHAR>) throws {
        func open(_ path: UnsafePointer<WCHAR>, writing: Bool) throws -> HANDLE {
            let access = DWORD(FILE_READ_ATTRIBUTES) | (writing ? DWORD(FILE_WRITE_ATTRIBUTES) : 0)
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE)
            let file = CreateFileW(path, access, share, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
            guard let file, file != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(file, &info),
                  info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY) == 0,
                  !writing || info.nNumberOfLinks == 1 else {
                CloseHandle(file)
                throw CocoaError(.fileWriteUnknown)
            }
            return file
        }
        let before = try open(source, writing: false)
        defer { CloseHandle(before) }
        let after = try open(target, writing: true)
        defer { CloseHandle(after) }
        var created = FILETIME(), modified = FILETIME()
        guard GetFileTime(before, &created, nil, &modified), SetFileTime(after, &created, nil, &modified) else {
            throw WindowsFileCalls.failure()
        }
    }
}
#endif
