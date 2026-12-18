import Foundation
import XCTest

final class ArchitectureBudgetTests: XCTestCase {
    private static let defaultLineLimit = 800
    private static let testLineLimit = 1_200
    private static let workbenchFunctionLimit = 42
    private static let workbenchPublishedLimit = 3
    private static let workbenchPropertyLimit = 28
    private static let instanceProperties = #"(?m)^ {4}(?:(?!(?:class|static)\b)@?\w+(?:\([^\r\n)]*\))?[ \t]+)*var[ \t]+"#

    private var macOS: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AIROOMNativeTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
    }

    private var sources: URL { macOS.appendingPathComponent("Sources", isDirectory: true) }

    private var crypto: URL { macOS.appendingPathComponent("Packages/AIROOMCrypto", isDirectory: true) }

    func testSourceFilesStayWithinLineBudgets() throws {
        for file in try swiftFiles(in: sources) + swiftFiles(in: crypto.appendingPathComponent("Sources")) {
            let relativePath = String(file.path.dropFirst(macOS.path.count + 1))
            let lineCount = try sourceLines(in: file).count
            let limit = Self.defaultLineLimit
            XCTAssertLessThanOrEqual(lineCount, limit, "\(relativePath) has \(lineCount) lines (limit: \(limit)).")
        }
    }

    func testTestFilesStayWithinLineBudget() throws {
        let tests = macOS.appendingPathComponent("Tests", isDirectory: true)
        for file in try swiftFiles(in: tests) + swiftFiles(in: crypto.appendingPathComponent("Tests")) {
            let lineCount = try sourceLines(in: file).count
            XCTAssertLessThanOrEqual(lineCount, Self.testLineLimit, "\(file.path) has \(lineCount) lines (limit: \(Self.testLineLimit)).")
        }
    }

    func testCoreSourcesDoNotImportUIFrameworks() throws {
        try assertCoreExcludes("SwiftUI|AppKit|Combine|PDFKit|AIROOMApplePDF|AIROOMPresentation|AIROOMNative")
    }

    func testCoreUsesThePortableCryptoBoundary() throws {
        try assertCoreExcludes("CryptoKit|Crypto|CommonCrypto|Security|AIROOMAppleStorage")
    }

    private func assertCoreExcludes(_ modules: String) throws {
        let core = sources.appendingPathComponent("AIROOMCore", isDirectory: true)
        let forbiddenImport = try NSRegularExpression(
            pattern: #"^[ \t]*(?:@\w+[ \t]+)*(?:(?:public|package|internal|fileprivate|private)[ \t]+)?import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?(?:\#(modules))\b"#
        )
        for file in try swiftFiles(in: core) {
            for (offset, sourceLine) in try sourceLines(in: file).enumerated() {
                let line = String(sourceLine)
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                XCTAssertNil(forbiddenImport.firstMatch(in: line, range: range),
                             "\(file.lastPathComponent):\(offset + 1) imports a forbidden dependency.")
            }
        }
    }

    /// A source check cannot catch a platform adapter pulled in by a transitive dependency.
    func testCompanionExecutablesDoNotLinkPDFKit() throws {
        let bin = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        for tool in ["airoom-body", "airoom-command"] {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
            process.arguments = ["-L", bin.appendingPathComponent(tool).path]
            process.standardOutput = output
            try process.run()
            let links = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, tool)
            XCTAssertTrue(links.contains("libSystem"), "Missing link information for \(tool)")
            XCTAssertFalse(links.contains("/PDFKit.framework/"), tool)
        }
    }

    func testWorkbenchMembersMatchBaseline() throws {
        let native = sources.appendingPathComponent("AIROOMNative", isDirectory: true)
        // Match top-level WorkbenchModel declarations and extensions. Count
        // declarations indented four spaces inside each section, as in the
        // project's formatting. Local functions and nested types are excluded.
        let sections = try NSRegularExpression(
            pattern: #"(?ms)^(?:@?\w+[ \t]+)*(?:class|extension)[ \t]+WorkbenchModel\b[^{}]*\{(.*?)^\}"#
        )
        let functions = try NSRegularExpression(
            pattern: #"(?m)^ {4}(?:@?\w+(?:\([^\r\n)]*\))?[ \t]+)*func[ \t]+"#
        )
        let published = try NSRegularExpression(
            pattern: #"(?m)^ {4}(?:@\w+(?:\([^\r\n)]*\))?[ \t]+)*@Published\b"#
        )

        let properties = try NSRegularExpression(pattern: Self.instanceProperties)

        var functionCount = 0
        var propertyCount = 0
        var publishedCount = 0
        for file in try swiftFiles(in: native) {
            let contents = try String(contentsOf: file, encoding: .utf8)
            let fileRange = NSRange(contents.startIndex..<contents.endIndex, in: contents)
            for section in sections.matches(in: contents, range: fileRange) {
                let bodyRange = section.range(at: 1)
                functionCount += functions.numberOfMatches(in: contents, range: bodyRange)
                publishedCount += published.numberOfMatches(in: contents, range: bodyRange)
                propertyCount += properties.numberOfMatches(in: contents, range: bodyRange)
            }
        }
        XCTAssertEqual(functionCount, Self.workbenchFunctionLimit,
                       "WorkbenchModel has \(functionCount) functions (baseline: \(Self.workbenchFunctionLimit)). Update the baseline only when the count decreases.")
        XCTAssertEqual(publishedCount, Self.workbenchPublishedLimit,
                       "WorkbenchModel has \(publishedCount) @Published properties (baseline: \(Self.workbenchPublishedLimit)). Update the baseline only when the count decreases.")
        XCTAssertEqual(propertyCount, Self.workbenchPropertyLimit,
                       "WorkbenchModel has \(propertyCount) instance var properties (baseline: \(Self.workbenchPropertyLimit)). Update the baseline only when the count decreases.")
    }

    func testPropertyBudgetCountsBridgesAndExcludesTypeAndNestedMembers() throws {
        let source = """
        extension WorkbenchModel {
            private(set) var stored = false
            @Published var observing = false
            var forwarded: Bool { child.enabled }
            @MainActor var isolated: Bool { child.enabled }
            private static var typeProperty = false
            class var otherTypeProperty: Bool { false }
            func example() {
                var local = false
            }
        }
        """
        let regex = try NSRegularExpression(pattern: Self.instanceProperties)
        XCTAssertEqual(regex.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source)), 4)
    }

    private func sourceLines(in file: URL) throws -> ArraySlice<Substring> {
        let contents = try String(contentsOf: file, encoding: .utf8)
        let lines = contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        return lines.last?.isEmpty == true ? lines.dropLast() : lines[...]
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
