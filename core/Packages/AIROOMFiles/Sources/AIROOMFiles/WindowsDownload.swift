#if os(Windows)
import Foundation
import WinSDK

/// The only named stream a deletion snapshot understands. Open it relative
/// to an already checked file name and verify the volume and full file ID.
/// A missing stream and a present, zero-byte stream are different.
final class WindowsDownload {
    private let handle: HANDLE
    private init(_ handle: HANDLE) { self.handle = handle }
    deinit { CloseHandle(handle) }

    /// FileStreamInfo has a chain of aligned, variable-length, counted names.
    /// Only the unnamed data and, optionally, one complete download mark fit
    /// this format. Refuse unreadable or truncated inventories.
    static func hasOnlyKnownStreams(_ file: HANDLE, path: String, allowDownload: Bool) throws -> Bool {
        let refusal = WindowsOriginalKept(path: path, reason: .streams)
        var storage = [UInt64](repeating: 0, count: 128)
        return try storage.withUnsafeMutableBytes { bytes in
            guard GetFileInformationByHandleEx(file, FileStreamInfo, bytes.baseAddress, DWORD(bytes.count)) else {
                if GetLastError() == ERROR_MORE_DATA { throw refusal }
                throw WindowsOriginalKept(path: path, reason: .inspection)
            }
            guard let header = MemoryLayout<FILE_STREAM_INFO>.offset(of: \.StreamName) else { throw refusal }
            var offset = 0, primary = false, marked = false
            while true {
                guard offset <= bytes.count - header else { throw refusal }
                let next = Int(bytes.load(fromByteOffset: offset, as: DWORD.self))
                let length = Int(bytes.load(fromByteOffset: offset + 4, as: DWORD.self))
                let start = offset + header
                guard length.isMultiple(of: 2), length <= bytes.count - start else { throw refusal }
                let name = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(bytes)[start..<(start + length)]).bindMemory(to: WCHAR.self)
                if !primary, name.elementsEqual("::$DATA".utf16) { primary = true }
                else if allowDownload, !marked, name.elementsEqual(":Zone.Identifier:$DATA".utf16) { marked = true }
                else { throw refusal }
                if next == 0 { break }
                guard next.isMultiple(of: 8), next >= header + length else { throw refusal }
                offset += next
            }
            guard primary else { throw refusal }
            return marked
        }
    }

    static func read(_ url: URL, file: HANDLE) throws -> WindowsDownload? {
        try open(url, file: file, creating: false)
    }

    static func equal(_ url: URL, _ file: HANDLE, _ snapshot: URL, _ saved: HANDLE, marked: Bool) throws -> Bool {
        let frozen = try read(snapshot, file: saved)
        guard marked else { return frozen == nil }
        guard let frozen, let current = try read(url, file: file) else { return false }
        return try current.matches(frozen)
    }

    private static func open(_ url: URL, file: HANDLE, creating: Bool) throws -> WindowsDownload? {
        guard let path = try WindowsLandingPath.extended(url) else { throw WorkspaceFileError.unsafeFile(url.path) }
        let access = DWORD(GENERIC_READ) | (creating ? DWORD(GENERIC_WRITE) : 0)
        let share = creating ? 0 : DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE)
        let raw = (path + ":Zone.Identifier:$DATA").withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, share, nil, creating ? DWORD(CREATE_NEW) : DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let raw, raw != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            if !creating, code == ERROR_FILE_NOT_FOUND { return nil }
            if !creating, code == ERROR_INVALID_NAME {
                var flags: DWORD = 0
                if GetVolumeInformationByHandleW(file, nil, 0, nil, nil, &flags, nil, 0),
                   flags & DWORD(FILE_NAMED_STREAMS) == 0 { return nil }
            }
            throw WindowsFileCalls.failure(code)
        }
        let stream = WindowsDownload(raw)
        let owner = try WindowsFileID(handle: file), target = try WindowsFileID(handle: raw)
        guard owner.volume == target.volume, owner.low == target.low, owner.high == target.high else {
            throw WorkspaceFileError.conflict([url.path])
        }
        return stream
    }

    private func next() throws -> Data {
        var bytes = Data(count: 65_536), count: DWORD = 0
        let ok = bytes.withUnsafeMutableBytes { ReadFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
        guard ok else { throw WindowsFileCalls.failure() }
        bytes.count = Int(count)
        return bytes
    }

    func consume(_ receive: (Data) throws -> Void) throws {
        while true {
            let data = try next()
            if data.isEmpty { return }
            try receive(data)
        }
    }

    func matches(_ other: WindowsDownload) throws -> Bool {
        while true {
            let part = try next()
            guard try other.next() == part else { return false }
            if part.isEmpty { return true }
        }
    }

    func copy(to url: URL, file: HANDLE) throws {
        guard let output = try Self.open(url, file: file, creating: true) else { throw WindowsFileCalls.failure() }
        try consume { data in
            var count: DWORD = 0
            let ok = data.withUnsafeBytes { WriteFile(output.handle, $0.baseAddress, DWORD($0.count), &count, nil) }
            guard ok, count == data.count else { throw WindowsFileCalls.failure() }
        }
        guard FlushFileBuffers(output.handle) else { throw WindowsFileCalls.failure() }
    }
}
#endif
