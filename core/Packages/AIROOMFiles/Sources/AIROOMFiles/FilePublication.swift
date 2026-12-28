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
        #if os(Windows)
        // MoveFileExW does not copy across volumes unless MOVEFILE_COPY_ALLOWED is set.
        guard let from = try WindowsLandingPath.extended(source), let to = try WindowsLandingPath.extended(target) else {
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
        let source = try filePath(source), target = try filePath(target)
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
    #if os(Windows)
    return try windowsFilePath(path)
    #else
    return path
    #endif
}

#if os(Windows)
/// Convert only at the Win32 API boundary. A directory may already need the extended
/// form at 248 UTF-16 units. The adjacent transaction file can be longer than its target.
func windowsFilePath(_ path: String) throws -> String {
    guard path.utf16.count >= 248 else { return path }
    // The extended namespace does not normalize separators, dot segments or aliases.
    // Only accept ordinary absolute drive and UNC names with unambiguous components.
    let normalized = path.replacingOccurrences(of: "\\", with: "/")
    let unc = normalized.hasPrefix("//")
    let rest: String
    if unc {
        rest = String(normalized.dropFirst(2))
        guard !rest.hasPrefix("?/"), !rest.hasPrefix("./"), rest.contains("/") else {
            throw WorkspaceFileError.unsafeFile(path)
        }
    } else {
        guard let drive = normalized.first, drive.isASCII, drive.isLetter, normalized.dropFirst().hasPrefix(":/") else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        rest = String(normalized.dropFirst(3))
    }
    _ = try WorkspaceRoot.pathComponents(rest)
    let native = rest.replacingOccurrences(of: "/", with: "\\")
    return unc ? "\\\\?\\UNC\\" + native : "\\\\?\\" + String(normalized.prefix(2)) + "\\" + native
}
#endif
