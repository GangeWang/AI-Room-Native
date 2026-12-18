import Foundation
import XCTest
@testable import AIROOMFiles
#if os(Windows)
import WinSDK
#endif

final class WindowsFileIDTests: XCTestCase {
    private let low: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 0x80]
    private let zero = [UInt8](repeating: 0, count: 8)
    private let volume: UInt64 = 0xabcd_1234_0000_0002

    func testAllSixteenBytesAndVolumeParticipateInIdentity() throws {
        let id = try WindowsFileID(volume: volume, bytes: low + [9, 10, 11, 12, 13, 14, 15, 0xff])
        let entry = id.entry(kind: .regular, fileSystem: nil, legacyIndex: 1)
        XCTAssertEqual(entry.number, 0x8007_0605_0403_0201)
        XCTAssertEqual(entry.upperNumber, 0xff0f_0e0d_0c0b_0a09)
        XCTAssertEqual(entry.volume, volume)
        let bytes = low + zero
        let original = try WindowsFileID(volume: volume, bytes: bytes).entry(kind: .regular, fileSystem: nil, legacyIndex: nil)
        for index in bytes.indices {
            var changed = bytes
            changed[index] ^= 0x80
            let other = try WindowsFileID(volume: volume, bytes: changed)
            XCTAssertNotEqual(original, other.entry(kind: .regular, fileSystem: nil, legacyIndex: nil), "byte \(index)")
        }
        let anotherVolume = try WindowsFileID(volume: 2, bytes: bytes)
        XCTAssertNotEqual(original, anotherVolume.entry(kind: .regular, fileSystem: nil, legacyIndex: nil))
    }

    func testCannotInventOrTruncateAnIdentifier() throws {
        for size in [0, 8, 15, 17] {
            XCTAssertThrowsError(try WindowsFileID(volume: volume, bytes: [UInt8](repeating: 0, count: size)))
        }
        let wide = try WindowsFileID(volume: volume, bytes: low + low)
        XCTAssertThrowsError(try wide.projectNumber()) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .featureUnsupported)
        }
        XCTAssertEqual(try WindowsFileID(volume: volume, bytes: low + zero).projectNumber(), 0x8007_0605_0403_0201)
    }

    func testOnlyProvenNTFSDirectoryCanAcceptAnOldNumericMarker() throws {
        let id = try WindowsFileID(volume: volume, bytes: low + zero)
        let wide = try WindowsFileID(volume: volume, bytes: low + low)
        let known = id.entry(kind: .directory, fileSystem: "NTFS", legacyIndex: id.low)
        XCTAssertTrue(known.acceptsLegacyDirectoryNumber)
        for fs in ["ReFS", "exFAT", nil] {
            XCTAssertFalse(id.entry(kind: .directory, fileSystem: fs, legacyIndex: id.low).acceptsLegacyDirectoryNumber)
        }
        XCTAssertFalse(id.entry(kind: .directory, fileSystem: "NTFS", legacyIndex: 1).acceptsLegacyDirectoryNumber)
        XCTAssertFalse(wide.entry(kind: .directory, fileSystem: "NTFS", legacyIndex: id.low).acceptsLegacyDirectoryNumber)
        XCTAssertFalse(id.entry(kind: .regular, fileSystem: "NTFS", legacyIndex: id.low).acceptsLegacyDirectoryNumber)
    }

    #if os(Windows)
    func testRealFileMatchesIndependentFileIdInfoQuery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("native-id-\(UUID())")
        let files = TransactionFiles()
        try files.createPrivateDirectory(root)
        defer { try? files.removeDirectory(root) }
        let file = root.appendingPathComponent("實測.dat")
        try files.writeNew(Data([1, 2, 3]), to: file)
        for item in [root, file] {
            let entry = try XCTUnwrap(files.entry(at: item))
            item.path.withCString(encodedAs: UTF16.self) { name in
                let raw = CreateFileW(name, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                                      nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
                guard raw != INVALID_HANDLE_VALUE, let raw else { return XCTFail("open") }
                defer { CloseHandle(raw) }
                var value = FILE_ID_INFO()
                guard GetFileInformationByHandleEx(raw, FileIdInfo, &value, DWORD(MemoryLayout<FILE_ID_INFO>.size))
                else { return XCTFail("file identity") }
                XCTAssertEqual(entry.volume, value.VolumeSerialNumber)
                var bytes = withUnsafeBytes(of: entry.number.littleEndian) { Array($0) }
                bytes += withUnsafeBytes(of: entry.upperNumber.littleEndian) { Array($0) }
                XCTAssertEqual(bytes, withUnsafeBytes(of: value.FileId) { Array($0) })
                if item == root {
                    let fs = WindowsFileID.fileSystem(of: raw)
                    if let expected = ProcessInfo.processInfo.environment["AIROOM_TEST_FILESYSTEM"] {
                        XCTAssertEqual(fs, expected)
                    }
                    XCTAssertEqual(entry.acceptsLegacyDirectoryNumber, fs == "NTFS")
                }
            }
        }
    }
    #endif
}
