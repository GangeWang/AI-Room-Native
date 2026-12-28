#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK

/// The owner opens the returned command file after the host replies. Never rely
/// on TEMP being private or reuse a file from an earlier sign-in.
enum WindowsLoginScript {
    // A shared TEMP may grant delete-child on the parent even though the new
    // folder's protected ACL denies everyone else access. Keep exactly one
    // no-delete-sharing handle to our own process folder until the host exits.
    private final class LoginFolderLease: @unchecked Sendable {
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

    private static let lease = LoginFolderLease()

    private static func failure(_ code: DWORD = GetLastError()) -> NSError {
        NSError(domain: "Win32", code: Int(code))
    }

    private static func account() throws -> String {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { throw failure() }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { throw failure() }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        guard GetTokenInformation(token, TokenUser, memory, size, &size) else { throw failure() }
        var text: LPWSTR?
        guard ConvertSidToStringSidW(memory.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &text), let text else {
            throw failure()
        }
        defer { LocalFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }

    private static var parts: DWORD { DWORD(OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION) }

    /// Compare the owner and the entire DACL using Windows' own canonical spellings.
    private static func permissions(_ descriptor: PSECURITY_DESCRIPTOR) throws -> String {
        var text: LPWSTR?
        guard ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, DWORD(SDDL_REVISION_1), parts,
                                                                   &text, nil), let text else { throw failure() }
        defer { LocalFree(text) }
        // AI only reports whether Windows computed inherited permissions. P
        // (protected) and every actual entry must still match.
        return String(decodingCString: text, as: UTF16.self).replacingOccurrences(of: "D:PAI(", with: "D:P(")
    }

    private static func check(_ handle: HANDLE, expected: String) throws {
        var descriptor: PSECURITY_DESCRIPTOR?
        let code = GetSecurityInfo(handle, SE_FILE_OBJECT, parts, nil, nil, nil, nil, &descriptor)
        guard code == ERROR_SUCCESS, let descriptor else { throw failure(code) }
        defer { LocalFree(descriptor) }
        guard try permissions(descriptor) == expected else { throw CocoaError(.fileWriteNoPermission) }
    }

    /// Hold every name until publication. A junction must be rejected even
    /// when it occurs above the login folder, before any child is created.
    private static func pin(_ path: String, expected: String? = nil) throws -> HANDLE {
        let raw = path.withCString(encodedAs: UTF16.self) {
            let access = DWORD(FILE_LIST_DIRECTORY) | DWORD(FILE_READ_ATTRIBUTES) | (expected == nil ? 0 : DWORD(READ_CONTROL))
            return CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING),
                               DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let raw, raw != INVALID_HANDLE_VALUE else { throw failure() }
        do {
            var entry = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(raw, &entry) else { throw failure() }
            guard entry.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)
                    == DWORD(FILE_ATTRIBUTE_DIRECTORY) else { throw CocoaError(.fileWriteNoPermission) }
            if let expected { try check(raw, expected: expected) }
            return raw
        } catch {
            CloseHandle(raw)
            throw error
        }
    }

    static func write(_ file: LoginFile, in folder: URL, request: Foundation.UUID = Foundation.UUID()) throws -> URL {
        let rules = PathRules.windows
        guard let (drive, names) = rules.rooted(folder.path), !drive.hasPrefix("//"), !names.isEmpty,
              names.allSatisfy(rules.isPlainName), rules.isPlainName(file.name) else { throw CocoaError(.fileWriteInvalidFileName) }

        let user = try account()
        var descriptor: PSECURITY_DESCRIPTOR?
        guard "O:\(user)D:P(A;;FA;;;\(user))".withCString(encodedAs: UTF16.self, {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }), let descriptor else { throw failure() }
        defer { LocalFree(descriptor) }
        let expected = try permissions(descriptor)
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                           lpSecurityDescriptor: descriptor, bInheritHandle: false)
        var pinned: [HANDLE] = []
        defer { for directory in pinned.reversed() { CloseHandle(directory) } }
        var path = "\\\\?\\" + rules.native(drive)
        pinned.append(try pin(path))
        for name in names.dropLast() {
            path += name
            pinned.append(try pin(path))
            path += "\\"
        }
        // Only the login root can already exist, and only with the same
        // protected ACL. Do not repair permissions on a pre-existing object.
        let privateFolder = folder.appendingPathComponent(request.uuidString, isDirectory: true)
        for (name, reusable) in [(folder.lastPathComponent, true), (request.uuidString, false)] {
            path += name
            try path.withCString(encodedAs: UTF16.self) {
                if !CreateDirectoryW($0, &security) {
                    let code = GetLastError()
                    guard reusable && code == ERROR_ALREADY_EXISTS else { throw failure(code) }
                }
            }
            let directory = try pin(path, expected: expected)
            let isDefaultRoot = reusable && rules.isSame(folder.path, LoginScript.defaultFolder.path)
            if !isDefaultRoot || !lease.take(directory) { pinned.append(directory) }
            path += "\\"
        }
        let script = privateFolder.appendingPathComponent(file.name, isDirectory: false)
        let output = (path + file.name).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE) | DWORD(READ_CONTROL), 0, &security, DWORD(CREATE_NEW),
                        DWORD(FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let output, output != INVALID_HANDLE_VALUE else { throw failure() }
        defer { CloseHandle(output) }
        try check(output, expected: expected)
        try Data(file.contents.utf8).withUnsafeBytes { buffer in
            var count: DWORD = 0
            guard WriteFile(output, buffer.baseAddress, DWORD(buffer.count), &count, nil),
                  count == buffer.count, FlushFileBuffers(output) else { throw failure() }
        }
        return script
    }
}
#endif
