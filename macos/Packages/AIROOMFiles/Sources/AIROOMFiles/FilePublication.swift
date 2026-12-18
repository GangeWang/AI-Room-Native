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
        guard source.isFileURL, target.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        // URL.path can spell both a NUL and a literal "%00" as "%00".
        // Check before decoding so we never publish to the other filename.
        // Some Foundation versions instead return an empty file URL.
        guard !source.path.isEmpty, !target.path.isEmpty,
              !source.absoluteURL.path(percentEncoded: true).contains("%00"),
              !target.absoluteURL.path(percentEncoded: true).contains("%00") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        #if os(Windows)
        // MoveFileExW does not copy across volumes unless MOVEFILE_COPY_ALLOWED is set.
        try source.path.withCString(encodedAs: UTF16.self) { from in
            try target.path.withCString(encodedAs: UTF16.self) { to in
                guard MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING)) else {
                    throw NSError(domain: "Win32", code: Int(GetLastError()))
                }
            }
        }
        #else
        guard rename(source.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        #endif
    }
}
