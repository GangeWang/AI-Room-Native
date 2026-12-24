import AIROOMFiles
import Foundation
import WinSDK

public enum DataFolderError: Error, Equatable {
    /// Another AI Room already works in this folder.
    case inUse
    case unavailable(UInt32)
}

/// One program at a time in a data folder: two would overwrite each other's
/// saves. Windows ends the lock with the process, however it ends.
public final class DataFolderLock {
    private let handle: HANDLE

    public init(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = PathRules.windows.native(root.appendingPathComponent(".airoom-host.lock").path)
        let opened = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_ALWAYS), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            throw code == ERROR_SHARING_VIOLATION ? DataFolderError.inUse : DataFolderError.unavailable(code)
        }
        handle = opened
    }

    deinit { CloseHandle(handle) }
}
