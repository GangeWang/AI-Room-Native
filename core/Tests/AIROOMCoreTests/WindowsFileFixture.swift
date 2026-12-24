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
