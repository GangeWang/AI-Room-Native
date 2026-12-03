import Foundation
import XCTest

final class ArchitectureBudgetTests: XCTestCase {
    private static let defaultLineLimit = 800

    // Temporary exceptions. Lower these as each file is split and remove the
    // exception once the file fits the default limit.
    private static let temporaryLineLimits = [
        "AIROOMNative/WorkbenchModel.swift": 3_819,
        "AIROOMNative/MembersView.swift": 835,
    ]

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AIROOMNativeTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .appendingPathComponent("Sources", isDirectory: true)
    }

    func testSourceFilesStayWithinLineBudgets() throws {
        var checked: Set<String> = []
        for file in try swiftFiles(in: sources) {
            let relativePath = String(file.path.dropFirst(sources.path.count + 1))
            checked.insert(relativePath)
            let contents = try String(contentsOf: file, encoding: .utf8)
            let lines = contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let lineCount = lines.last?.isEmpty == true ? lines.count - 1 : lines.count
            let limit = Self.temporaryLineLimits[relativePath] ?? Self.defaultLineLimit
            XCTAssertLessThanOrEqual(lineCount, limit, "\(relativePath) has \(lineCount) lines (limit: \(limit)).")
        }
        for relativePath in Self.temporaryLineLimits.keys.sorted() {
            XCTAssertTrue(checked.contains(relativePath), "Remove the obsolete line limit for \(relativePath).")
        }
    }

    func testCoreSourcesDoNotImportUIFrameworks() throws {
        let core = sources.appendingPathComponent("AIROOMCore", isDirectory: true)
        let forbiddenImport = try NSRegularExpression(
            pattern: #"^[ \t]*(?:@\w+[ \t]+)*(?:(?:public|package|internal|fileprivate|private)[ \t]+)?import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?(?:SwiftUI|AppKit)\b"#
        )
        for file in try swiftFiles(in: core) {
            let contents = try String(contentsOf: file, encoding: .utf8)
            for (offset, sourceLine) in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                let line = String(sourceLine)
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                XCTAssertNil(forbiddenImport.firstMatch(in: line, range: range),
                             "\(file.lastPathComponent):\(offset + 1) imports a UI framework.")
            }
        }
    }

    private func swiftFiles(in directory: URL) throws -> [URL] {
        var enumerationError: Error?
        let entries = try XCTUnwrap(FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) { _, error in
            enumerationError = error
            return false
        }, "Cannot enumerate \(directory.path).")
        var files: [URL] = []
        for case let file as URL in entries where file.pathExtension == "swift" {
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                files.append(file)
            }
        }
        if let enumerationError { throw enumerationError }
        XCTAssertFalse(files.isEmpty, "No Swift sources found in \(directory.path).")
        return files.sorted { $0.path < $1.path }
    }
}
