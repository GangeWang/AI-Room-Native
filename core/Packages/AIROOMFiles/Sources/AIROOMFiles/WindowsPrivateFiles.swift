#if os(Windows)
import Foundation
import WinSDK

/// Creates a fresh, owner-only directory per request. Only the designated
/// root stays pinned between requests, until the caller releases this store.
public final class WindowsPrivateFiles: Sendable {
    // A shared TEMP may allow deleting children even when a child's ACL is
    // protected. Keep one handle without delete sharing across concurrent writes.
    private final class RootLease: @unchecked Sendable {
        private let lock = NSLock()
        private var handle: HANDLE?

        func take(_ directory: HANDLE) -> Bool {
            lock.withLock {
                guard handle == nil else { return false }
                handle = directory
                return true
            }
        }

        deinit { if let handle { CloseHandle(handle) } }
    }

    private let retainedRoot: URL
    private let lease = RootLease()

    public init(retaining root: URL) {
        retainedRoot = root
    }

    private static func account() throws -> String {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { throw WindowsFileCalls.failure() }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { throw WindowsFileCalls.failure() }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        guard GetTokenInformation(token, TokenUser, memory, size, &size) else { throw WindowsFileCalls.failure() }
        var text: LPWSTR?
        guard ConvertSidToStringSidW(memory.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &text), let text else {
            throw WindowsFileCalls.failure()
        }
        defer { LocalFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }

    private static var parts: DWORD { DWORD(OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION) }

    /// Compare the owner and the entire DACL using Windows' own canonical spellings.
    private static func permissions(_ descriptor: PSECURITY_DESCRIPTOR) throws -> String {
        var text: LPWSTR?
        guard ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, DWORD(SDDL_REVISION_1), parts,
                                                                   &text, nil), let text else { throw WindowsFileCalls.failure() }
        defer { LocalFree(text) }
        // AI only reports whether Windows computed inherited permissions. P
        // (protected) and every actual entry must still match.
        return String(decodingCString: text, as: UTF16.self).replacingOccurrences(of: "D:PAI(", with: "D:P(")
    }

    private static func check(_ handle: HANDLE, expected: String) throws {
        var descriptor: PSECURITY_DESCRIPTOR?
        let code = GetSecurityInfo(handle, SE_FILE_OBJECT, parts, nil, nil, nil, nil, &descriptor)
        guard code == ERROR_SUCCESS, let descriptor else { throw WindowsFileCalls.failure(code) }
        defer { LocalFree(descriptor) }
        guard try permissions(descriptor) == expected else { throw CocoaError(.fileWriteNoPermission) }
    }

    /// Hold every name until publication. A junction must be rejected even
    /// when it occurs above the private folder, before any child is created.
    private static func pin(_ path: String, expected: String? = nil) throws -> HANDLE {
        let raw = path.withCString(encodedAs: UTF16.self) {
            let access = DWORD(FILE_LIST_DIRECTORY) | DWORD(FILE_READ_ATTRIBUTES) | (expected == nil ? 0 : DWORD(READ_CONTROL))
            return CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING),
                               DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let raw, raw != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        do {
            var entry = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(raw, &entry) else { throw WindowsFileCalls.failure() }
            guard entry.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)
                    == DWORD(FILE_ATTRIBUTE_DIRECTORY) else { throw CocoaError(.fileWriteNoPermission) }
            if let expected { try check(raw, expected: expected) }
            return raw
        } catch {
            CloseHandle(raw)
            throw error
        }
    }

    /// The root may be reused only if its permissions match. A request is
    /// single-use even when the new file would have a different name.
    public func write(_ data: Data, named fileName: String, in folder: URL, request: Foundation.UUID) throws -> URL {
        let rules = PathRules.windows
        guard folder.isFileURL, let (drive, names) = rules.rooted(folder.path), !drive.hasPrefix("//"), !names.isEmpty,
              names.allSatisfy(rules.isPlainName), rules.isPlainName(fileName) else { throw CocoaError(.fileWriteInvalidFileName) }
        return try write(data, named: fileName, in: folder, request: request, drive: drive, volume: nil, below: names)
    }

    /// Only the recycle service can supply a mounted prefix. Its handles
    /// remain live until the private receipt has been flushed.
    func write(_ data: Data, named fileName: String, in folder: URL, request: Foundation.UUID,
               volume: WindowsRecycleFiles.MountedRoot, below parts: [String]) throws -> URL {
        let rules = PathRules.windows
        guard !parts.isEmpty, parts.allSatisfy(rules.isPlainName), rules.isPlainName(fileName),
              parts.last?.utf16.elementsEqual(folder.lastPathComponent.utf16) == true else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return try write(data, named: fileName, in: folder, request: request, drive: nil, volume: volume, below: parts)
    }

    private func write(_ data: Data, named fileName: String, in folder: URL, request: Foundation.UUID,
                       drive: String?, volume: WindowsRecycleFiles.MountedRoot?, below names: [String]) throws -> URL {
        let rules = PathRules.windows
        guard let length = DWORD(exactly: data.count) else { throw WindowsFileCalls.failure(DWORD(ERROR_FILE_TOO_LARGE)) }
        let user = try Self.account()
        var descriptor: PSECURITY_DESCRIPTOR?
        guard "O:\(user)D:P(A;;FA;;;\(user))".withCString(encodedAs: UTF16.self, {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }), let descriptor else { throw WindowsFileCalls.failure() }
        defer { LocalFree(descriptor) }
        let expected = try Self.permissions(descriptor)
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                           lpSecurityDescriptor: descriptor, bInheritHandle: false)
        var pinned: [HANDLE] = []
        defer { for directory in pinned.reversed() { CloseHandle(directory) } }
        var path: String
        if let volume { path = volume.path }
        else if let drive {
            path = "\\\\?\\" + rules.native(drive)
            pinned.append(try Self.pin(path))
        } else { throw CocoaError(.fileWriteInvalidFileName) }
        for name in names.dropLast() {
            path += name
            pinned.append(try Self.pin(path))
            path += "\\"
        }
        // Only the root can already exist, and only with the same
        // protected ACL. Do not repair permissions on a pre-existing object.
        let privateFolder = folder.appendingPathComponent(request.uuidString, isDirectory: true)
        for (name, reusable) in [(folder.lastPathComponent, true), (request.uuidString, false)] {
            path += name
            try path.withCString(encodedAs: UTF16.self) {
                if !CreateDirectoryW($0, &security) {
                    let code = GetLastError()
                    guard reusable && code == ERROR_ALREADY_EXISTS else { throw WindowsFileCalls.failure(code) }
                }
            }
            let directory = try Self.pin(path, expected: expected)
            let keepRoot = reusable && rules.isSame(folder.path, retainedRoot.path)
            if !keepRoot || !lease.take(directory) { pinned.append(directory) }
            path += "\\"
        }
        let destination = privateFolder.appendingPathComponent(fileName, isDirectory: false)
        let output = (path + fileName).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE) | DWORD(READ_CONTROL), 0, &security, DWORD(CREATE_NEW),
                        DWORD(FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let output, output != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        defer { CloseHandle(output) }
        try Self.check(output, expected: expected)
        try data.withUnsafeBytes { buffer in
            var count: DWORD = 0
            guard WriteFile(output, buffer.baseAddress, length, &count, nil),
                  count == length, FlushFileBuffers(output) else { throw WindowsFileCalls.failure() }
        }
        return destination
    }
}
#endif
