import XCTest
@testable import AIROOMCore
final class HomeDefaults: XCTestCase {
    func testTwoHomes() throws {
        let base = try XCTUnwrap(ProcessInfo.processInfo.environment["AIROOM_TEST_ROOT"])
        let account = URL(fileURLWithPath: base + "/account", isDirectory: true)
        let selected = URL(fileURLWithPath: base + "/selected", isDirectory: true)
        XCTAssertEqual(CLIHost.homeDirectory.resolvingSymlinksInPath().path, account.resolvingSymlinksInPath().path)
        guard CLIHost.homeDirectory.resolvingSymlinksInPath().path == account.resolvingSymlinksInPath().path, CLIHost.environment["HOME"] == selected.path else {
            return XCTFail("Synthetic fixtures not set up")
        }
        let empty = CLIHost.environment["AIROOM_EMPTY"] == "yes"
        XCTAssertEqual(PersonaFile.location(for: .codex).path, PersonaFile.location(for: .codex, home: selected).path)
        XCTAssertEqual(PersonaFile.read(for: .codex)?.text, empty ? nil : "selected")
        XCTAssertEqual(PersonaFile.read(for: .codex, home: account)?.text, "account")
        XCTAssertTrue(ZCode.hasUnreadableSignIn(home: account))
        XCTAssertFalse(ZCode.hasUnreadableSignIn())
        XCTAssertEqual(ZCode.modelChoices().first?.id, empty ? ZCode.fallbackModelIDs.first : "selected")
        XCTAssertEqual(MemoryImport.sources(for: .codex).count, empty ? 0 : 1)
        XCTAssertEqual(MemoryImport.sources(for: .claude).first?.id, empty ? nil : "claude:selected")
        XCTAssertThrowsError(try MemoryImport.candidates(for: .claude, source: "claude:account"))
        if empty {
            XCTAssertThrowsError(try MemoryImport.candidates(for: .codex, source: "codex-summary"))
        } else {
            XCTAssertEqual(try MemoryImport.candidates(for: .codex, source: "codex-summary").first?.text, "selected")
            XCTAssertEqual(try MemoryImport.candidates(for: .claude, source: "claude:selected").first?.text, "selected")
        }
    }
}
