#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK

/// Win32 operations on test-owned files and directories.
enum WindowsFileFixture {
    static let sharingViolation = Int(ERROR_SHARING_VIOLATION)

    /// A directory watcher may share every operation while still preventing
    /// a parent directory rename. This passes the recycle preflight.
    static func watchFolder(_ folder: URL) throws -> () -> Void {
        let handle = native(folder).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return { CloseHandle(handle) }
    }

    /// Foundation treats a colon specially. Exercise the actual second stream.
    static func sampleStream(_ file: URL, write: Bool = false) throws -> UInt8 {
        let name = PathRules.windows.native(file.path) + ":sample"
        let raw = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, write ? DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ), 0, nil,
                        write ? DWORD(CREATE_NEW) : DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let raw, raw != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { CloseHandle(raw) }
        var byte: UInt8 = write ? 42 : 0
        var count: DWORD = 0
        let ok = write ? WriteFile(raw, &byte, 1, &count, nil) : ReadFile(raw, &byte, 1, &count, nil)
        guard ok, count == 1 else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return byte
    }

    static func denyDeletion(of url: URL) throws -> () -> Void {
        let handle = try open(url, share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE))
        return { CloseHandle(handle) }
    }

    /// A reader such as an indexer can stay open while a name is removed.
    static func sharingReader(of url: URL) throws -> () -> Void {
        let handle = try open(url, share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE))
        return { CloseHandle(handle) }
    }

    static func denyReading(of url: URL) throws -> () -> Void {
        // Deny byte reads, including from other handles in this process.
        let handle = try open(url, share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE))
        var offset = OVERLAPPED()
        guard LockFileEx(handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY), 0, 1, 0, &offset) else {
            let error = GetLastError()
            CloseHandle(handle)
            throw NSError(domain: "Win32", code: Int(error))
        }
        return {
            UnlockFileEx(handle, 0, 1, 0, &offset)
            CloseHandle(handle)
        }
    }

    /// A link to a folder that needs no privilege, unlike a symbolic link.
    /// The target may be missing; a relative one starts at the link's own folder.
    static func junction(at link: URL, to target: URL) throws {
        func native(_ url: URL) -> String { url.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:/Windows/System32/cmd.exe")
        process.arguments = ["/d", "/c", "mklink", "/J", native(link), native(target)]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// A temporary SUBST-style drive for a test directory, with no shell or
    /// permanent mount. Only remove the exact mapping created by this test.
    static func withDriveRoot(of folder: URL, _ body: (URL) async throws -> Void) async throws {
        let assigned = GetLogicalDrives()
        guard assigned != 0, let (drive, parts) = PathRules.windows.rooted(folder.path),
              !drive.hasPrefix("//"), !parts.isEmpty, parts.allSatisfy(PathRules.windows.isPlainName)
        else { throw CocoaError(.fileReadInvalidFileName) }
        func target(_ name: String) throws -> String? {
            var buffer = [WCHAR](repeating: 0, count: 32_768)
            return try name.withCString(encodedAs: UTF16.self) { device in
                let count = QueryDosDeviceW(device, &buffer, DWORD(buffer.count))
                if count == 0 {
                    let code = GetLastError()
                    if code == ERROR_FILE_NOT_FOUND { return nil }
                    throw NSError(domain: "Win32", code: Int(code))
                }
                return String(decoding: buffer.prefix(Int(count)).prefix { $0 != 0 }, as: UTF16.self)
            }
        }
        let unused = (3...25).reversed().filter { assigned & (DWORD(1) << $0) == 0 }
        let letters = unused.compactMap { UnicodeScalar(65 + $0) }.map { String($0) + ":" }
        guard let name = try letters.first(where: { try target($0) == nil }) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let path = "\\??\\" + native(folder)
        func map(removing: Bool) throws {
            var flags = DWORD(DDD_RAW_TARGET_PATH | DDD_NO_BROADCAST_SYSTEM)
            if removing { flags |= DWORD(DDD_REMOVE_DEFINITION | DDD_EXACT_MATCH_ON_REMOVE) }
            try check(name.withCString(encodedAs: UTF16.self) { device in
                path.withCString(encodedAs: UTF16.self) { DefineDosDeviceW(flags, device, $0) }
            })
        }
        try map(removing: false)
        do {
            guard try target(name) == path else { throw CocoaError(.fileReadInvalidFileName) }
            try await body(URL(fileURLWithPath: name + "/", isDirectory: true))
        } catch {
            try map(removing: true)
            throw error
        }
        try map(removing: true)
        guard try target(name) != path else { throw CocoaError(.fileWriteUnknown) }
    }

    /// The last name of the 8.3 spelling, or the long name when the volume makes none.
    static func shortName(of url: URL) -> String? {
        url.path.withCString(encodedAs: UTF16.self) { path in
            var buffer = [WCHAR](repeating: 0, count: 1_024)
            let count = GetShortPathNameW(path, &buffer, DWORD(buffer.count))
            guard count > 0, count < buffer.count else { return nil }
            return String(decoding: buffer.prefix(Int(count)), as: UTF16.self).split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init)
        }
    }

    private static func check(_ succeeded: Bool) throws {
        guard succeeded else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
    }

    private static func native(_ url: URL) -> String { url.path.replacingOccurrences(of: "/", with: "\\") }

    /// Any name NTFS takes, also those that Windows' usual calls would change.
    static func makeFolder(named name: String, in folder: URL) throws {
        try check(("\\\\?\\" + native(folder) + "\\" + name).withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) })
    }

    static func moveFolder(_ folder: URL, to target: URL) throws {
        try check(("\\\\?\\" + native(folder)).withCString(encodedAs: UTF16.self) { from in
            ("\\\\?\\" + native(target)).withCString(encodedAs: UTF16.self) { MoveFileExW(from, $0, 0) }
        })
    }

    static func setAttributes(_ url: URL, readOnly: Bool, hidden: Bool) throws {
        let value = (readOnly ? DWORD(FILE_ATTRIBUTE_READONLY) : 0) | (hidden ? DWORD(FILE_ATTRIBUTE_HIDDEN) : 0)
        try check(native(url).withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, value == 0 ? DWORD(FILE_ATTRIBUTE_NORMAL) : value) })
    }

    static func isHidden(_ url: URL) throws -> Bool {
        let value = native(url).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        try check(value != INVALID_FILE_ATTRIBUTES)
        return value & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0
    }

    private static func securityPath(_ url: URL) throws -> String {
        guard let path = try WindowsLandingPath.extended(url) else { throw CocoaError(.fileReadInvalidFileName) }
        return path
    }

    /// Access rules in Windows' own notation (SDDL).
    static func setRules(_ rules: String, on url: URL) throws {
        var descriptor: PSECURITY_DESCRIPTOR?
        try check(rules.withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        })
        defer { LocalFree(descriptor) }
        try check(securityPath(url).withCString(encodedAs: UTF16.self) { SetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), descriptor) })
    }

    /// Without the note that Windows worked the inherited part out itself (`AI`),
    /// which its own tools add or drop and which grants nothing.
    static func rules(of url: URL) throws -> String {
        let path = try securityPath(url)
        var size: DWORD = 0
        _ = path.withCString(encodedAs: UTF16.self) { GetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), nil, 0, &size) }
        try check(size > 0)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        try check(path.withCString(encodedAs: UTF16.self) { GetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), memory, size, &size) })
        var text: LPWSTR?
        try check(ConvertSecurityDescriptorToStringSecurityDescriptorW(memory, DWORD(SDDL_REVISION_1), DWORD(DACL_SECURITY_INFORMATION), &text, nil))
        defer { LocalFree(text) }
        let value = text.map { String(decodingCString: $0, as: UTF16.self) } ?? ""
        return value.replacingOccurrences(of: "D:PAI(", with: "D:P(").replacingOccurrences(of: "D:AI(", with: "D:(")
    }

    /// Marks an empty folder as OneDrive and other system parts do.
    static func setTag(_ tag: UInt32, on folder: URL) throws {
        let handle = native(folder).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        try check(handle != INVALID_HANDLE_VALUE)
        defer { CloseHandle(handle) }
        // Tag, length of the data, reserved, and four bytes of data.
        var record = withUnsafeBytes(of: tag.littleEndian) { Array($0) } + [4, 0, 0, 0, 0, 0, 0, 0], count: DWORD = 0
        try check(DeviceIoControl(handle, 0x0009_00A4, &record, DWORD(record.count), nil, 0, &count, nil))
    }

    /// For this process only. The test puts the old value back.
    static func setEnvironment(_ name: String, _ value: String?) {
        name.withCString(encodedAs: UTF16.self) { name in
            if let value { _ = value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) } }
            else { _ = SetEnvironmentVariableW(name, nil) }
        }
    }

    /// The seconds this thread has worked itself, in user and kernel mode.
    /// Waiting for a busy computer does not count.
    static func threadTime() throws -> TimeInterval {
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        try check(GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user))
        return [kernel, user].reduce(0) { $0 + Double(UInt64($1.dwHighDateTime) << 32 | UInt64($1.dwLowDateTime)) / 10_000_000 }
    }

    private static func open(_ url: URL, share: DWORD) throws -> HANDLE {
        let handle = url.path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), share, nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard handle != INVALID_HANDLE_VALUE, let handle else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        return handle
    }
}
#endif
