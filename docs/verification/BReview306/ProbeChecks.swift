import Foundation
import XCTest
@testable import AIROOMCore

final class Review306ProbeTests: XCTestCase {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("probe-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func program(_ root: URL, _ source: String) throws -> URL {
        let file = root.appendingPathComponent("fixture")
        try Data(("#!/bin/sh\n" + source + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    func testModelListing() throws {
        let root = try temporaryRoot()
        let exe = try program(root, #"exec /bin/cat "$0.txt""#)
        let line = "gemini-3.8-flash-high\tGemini 3.8 Flash (High)\n"
        let settings = NativeSettings(antigravityPath: exe.path)
        for count in [1, 6000, 1] {
            let data = Data(String(repeating: line, count: count).utf8)
            try data.write(to: exe.appendingPathExtension("txt"))
            XCTAssertEqual(Antigravity.status(modelsOutput: data), .authenticated)
            let response = OfficialCLIProbe.check(agent: .antigravity, settings: settings,
                                                  environment: [:], home: root.path, timeout: 2)
            print("QA306 models \(count) \(data.count) \(response)")
            XCTAssertEqual(response, .authenticated)
        }
    }

    func testProbeHome() throws {
        let root = try temporaryRoot()
        let home = root.appendingPathComponent("injected")
        let other = root.appendingPathComponent("environment")
        let exe = try program(root, #"""
        case "$HOME" in
          */injected) echo '{"loggedIn":true}' ;;
          *) echo '{"loggedIn":false}' ;;
        esac
        """#)
        let settings = NativeSettings(claudePath: exe.path)
        for source in [[:], ["HOME": home.path], ["HOME": other.path]] {
            let result = OfficialCLIProbe.check(agent: .claude, settings: settings, environment: source, home: home.path)
            print("QA306 explicit home \(source.isEmpty ? "none" : source["HOME"] == home.path ? "same" : "different") \(result)")
            XCTAssertEqual(result, .authenticated)
        }
    }
}
