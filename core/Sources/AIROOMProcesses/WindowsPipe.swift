#if os(Windows)
import Foundation
import WinSDK

/// Reads and writes on pipes that return with what is there. Foundation waits
/// until the requested count is complete, so a reply would only appear at its end.
package enum WindowsPipe {
    package enum Read { case data(Data), nothingYet, ended }

    /// Only the child's end is ever handed on; ours is not inheritable.
    static func create() throws -> (reading: HANDLE, writing: HANDLE) {
        var reading: HANDLE?, writing: HANDLE?
        guard CreatePipe(&reading, &writing, nil, 65_536), let reading, let writing else {
            throw WindowsProcess.Failure.system("CreatePipe", GetLastError())
        }
        return (reading, writing)
    }

    static func null() throws -> HANDLE {
        let handle = "NUL".withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard handle != INVALID_HANDLE_VALUE, let handle else { throw WindowsProcess.Failure.system("CreateFile", GetLastError()) }
        return handle
    }

    static func file(_ handle: HANDLE, reading: Bool) -> FileHandle {
        FileHandle(fileDescriptor: _open_osfhandle(Int(bitPattern: handle), reading ? _O_RDONLY : 0), closeOnDealloc: true)
    }

    /// Never waits.
    package static func readIfReady(_ handle: FileHandle, limit: Int = 65_536) throws -> Read {
        var available: DWORD = 0
        guard PeekNamedPipe(handle._handle, nil, 0, nil, &available, nil) else {
            let code = GetLastError()
            if code == ERROR_BROKEN_PIPE || code == ERROR_PIPE_NOT_CONNECTED { return .ended }
            throw ProcessOutput.Failure.readFailed
        }
        guard available > 0 else { return .nothingYet }
        let data = try read(handle, limit: min(limit, Int(available)))
        return data.isEmpty ? .ended : .data(data)
    }

    /// Waits for the first bytes and returns them; empty at the end.
    package static func read(_ handle: FileHandle, limit: Int) throws -> Data {
        var bytes = Data(count: limit)
        var count: DWORD = 0
        let succeeded = bytes.withUnsafeMutableBytes { ReadFile(handle._handle, $0.baseAddress, DWORD($0.count), &count, nil) }
        if !succeeded {
            let code = GetLastError()
            guard code == ERROR_BROKEN_PIPE || code == ERROR_PIPE_NOT_CONNECTED || code == ERROR_HANDLE_EOF else { throw ProcessOutput.Failure.readFailed }
            return Data()
        }
        return bytes.prefix(Int(count))
    }
}
#endif
