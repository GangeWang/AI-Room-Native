import Foundation
import XCTest
@testable import AIROOMCore

final class ProfileHomeTests: XCTestCase {
    func testProfileReadsUseTheSelectedHome() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("profile-\(UUID())")
        let account = root.appendingPathComponent("account", isDirectory: true)
        let selected = root.appendingPathComponent("selected", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func write(_ home: URL, _ path: String, _ text: String) throws {
            let file = home.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        func populate(_ home: URL) throws {
            let name = home.lastPathComponent
            try write(home, ".codex/AGENTS.md", name)
            try write(home, ".codex/memories/memory_summary.md", "# User Preferences\n- \(name)")
            try write(home, ".claude/projects/\(name)/memory/f.md", name)
            try write(home, ".zcode/v2/runtime/provider/test/zcode-builtin.json",
                      #"{"config":{"providerConfigRules":{"providerRules":[{"providerId":"\#(ZCode.providerID)","config":{"builtinModelIds":["\#(name)"]}}]}}}"#)
        }
        #if os(Windows)
        let key = "USERPROFILE"
        #else
        let key = "HOME"
        #endif
        try populate(account)
        try write(account, ".zcode/v2/credentials.json", #"{"zcodejwttoken":"enc:v2:os:fixture"}"#)
        let home = CLIHost.homeDirectory(in: [key: selected.path], fallback: account)
        XCTAssertEqual(CLIHost.homeDirectory(in: [:], fallback: account), account)
        XCTAssertEqual(CLIHost.homeDirectory(in: [key: "relative"], fallback: account), account)
        XCTAssertTrue(ZCode.hasUnreadableSignIn(home: account))
        XCTAssertFalse(ZCode.hasUnreadableSignIn(home: home))
        XCTAssertNil(PersonaFile.read(for: .codex, home: home))
        XCTAssertTrue(MemoryImport.sources(for: .codex, home: home).isEmpty)
        XCTAssertThrowsError(try MemoryImport.candidates(for: .codex, source: "codex-summary", home: home))
        try populate(selected)
        try write(selected, ".zcode/v2/credentials.json", "not JSON")
        XCTAssertFalse(ZCode.hasUnreadableSignIn(home: home))
        XCTAssertEqual(ZCode.modelChoices(home: home).first?.id, "selected")
        XCTAssertEqual(ZCode.modelChoices(home: account).first?.id, "account")
        XCTAssertEqual(PersonaFile.read(for: .codex, home: home)?.text, "selected")
        XCTAssertEqual(PersonaFile.read(for: .codex, home: account)?.text, "account")
        XCTAssertEqual(MemoryImport.sources(for: .claude, home: home).first?.id, "claude:selected")
        XCTAssertEqual(try MemoryImport.candidates(for: .claude, source: "claude:selected", home: home).first?.text, "selected")
        XCTAssertThrowsError(try MemoryImport.candidates(for: .claude, source: "claude:account", home: home))
        XCTAssertEqual(try MemoryImport.candidates(for: .codex, source: "codex-summary", home: home).first?.text, "selected")
        try write(selected, ".codex/AGENTS.md", "")
        XCTAssertNil(PersonaFile.read(for: .codex, home: home))
    }
}
