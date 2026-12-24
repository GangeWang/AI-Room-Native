import Foundation
import XCTest

final class ArchitectureBudgetTests: XCTestCase {
    private static let defaultLineLimit = 800
    private static let testLineLimit = 1_200
    private static let workbenchFunctionLimit = 30
    private static let workbenchPublishedLimit = 2
    private static let workbenchPropertyLimit = 2
    private static let instanceProperties = #"(?m)^ {4}(?:(?!(?:class|static)\b)@?\w+(?:\([^\r\n)]*\))?[ \t]+)*var[ \t]+"#

    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AIROOMNativeTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repository
    }

    private var coreSources: URL { root.appendingPathComponent("core/Sources", isDirectory: true) }

    private func moduleFiles(_ subdirectory: String) throws -> [URL] {
        try ["macos", "core", "core/Packages/AIROOMCrypto", "core/Packages/AIROOMFiles"].flatMap { path in
            try swiftFiles(in: root.appendingPathComponent(path).appendingPathComponent(subdirectory))
        }
    }

    func testSourceFilesStayWithinLineBudgets() throws {
        for file in try moduleFiles("Sources") {
            let relativePath = String(file.path.dropFirst(root.path.count + 1))
            let lineCount = try sourceLines(in: file).count
            let limit = Self.defaultLineLimit
            XCTAssertLessThanOrEqual(lineCount, limit, "\(relativePath) has \(lineCount) lines (limit: \(limit)).")
        }
    }

    func testTestFilesStayWithinLineBudget() throws {
        for file in try moduleFiles("Tests") {
            let lineCount = try sourceLines(in: file).count
            XCTAssertLessThanOrEqual(lineCount, Self.testLineLimit, "\(file.path) has \(lineCount) lines (limit: \(Self.testLineLimit)).")
        }
    }

    /// SwiftPM gives each source file to one test target, so the desk cases that both hosts replay
    /// exist in AIROOMNativeTests and in AIROOMCoreTests. A difference would let one host quietly
    /// test something else.
    func testSharedDeskReplayFilesAreIdenticalInBothTestTargets() throws {
        for name in ["DeskReplayTests.swift", "FakeCLIRunner.swift"] {
            let native = try Data(contentsOf: root.appendingPathComponent("macos/Tests/AIROOMNativeTests/\(name)"))
            let core = try Data(contentsOf: root.appendingPathComponent("core/Tests/AIROOMCoreTests/\(name)"))
            if native == core { continue }
            // Keep empty lines, or the reported line number would not match the file.
            let nativeLines = native.split(separator: 0x0A, omittingEmptySubsequences: false)
            let coreLines = core.split(separator: 0x0A, omittingEmptySubsequences: false)
            let differing = zip(nativeLines, coreLines).enumerated().first { $0.element.0 != $0.element.1 }
            let line = (differing?.offset ?? min(nativeLines.count, coreLines.count)) + 1
            XCTFail("\(name) differs between AIROOMNativeTests and AIROOMCoreTests (first difference on line \(line)). Copy the newer file over the other one.")
        }
    }

    func testCoreSourcesDoNotImportUIFrameworks() throws {
        try assertCoreExcludes("SwiftUI|AppKit|Combine|PDFKit|AVFoundation|AVFAudio|CoreGraphics|ImageIO|CoreFoundation|UniformTypeIdentifiers|AIROOMSpeech|AIROOMAppleStage|AIROOMApplePDF|AIROOMPresentation|AIROOMWording|AIROOMNative")
    }

    func testCoreUsesThePortableCryptoBoundary() throws {
        try assertCoreExcludes("CryptoKit|Crypto|CommonCrypto|Security|AIROOMAppleStorage")
    }

    private func assertCoreExcludes(_ modules: String) throws {
        let core = coreSources.appendingPathComponent("AIROOMCore", isDirectory: true)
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
            for framework in ["PDFKit", "AppKit", "SwiftUI"] {
                XCTAssertFalse(links.contains("/\(framework).framework/"), tool)
            }
            // Body uses speech directly. The command bridge only relays JSON.
            if tool == "airoom-body" {
                XCTAssertTrue(links.contains("/AVFAudio.framework/") || links.contains("/AVFoundation.framework/"),
                              "The production body must keep speech")
            }
            if tool == "airoom-command" {
                for framework in ["AVFAudio", "AVFoundation", "Speech", "ImageIO", "CoreGraphics"] {
                    XCTAssertFalse(links.contains("/\(framework).framework/"), tool)
                }
            }
        }
    }

    func testProcessAndSocketPrimitivesStayOutsideCore() throws {
        try assertCoreExcludes("Darwin|Glibc|WinSDK")
        let runner = try String(contentsOf: coreSources.appendingPathComponent("AIROOMCore/CLIProcessRunner.swift"),
                                encoding: .utf8)
        for pattern in ["agent ==", "executor ==", "switch agent", "switch executor"] {
            XCTAssertFalse(runner.contains(pattern), "Executor routing belongs to the injected executor set")
        }
        let forbidden = try NSRegularExpression(pattern: #"\b(Process|Pipe|socket|kill|poll|fcntl|posix_spawn|isExecutableFile)\s*\(|Bundle\.main\.executableURL"#)
        for file in try swiftFiles(in: coreSources.appendingPathComponent("AIROOMCore")) {
            for line in try sourceLines(in: file) {
                let text = String(line).trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("//") { continue }
                XCTAssertNil(forbidden.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                             "\(file.lastPathComponent) uses a platform primitive")
            }
        }
    }

    func testWorkbenchMembersMatchBaseline() throws {
        let native = root.appendingPathComponent("macos/Sources/AIROOMNative", isDirectory: true)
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
