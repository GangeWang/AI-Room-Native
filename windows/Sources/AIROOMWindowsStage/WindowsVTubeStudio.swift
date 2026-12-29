import AIROOMCore
import AIROOMFiles
import Foundation
import WinSDK

/// Find the Steam build only when the owner asks to open it. Keep discovery
/// separate from the port ordering and approval flow managed by the Core.
struct WindowsVTubeStudio {
    static func launcher() -> VTubeStudioLauncher {
        VTubeStudioLauncher(locate: { installation(in: steamRoots()) },
                            isListening: { port in tryListening(port) },
                            launch: { app in try launch(app) })
    }

    private static func steamRoots() -> [URL] {
        var roots = [URL]()
        let key = #"Software\Valve\Steam"#
        var value = [WCHAR](repeating: 0, count: 32_768)
        var length = DWORD(value.count * MemoryLayout<WCHAR>.stride)
        let code = key.withCString(encodedAs: UTF16.self) { key in
            "SteamPath".withCString(encodedAs: UTF16.self) { name in
                RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_SZ), nil, &value, &length)
            }
        }
        if code == ERROR_SUCCESS, let url = local(String(decoding: value.prefix { $0 != 0 }, as: UTF16.self)) {
            roots.append(url)
        }
        for name in ["ProgramFiles(x86)", "ProgramFiles"] {
            if let path = ProcessInfo.processInfo.environment[name], let root = local(path) {
                roots.append(root.appendingPathComponent("Steam", isDirectory: true))
            }
        }
        return roots
    }

    private static func local(_ path: String) -> URL? {
        let rules = PathRules.windows
        guard let parts = rules.rooted(path), !parts.root.hasPrefix("//"),
              parts.names.allSatisfy(rules.isPlainName) else { return nil }
        let drive = parts.root.replacingOccurrences(of: "/", with: "\\")
        let kind = drive.withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }
        guard kind == DRIVE_FIXED || kind == DRIVE_REMOVABLE else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Only path records from libraryfolders.vdf, never an arbitrary command
    /// or an executable path supplied by an imported archive.
    static func libraries(_ text: String) -> [URL] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard fields.count == 5, fields[0].allSatisfy(\.isWhitespace), fields[1].lowercased() == "path",
                  fields[2].allSatisfy(\.isWhitespace), fields[4].allSatisfy(\.isWhitespace) else { return nil }
            return local(String(fields[3]).replacingOccurrences(of: "\\\\", with: "\\"))
        }
    }

    static func installation(in roots: [URL]) -> URL? {
        var visited = Set<String>()
        for root in roots {
            let config = root.appendingPathComponent("steamapps/libraryfolders.vdf")
            let text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
            for library in [root] + libraries(text) where visited.insert(library.path.lowercased()).inserted {
                let exe = library.appendingPathComponent("steamapps/common/VTube Studio/VTube Studio.exe")
                if (try? TransactionFiles().entry(at: exe)?.kind) == .regular { return exe }
            }
        }
        return nil
    }

    // CreateProcessW accepts an extended executable name but its working
    // directory has a separate limit. Keep the latter's original spelling.
    static func launchPaths(for app: URL) throws -> (executable: String, directory: String) {
        let directory = PathRules.windows.native(app.deletingLastPathComponent().path)
        let path = PathRules.windows.native(app.path)
        if path.utf16.count < 260 { return (path, directory) }
        guard let extended = try WindowsLandingPath.extended(app) else {
            throw VTubeStudioLauncher.Failure.notInstalled
        }
        return (extended, directory)
    }

    static func launchFailure(_ code: DWORD, directory: String) -> VTubeStudioLauncher.Failure {
        // A missing directory can also cause ERROR_DIRECTORY. Only identify
        // the length limit when the supplied folder actually exceeds it.
        let count = directory.utf16.count
        if code == DWORD(ERROR_DIRECTORY), count > 258 {
            return .launchFailed("Win32 \(code) · …\\VTube Studio\\ · UTF-16 \(count) > 258")
        }
        return .launchFailed("Win32 \(code)")
    }

    private static func launch(_ app: URL) throws {
        guard try TransactionFiles().entry(at: app)?.kind == .regular else {
            throw VTubeStudioLauncher.Failure.notInstalled
        }
        var info = STARTUPINFOW()
        info.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var child = PROCESS_INFORMATION()
        let (exe, cwd) = try launchPaths(for: app)
        try exe.withCString(encodedAs: UTF16.self) { binary in
            try cwd.withCString(encodedAs: UTF16.self) { folder in
                // No shell, arguments or inherited pipe handles. VTS owns its
                // own lifetime and remains open when the show finishes.
                guard CreateProcessW(binary, nil, nil, nil, false, 0, nil, folder, &info, &child) else {
                    throw launchFailure(GetLastError(), directory: cwd)
                }
            }
        }
        CloseHandle(child.hThread)
        CloseHandle(child.hProcess)
    }

    static func tryListening(_ port: Int) -> Bool {
        guard (1024...65535).contains(port) else { return false }
        var startup = WSADATA()
        guard WSAStartup(0x0202, &startup) == 0 else { return false }
        defer { WSACleanup() }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd != INVALID_SOCKET else { return false }
        defer { closesocket(fd) }
        var nonblocking: ULONG = 1
        // FIONBIO is a Winsock ioctl macro not imported by Swift.
        guard ioctlsocket(fd, Int32(bitPattern: 0x8004_667e), &nonblocking) == 0 else { return false }
        var addr = sockaddr_in()
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.S_un.S_addr = UInt32(0x7f000001).bigEndian
        let code = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDK.connect(fd, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        if code == 0 { return true }
        guard WSAGetLastError() == WSAEWOULDBLOCK else { return false }
        var wait = WSAPOLLFD(fd: fd, events: Int16(POLLWRNORM), revents: 0)
        guard WSAPoll(&wait, 1, 300) == 1, wait.revents & Int16(POLLWRNORM) != 0 else { return false }
        var failure: Int32 = 0, size = Int32(MemoryLayout<Int32>.size)
        let result = withUnsafeMutableBytes(of: &failure) { bytes in
            getsockopt(fd, SOL_SOCKET, SO_ERROR, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), &size)
        }
        return result == 0 && failure == 0
    }
}
