#if os(Windows)
import Foundation
import WinSDK

/// Use real sharing errors for test-owned NTFS files. No ACL changes.
enum WindowsFileFixture {
    static let sharingViolation = Int(ERROR_SHARING_VIOLATION)

    static func denyDeletion(of url: URL) throws -> () -> Void {
        let handle = try open(url, share: DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE))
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

    /// The last name of the 8.3 spelling, or the long name when the volume makes none.
    static func shortName(of url: URL) -> String? {
        url.path.withCString(encodedAs: UTF16.self) { path in
            var buffer = [WCHAR](repeating: 0, count: 1_024)
            let count = GetShortPathNameW(path, &buffer, DWORD(buffer.count))
            guard count > 0, count < buffer.count else { return nil }
            return String(decoding: buffer.prefix(Int(count)), as: UTF16.self).split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init)
        }
    }

    /// For this process only. The test puts the old value back.
    static func setEnvironment(_ name: String, _ value: String?) {
        name.withCString(encodedAs: UTF16.self) { name in
            if let value { _ = value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) } }
            else { _ = SetEnvironmentVariableW(name, nil) }
        }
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
