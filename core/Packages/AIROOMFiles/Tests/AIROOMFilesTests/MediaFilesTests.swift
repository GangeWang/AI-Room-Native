import Foundation
import XCTest
import AIROOMFiles

final class MediaFilesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(UUID())", isDirectory: true)
    private var file: URL { root.appendingPathComponent("chart.png") }
    private let bytes = Data([1, 2, 3, 4])

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try bytes.write(to: file)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testReferenceAndGeneratedLimitsIncludeTheLastByte() throws {
        XCTAssertEqual(try MediaFiles.readReference(file, maximumBytes: 4), .bytes(bytes))
        XCTAssertEqual(try MediaFiles.readReference(file, maximumBytes: 3), .tooLarge)
        XCTAssertEqual(MediaFiles.readGenerated(file, maximumBytes: 4), .bytes(bytes))
        XCTAssertEqual(MediaFiles.readGenerated(file, maximumBytes: 3), .tooLarge)
        XCTAssertNil(try MediaFiles.readReference(root, maximumBytes: 4))
        XCTAssertNil(MediaFiles.readGenerated(root, maximumBytes: 4))
        try Data().write(to: file)
        XCTAssertNil(MediaFiles.readGenerated(file, maximumBytes: 4))
    }

    func testReusedPickerURLRechecksSizeAfterReplacement() throws {
        let selection = file
        _ = try selection.resourceValues(forKeys: [.fileSizeKey])
        try Data(repeating: 9, count: 8).write(to: selection, options: .atomic)
        XCTAssertEqual(try MediaFiles.readReference(selection, maximumBytes: 4), .tooLarge)
        XCTAssertThrowsError(try MediaFiles.readReference(selection, maximumBytes: .max))
    }

    func testPrivateAttachmentMustBeARegularFileWithinLimit() throws {
        XCTAssertEqual(try MediaFiles.readAttachment(file, maximumBytes: 4), bytes)
        XCTAssertThrowsError(try MediaFiles.readAttachment(file, maximumBytes: 3))
        XCTAssertThrowsError(try MediaFiles.readAttachment(root, maximumBytes: 4))
        #if !os(Windows)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertThrowsError(try MediaFiles.readAttachment(alias, maximumBytes: 4))
        #endif
    }

    func testPageOutputIsExclusiveAndDoesNotOwnTheSource() throws {
        let files = LocalPDFPageFiles(root: root)
        let first = try files.createDirectory()
        let second = try files.createDirectory()
        XCTAssertNotEqual(first, second)
        let page = first.appendingPathComponent("1.jpg")
        try files.writePage(bytes, to: page)
        XCTAssertThrowsError(try files.writePage(Data([9]), to: page))
        XCTAssertEqual(try files.readSource(page), bytes)
        try files.removeDirectory(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(try files.readSource(file), bytes)
    }
}
