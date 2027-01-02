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
    private static let extra = DWORD(FILE_ATTRIBUTE_PINNED | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)
    static let preserved = extra | DWORD(FILE_ATTRIBUTE_HIDDEN)

    static func includesDownload(_ file: HANDLE, at url: URL) throws -> Bool {
        if try WindowsRemoval.Revision(file).attributes & extra != 0 { return true }
        return try WindowsDownload.read(url, file: file) != nil
    }

    /// Inspect the original before preparing a journal and again on the exact
    /// handle which is about to move the file. Never guess from an extension.
    @discardableResult
    static func requireRestorable(_ file: HANDLE, at path: String, savingDownload: Bool = false) throws -> Bool {
        try inspect(file, at: path, savingDownload: savingDownload, inOriginalFolder: true)
    }

    private static func inspect(_ file: HANDLE, at path: String, savingDownload: Bool, inOriginalFolder: Bool) throws -> Bool {
        func refuse(_ reason: WindowsOriginalKept.Reason) -> WindowsOriginalKept {
            WindowsOriginalKept(path: path, reason: reason)
        }
        var flags: DWORD = 0
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(file, &info),
              GetVolumeInformationByHandleW(file, nil, 0, nil, nil, &flags, nil, 0) else { throw refuse(.inspection) }
        guard info.nNumberOfLinks == 1 else { throw refuse(.links) }
        let supported = savingDownload ? ordinary | extra : ordinary
        guard info.dwFileAttributes & ~supported == 0 else { throw refuse(.attributes) }

        var marked = false
        if flags & DWORD(FILE_NAMED_STREAMS) != 0 {
            marked = try WindowsDownload.hasOnlyKnownStreams(file, path: path, allowDownload: savingDownload)
        }
        guard inOriginalFolder, flags & DWORD(FILE_PERSISTENT_ACLS) != 0 else { return marked }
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
        return marked
    }

    /// Compare the descriptor on the same open handle, independent of the
    /// parent used by GetSecurityInfo to interpret legacy inheritance.
    /// A permission edit can share the timestamp of the preceding rename.
    struct Access: Equatable {
        let descriptor: Data?

        init(_ file: HANDLE) throws {
            var flags: DWORD = 0
            guard GetVolumeInformationByHandleW(file, nil, 0, nil, nil, &flags, nil, 0) else {
                throw WindowsFileCalls.failure()
            }
            guard flags & DWORD(FILE_PERSISTENT_ACLS) != 0 else { descriptor = nil; return }
            let parts = DWORD(DACL_SECURITY_INFORMATION | OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION)
            var size: DWORD = 0
            _ = GetKernelObjectSecurity(file, parts, nil, 0, &size)
            guard size > 0 else { throw WindowsFileCalls.failure() }
            var bytes = Data(count: Int(size)), used: DWORD = 0
            let read = bytes.withUnsafeMutableBytes {
                GetKernelObjectSecurity(file, parts, $0.baseAddress, size, &used)
            }
            guard read else { throw WindowsFileCalls.failure() }
            guard used == size else { throw CocoaError(.fileReadUnknown) }
            descriptor = bytes
        }

        /// Across two entries in the same parent, ReplaceFileW can mark
        /// legacy rules as inherited. Resolve both through Windows and
        /// ignore only the auto-inheritance bookkeeping bit in the returned
        /// copies. The original's own descriptor must still match exactly.
        static func equivalentInSameFolder(_ original: HANDLE, _ installed: HANDLE) throws -> Bool {
            func resolved(_ file: HANDLE) throws -> Data {
                var descriptor: PSECURITY_DESCRIPTOR?
                let parts = DWORD(DACL_SECURITY_INFORMATION | OWNER_SECURITY_INFORMATION | GROUP_SECURITY_INFORMATION)
                let code = GetSecurityInfo(file, SE_FILE_OBJECT, parts, nil, nil, nil, nil, &descriptor)
                guard code == DWORD(ERROR_SUCCESS), let descriptor else { throw WindowsFileCalls.failure(code) }
                defer { LocalFree(descriptor) }
                guard SetSecurityDescriptorControl(descriptor, SECURITY_DESCRIPTOR_CONTROL(SE_DACL_AUTO_INHERITED), 0) else {
                    throw WindowsFileCalls.failure()
                }
                let size = GetSecurityDescriptorLength(descriptor)
                guard size > 0 else { throw WindowsFileCalls.failure() }
                return Data(bytes: descriptor, count: Int(size))
            }
            return try resolved(original) == resolved(installed)
        }
    }

    /// Check inheritance at the owner's path. A held original must still
    /// have that exact descriptor after moving to the transaction directory.
    static func verify(_ file: HANDLE, at url: URL, against saved: HANDLE, at snapshot: URL,
                       originalAccess: Access? = nil) throws {
        let marked = try inspect(file, at: url.path, savingDownload: true, inOriginalFolder: originalAccess == nil)
        let a = try WindowsRemoval.Revision(file), b = try WindowsRemoval.Revision(saved)
        guard a.created == b.created, a.modified == b.modified, (a.attributes ^ b.attributes) & preserved == 0,
              try WindowsDownload.equal(url, file, snapshot, saved, marked: marked) else {
            throw WorkspaceFileError.conflict([url.path])
        }
        if let originalAccess, try Access(file) != originalAccess { throw WorkspaceFileError.conflict([url.path]) }
    }

    /// Write timestamps only after the last byte. A new replacement for a
    /// still-existing file continues to take its attributes from ReplaceFileW.
    static func transfer(from source: HANDLE, to target: HANDLE, includeOwnerFlags: Bool, attributesFrom latest: HANDLE? = nil) throws {
        var info = FILE_BASIC_INFO()
        let size = DWORD(MemoryLayout<FILE_BASIC_INFO>.size)
        guard GetFileInformationByHandleEx(source, FileBasicInfo, &info, size) else { throw WindowsFileCalls.failure() }
        info.ChangeTime = LARGE_INTEGER()
        info.LastAccessTime = LARGE_INTEGER()
        if let latest { info.FileAttributes = try WindowsRemoval.Revision(latest).attributes }
        info.FileAttributes &= includeOwnerFlags ? ordinary | extra : ordinary
        if info.FileAttributes == 0 { info.FileAttributes = DWORD(FILE_ATTRIBUTE_NORMAL) }
        guard SetFileInformationByHandle(target, FileBasicInfo, &info, size) else { throw WindowsFileCalls.failure() }
        guard try (WindowsRemoval.Revision(target).attributes ^ info.FileAttributes) & preserved == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// CopyFileW can lose NOT_CONTENT_INDEXED as well as the creation time.
    /// Preserve unrelated attributes on the copy, including read-only.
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
        let from = try WindowsRemoval.Revision(before).attributes
        let to = try WindowsRemoval.Revision(after).attributes
        if (from ^ to) & extra != 0 {
            var attributes = FILE_BASIC_INFO()
            attributes.FileAttributes = (to & ~(extra | DWORD(FILE_ATTRIBUTE_NORMAL))) | (from & extra)
            if attributes.FileAttributes == 0 { attributes.FileAttributes = DWORD(FILE_ATTRIBUTE_NORMAL) }
            guard SetFileInformationByHandle(after, FileBasicInfo, &attributes, DWORD(MemoryLayout<FILE_BASIC_INFO>.size)),
                  try (WindowsRemoval.Revision(after).attributes ^ from) & extra == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        var created = FILETIME(), modified = FILETIME()
        guard GetFileTime(before, &created, nil, &modified), SetFileTime(after, &created, nil, &modified) else {
            throw WindowsFileCalls.failure()
        }
    }

    static func restoreWriteTime(from snapshot: HANDLE, to installed: HANDLE) throws {
        var modified = FILETIME(), actual = FILETIME()
        guard GetFileTime(snapshot, nil, nil, &modified), SetFileTime(installed, nil, nil, &modified),
              GetFileTime(installed, nil, nil, &actual) else { throw WindowsFileCalls.failure() }
        guard CompareFileTime(&actual, &modified) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
#endif
