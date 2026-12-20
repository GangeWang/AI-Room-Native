import Foundation
import XCTest
@testable import AIROOMCore

final class LaunchHomeProbe: XCTestCase {
    func testDefaultLookupWithIsolatedProcessHome() throws {
        let env = ProcessInfo.processInfo.environment
        let home = try XCTUnwrap(env["QA410_EXPECTED_HOME"])
        guard home == env["HOME"], home != NSHomeDirectory() else {
            XCTFail("An isolated process HOME distinct from the account directory is required")
            return
        }
        let name = try XCTUnwrap(env["QA410_FILENAME"])
        let settings = NativeSettings(claudePath: "~/" + name)
        let status = OfficialCLIProbe.check(agent: .claude, settings: settings)
        XCTAssertEqual(status, .authenticated)
        print("QA410 defaultHomeDistinct=true probe=\(status)")
        let chosen = try CommandPlan.resolveExecutable(agent: .claude, settings: settings)
        let expected = URL(fileURLWithPath: home).appendingPathComponent(name)
        guard chosen.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path else {
            XCTFail("Unrelated executable selected")
            return
        }
        let child = Process()
        child.executableURL = chosen
        child.environment = PrivacyGuard.cliEnvironment(from: env, executable: chosen)
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        print("QA410 identicalBinary=true childExit=\(child.terminationStatus)")
    }
}
