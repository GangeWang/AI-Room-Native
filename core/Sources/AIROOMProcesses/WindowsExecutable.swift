#if os(Windows)
import Foundation
import WinSDK

/// Native executable names at the process boundary. The execution adapters
/// also build on their own, without the workspace and filesystem packages.
enum WindowsExecutable {
    private static let maximum = 32_768

    /// The running program, not argv[0]. Foundation's Bundle.main can trap
    /// on a long UTF-8 spelling even when the UTF-16 path is quite short.
    static func image(read: (UnsafeMutablePointer<WCHAR>, DWORD) -> DWORD = { GetModuleFileNameW(nil, $0, $1) }) -> URL? {
        var capacity = 260
        while true {
            var buffer = [WCHAR](repeating: 0, count: capacity)
            let count = buffer.withUnsafeMutableBufferPointer { read($0.baseAddress!, DWORD(capacity)) }
            guard count > 0, count <= capacity else { return nil }
            if count < capacity {
                let units = buffer.prefix(Int(count))
                let name = String(decoding: units, as: UTF16.self)
                guard !units.contains(0), name.utf16.elementsEqual(units) else { return nil }
                // Only the OS-provided image can already have a Win32 prefix.
                let path: String
                if name.hasPrefix("\\\\?\\UNC\\") {
                    path = "\\\\" + name.dropFirst(8)
                } else if name.hasPrefix("\\\\?\\") {
                    path = String(name.dropFirst(4))
                } else {
                    path = name
                }
                guard isDrivePath(path) || isSharePath(path) else { return nil }
                return URL(fileURLWithPath: path, isDirectory: false)
            }
            guard capacity < maximum else { return nil }
            capacity = min(capacity * 2, maximum)
        }
    }

    private static func isDrivePath(_ name: String) -> Bool {
        guard let drive = name.unicodeScalars.first, drive.isASCII, drive.properties.isAlphabetic else { return false }
        return name.utf8.dropFirst().starts(with: ":\\".utf8)
    }

    private static func isSharePath(_ name: String) -> Bool {
        name.utf8.starts(with: "\\\\".utf8) && !name.utf8.starts(with: "\\\\?\\".utf8)
            && !name.utf8.starts(with: "\\\\.\\".utf8)
    }

    /// Only lpApplicationName and the executable lookup need extended names.
    /// Keep the ordinary path for argv[0], display and the working directory.
    static func applicationName(_ path: String) -> String? {
        guard !path.isEmpty, !path.utf16.contains(0), isDrivePath(path) || isSharePath(path) else { return nil }
        guard path.utf16.count >= 260 else { return path }
        let share = isSharePath(path)
        let rest = path.unicodeScalars.dropFirst(share ? 2 : 3)
        let names = rest.split(separator: "\\", omittingEmptySubsequences: false)
        // In the extended namespace Win32 no longer normalizes dot segments,
        // trailing spaces or aliases. Do not select a different image.
        guard names.count >= (share ? 3 : 1), names.allSatisfy({
            !$0.isEmpty && $0.last != "." && $0.last != " " && !$0.contains(":")
        }) else { return nil }
        let extended = share ? "\\\\?\\UNC\\" + String(rest) : "\\\\?\\" + path
        return extended.utf16.count < maximum ? extended : nil
    }

    static func isExecutable(_ url: URL) -> Bool {
        let path = url.path.replacingOccurrences(of: "/", with: "\\")
        guard url.isFileURL, !url.absoluteURL.path(percentEncoded: true).contains("%00"),
              let native = applicationName(path) else { return false }
        guard path.utf16.count >= 260 else { return FileManager.default.isExecutableFile(atPath: path) }
        guard ["exe", "com"].contains(url.pathExtension.lowercased()) else { return false }
        let file = native.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let file, file != INVALID_HANDLE_VALUE else { return false }
        defer { CloseHandle(file) }
        return GetFileType(file) == DWORD(FILE_TYPE_DISK)
    }
}
#endif
