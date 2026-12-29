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
    private let directory: TransactionFiles.Entry

    /// Preparation and startup can share a lock only for the same directory.
    /// An unsuccessful move may have left a different directory locked.
    package static func acquire(root: URL, reusing held: DataFolderLock?) throws -> DataFolderLock {
        if let held, try TransactionFiles().entry(at: root) == held.directory { return held }
        return try DataFolderLock(root: root)
    }

    public init(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let directory = try TransactionFiles().entry(at: root), directory.kind == .directory else {
            throw DataFolderError.unavailable(DWORD(ERROR_DIRECTORY))
        }
        self.directory = directory
        // The folder may fit MAX_PATH while the lock file itself does not.
        guard let path = try WindowsLandingPath.extended(root.appendingPathComponent(".airoom-host.lock")) else {
            throw DataFolderError.unavailable(DWORD(ERROR_INVALID_NAME))
        }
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
