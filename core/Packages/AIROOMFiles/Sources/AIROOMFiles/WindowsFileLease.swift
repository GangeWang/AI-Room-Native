#if os(Windows)
import Foundation
import WinSDK

/// A small file that one open handle owns. A second taker is refused at once,
/// also inside this process, and the kernel lets go when the process ends in
/// any way. Nobody has to interpret a process number or an age.
public final class WindowsFileLease {
    private var handle: HANDLE?

    /// Creates the file or takes it over. A sharing violation means that
    /// somebody else has it. Child processes do not inherit the handle.
    public init(_ file: URL) throws {
        // Others may read the record. Nobody may change, rename or delete it.
        let access = DWORD(GENERIC_READ) | DWORD(DELETE), share = DWORD(FILE_SHARE_READ)
        do {
            handle = try Self.open(file, access: access | DWORD(GENERIC_WRITE), share: share, creation: DWORD(OPEN_ALWAYS))
        } catch where WindowsRecycleFiles.failure(error) == .denied {
            // Somebody marked it read-only. Its record is still good and the file
            // can still be removed. Only a new record cannot be written.
            handle = try Self.open(file, access: access, share: share, creation: DWORD(OPEN_EXISTING))
        }
    }

    deinit { close() }

    private static func open(_ file: URL, access: DWORD, share: DWORD, creation: DWORD) throws -> HANDLE {
        guard let path = try WindowsLandingPath.extended(file) else { throw WindowsRecycleFiles.Failure.unsafe }
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, share, nil, creation, DWORD(FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        var info = BY_HANDLE_FILE_INFORMATION()
        let forbidden = DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE | FILE_ATTRIBUTE_REPARSE_POINT)
        guard GetFileType(handle) == FILE_TYPE_DISK, GetFileInformationByHandle(handle, &info),
              info.dwFileAttributes & forbidden == 0, info.nNumberOfLinks <= 1 else {
            CloseHandle(handle)
            throw WindowsRecycleFiles.Failure.unsafe
        }
        // Its owner removed it while it was being opened.
        guard info.nNumberOfLinks == 1 else {
            CloseHandle(handle)
            throw WindowsRecycleFiles.Failure.missing
        }
        return handle
    }

    private static func read(_ handle: HANDLE, limit: Int) throws -> Data {
        var data = Data(count: limit + 1), count: DWORD = 0
        try data.withUnsafeMutableBytes {
            guard ReadFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) else { throw WindowsFileCalls.failure() }
        }
        return Data(data.prefix(Int(count)))
    }

    public enum Look: Equatable, Sendable {
        case none, held, free(Data)
    }

    /// Whether somebody has the lease, and its record when nobody does. Never
    /// creates or changes the file.
    public static func look(_ file: URL, limit: Int) throws -> Look {
        func reader(_ share: Int32) throws -> HANDLE {
            try open(file, access: DWORD(GENERIC_READ), share: DWORD(share), creation: DWORD(OPEN_EXISTING))
        }
        do {
            do {
                // Nobody can write or take it while this is open, so the record
                // is whole. That also refuses a taker for this one moment.
                let handle = try reader(FILE_SHARE_READ)
                defer { CloseHandle(handle) }
                return .free(try read(handle, limit: limit))
            } catch where WindowsRecycleFiles.failure(error) == .busy {
                // An owner lets others read. Anybody who does not is not one.
                CloseHandle(try reader(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE))
                return .held
            }
        } catch where WindowsRecycleFiles.failure(error) == .missing { return .none }
    }

    public func close() {
        if let handle { CloseHandle(handle) }
        handle = nil
    }

    private func start() throws -> HANDLE {
        guard let handle else { throw WindowsRecycleFiles.Failure.unavailable }
        guard SetFilePointerEx(handle, LARGE_INTEGER(), nil, DWORD(FILE_BEGIN)) else { throw WindowsFileCalls.failure() }
        return handle
    }

    /// At most `limit` bytes and one more, so that a longer file is noticed.
    public func read(limit: Int) throws -> Data { try Self.read(start(), limit: limit) }

    /// An interruption leaves the whole record or an empty file. The record is
    /// on the disk before this returns.
    public func write(_ data: Data) throws {
        let handle = try start()
        var count: DWORD = 0
        guard SetEndOfFile(handle), data.withUnsafeBytes({ WriteFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }),
              count == data.count, FlushFileBuffers(handle) else { throw WindowsFileCalls.failure() }
    }

    /// The name is free when this returns, even while somebody still reads the file.
    public func remove() throws {
        guard let handle else { throw WindowsRecycleFiles.Failure.unavailable }
        try WindowsRemoval.unlinkCopy(handle)
        close()
    }
}
#endif
