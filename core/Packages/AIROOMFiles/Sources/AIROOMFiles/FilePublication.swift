#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Publish a fully prepared regular file on the same volume. Never remove the
/// destination first, copy across volumes or perform fallible work after the move.
public enum FilePublication {
    public static func publish(_ source: URL, to target: URL) throws {
        // Reject either unsupported scheme before checking names, even for two invalid inputs.
        guard source.isFileURL, target.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let source = try filePath(source), target = try filePath(target)
        #if os(Windows)
        // MoveFileExW does not copy across volumes unless MOVEFILE_COPY_ALLOWED is set.
        guard let from = WindowsLandingPath.extended(source), let to = WindowsLandingPath.extended(target) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try from.withCString(encodedAs: UTF16.self) { from in
            // NTFS remembers a rename before the content of the file. Without this
            // a power cut could leave the new name on a file full of zeros.
            let handle = CreateFileW(from, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING), 0, nil)
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            let flushed = FlushFileBuffers(handle), code = GetLastError()
            CloseHandle(handle)
            guard flushed else { throw WindowsFileCalls.failure(code) }
            try to.withCString(encodedAs: UTF16.self) { to in
                guard MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) else {
                    throw NSError(domain: "Win32", code: Int(GetLastError()))
                }
            }
        }
        #else
        guard rename(source, target) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        #endif
    }
}

// URL.path can spell both a NUL and a literal "%00" as "%00".
// Some Foundation versions instead return an empty file URL.
func filePath(_ url: URL) throws -> String {
    guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
    let path = url.path
    guard !path.isEmpty, !url.absoluteURL.path(percentEncoded: true).contains("%00") else {
        throw CocoaError(.fileWriteInvalidFileName)
    }
    return path
}
