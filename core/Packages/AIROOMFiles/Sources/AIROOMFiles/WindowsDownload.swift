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
        let names = try names(file, path: path)
        guard !names.isEmpty else { return false }
        guard allowDownload, names.count == 1, names[0].utf16.elementsEqual(":Zone.Identifier:$DATA".utf16) else {
            throw WindowsOriginalKept(path: path, reason: .streams)
        }
        return true
    }

    /// Exchange preserves all named streams. A deletion snapshot still
    /// permits only the download mark, checked separately above.
    private static func names(_ file: HANDLE, path: String) throws -> [String] {
        let refusal = WindowsOriginalKept(path: path, reason: .streams)
        var storage = [UInt64](repeating: 0, count: 128)
        return try storage.withUnsafeMutableBytes { bytes in
            guard GetFileInformationByHandleEx(file, FileStreamInfo, bytes.baseAddress, DWORD(bytes.count)) else {
                if GetLastError() == ERROR_MORE_DATA { throw refusal }
                throw WindowsOriginalKept(path: path, reason: .inspection)
            }
            guard let header = MemoryLayout<FILE_STREAM_INFO>.offset(of: \.StreamName) else { throw refusal }
            var offset = 0, primary = false, streams: [String] = []
            while true {
                guard offset <= bytes.count - header else { throw refusal }
                let next = Int(bytes.load(fromByteOffset: offset, as: DWORD.self))
                let length = Int(bytes.load(fromByteOffset: offset + 4, as: DWORD.self))
                let start = offset + header
                guard length.isMultiple(of: 2), length <= bytes.count - start else { throw refusal }
                let name = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(bytes)[start..<(start + length)]).bindMemory(to: WCHAR.self)
                if !primary, name.elementsEqual("::$DATA".utf16) { primary = true }
                else {
                    let text = String(decoding: name, as: UTF16.self)
                    guard text.utf16.elementsEqual(name), text.hasPrefix(":"), text.hasSuffix(":$DATA"),
                          text.utf16.count > 7, !text.contains("/"), !text.contains("\\"), !text.contains("\0"),
                          text.utf16.filter({ $0 == 58 }).count == 2 else { throw refusal }
                    streams.append(text)
                }
                if next == 0 { break }
                guard next.isMultiple(of: 8), next >= header + length else { throw refusal }
                offset += next
            }
            guard primary else { throw refusal }
            return streams
        }
    }

    static func inventory(_ url: URL, file: HANDLE, digest: WorkspacePreparation.StreamDigest?) throws -> [Data: Data] {
        var flags: DWORD = 0
        guard GetVolumeInformationByHandleW(file, nil, 0, nil, nil, &flags, nil, 0) else { throw WindowsFileCalls.failure() }
        guard flags & DWORD(FILE_NAMED_STREAMS) != 0 else { return [:] }
        var result: [Data: Data] = [:]
        for name in try names(file, path: url.path) {
            let key = Data(name.utf8)
            guard result[key] == nil, let stream = try open(url, file: file, creating: false, name: name) else {
                throw WorkspaceFileError.unsafeFile(url.path)
            }
            if let digest { result[key] = try digest { receive in try stream.consume(receive) } }
            else {
                // Direct, in-process edits have no persistent ledger or hashing service.
                var bytes = Data()
                try stream.consume { bytes.append($0) }
                result[key] = bytes
            }
        }
        return result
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

    private static func open(_ url: URL, file: HANDLE, creating: Bool, name: String = ":Zone.Identifier:$DATA") throws -> WindowsDownload? {
        guard let path = try WindowsLandingPath.extended(url) else { throw WorkspaceFileError.unsafeFile(url.path) }
        let access = DWORD(GENERIC_READ) | (creating ? DWORD(GENERIC_WRITE) : 0)
        let share = creating ? 0 : DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE)
        let raw = (path + name).withCString(encodedAs: UTF16.self) {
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
