import Foundation
#if os(Windows)
import WinSDK
#endif

/// FILE_ID_INFO contains a 64-bit volume serial and 16 opaque ID bytes.
/// Keep both halves, including a zero upper half on a volume of unknown type.
struct WindowsFileID: Hashable, Codable {
    let volume: UInt64
    let low: UInt64
    let high: UInt64

    init(volume: UInt64, bytes: [UInt8]) throws {
        guard bytes.count == 16 else { throw CocoaError(.fileReadCorruptFile) }
        self.volume = volume
        low = bytes.prefix(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        high = bytes.suffix(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    /// The existing project deletion receipt has room for one UInt64 only.
    func projectNumber() throws -> UInt64 {
        guard high == 0 else { throw CocoaError(.featureUnsupported) }
        return low
    }

    func entry(kind: TransactionFiles.Entry.Kind, fileSystem: String?, legacyIndex: UInt64?) -> TransactionFiles.Entry {
        // Only an NTFS directory with an exact match can use the old numeric marker.
        if kind == .directory, fileSystem == "NTFS", high == 0, legacyIndex == low {
            return .init(kind: kind, volume: volume, number: low)
        }
        return .init(kind: kind, volume: volume, number: low, upperNumber: high)
    }

    #if os(Windows)
    init(handle: HANDLE) throws {
        var value = FILE_ID_INFO()
        guard GetFileInformationByHandleEx(handle, FileIdInfo, &value, DWORD(MemoryLayout<FILE_ID_INFO>.size)) else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        try self.init(volume: value.VolumeSerialNumber, bytes: withUnsafeBytes(of: value.FileId) { Array($0) })
    }

    static func fileSystem(of handle: HANDLE) -> String? {
        var buffer = [WCHAR](repeating: 0, count: 261)
        let size = DWORD(buffer.count)
        guard GetVolumeInformationByHandleW(handle, nil, 0, nil, nil, nil, &buffer, size) else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
    }
    #endif
}
