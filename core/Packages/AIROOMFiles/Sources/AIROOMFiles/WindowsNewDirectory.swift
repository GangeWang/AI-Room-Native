#if os(Windows)
import Foundation
import WinSDK

/// A folder from the moment it is made. Making it and holding it is one call, so
/// its identity is never read back from a path that could lead to another folder
/// by then. While this is open nobody else can rename, replace or remove it.
///
/// Until `keep` the folder exists only for as long as this does: Windows removes
/// it with the last handle, also when the process is killed.
public final class WindowsNewDirectory {
    public let stamp: WindowsRecycleFiles.Stamp
    private var handle: HANDLE?

    public init(_ directory: URL) throws {
        guard let path = try WindowsLandingPath.extended(directory) else { throw WindowsRecycleFiles.Failure.unsafe }
        // With exactly these three, CREATE_NEW makes a folder instead of a file. It has the
        // rights that CreateDirectory gives: those the parent hands down.
        let folder = DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_POSIX_SEMANTICS)
        let made = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil,
                        DWORD(CREATE_NEW), folder | DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_DELETE_ON_CLOSE), nil)
        }
        guard let made, made != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        do {
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(made, &info) else { throw WindowsFileCalls.failure() }
            stamp = try WindowsRecycleFiles.Stamp(made, attributes: info.dwFileAttributes)
            guard stamp.directory else { throw WindowsRecycleFiles.Failure.unsafe }
            handle = made
        } catch {
            CloseHandle(made)
            throw error
        }
    }

    deinit { close() }

    /// Never replaces what is there. The folder stays held under its new name.
    public func move(to destination: URL) throws {
        guard let handle else { throw WindowsRecycleFiles.Failure.unavailable }
        try WindowsRemoval.move(handle, to: destination)
    }

    /// From here on the folder outlives this.
    public func keep() throws {
        guard let handle else { throw WindowsRecycleFiles.Failure.unavailable }
        try WindowsRemoval.keepAfterClosing(handle)
    }

    public func close() {
        if let handle { CloseHandle(handle) }
        handle = nil
    }
}
#endif
