import Foundation
import XCTest
@testable import AIROOMCore
#if os(Windows)
import AIROOMFiles
#endif

/// The real runner launches a local dsh stand-in. Its reply proves which copy,
/// input and session it actually received, without an account or a network.
final class DeepSeekCopyTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("d5-\(UUID().uuidString.prefix(12))", isDirectory: true)
    private let member = MemberID(rawValue: "m-fixture")
    private let session = "session-deep-504"
    private var temporary: URL { root.appendingPathComponent("tmp", isDirectory: true) }
    private var source: URL { root.appendingPathComponent("s", isDirectory: true) }
    private var key: String { DeepSeekHarness.copyKey(member: member, folder: source) }
    private var binary: URL!

    override func setUpWithError() throws {
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        #if os(Windows)
        try WorkspaceCopies().remove(root)
        #else
        try fm.removeItem(at: root)
        #endif
    }

    private func install(_ relative: String = "note.txt") throws {
        let file = source.appendingPathComponent(relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fresh".utf8).write(to: file)
        binary = try TestProgram.install(#"""
        #!/usr/bin/python3 -I
        import json, os, sys
        prompt = sys.stdin.read().strip()
        current = os.getcwd()
        path = os.path.abspath("\#(relative)")
        if os.name == "nt":
            path = "\\\\?\\" + path
        with open(path, "r", encoding="utf-8") as fp:
            payload = fp.read()
        resume = sys.argv[sys.argv.index("--session-id") + 1] if "--session-id" in sys.argv else "-"
        print(json.dumps({"type":"session","sessionId":"\#(session)","cwd":current}))
        print(json.dumps({"type":"final","text":"|".join((current.replace("\\", "/"),payload,resume,prompt))}))
        """#, at: root.appendingPathComponent("fake-dsh"))
    }

    private struct Answer {
        let folder: String
        let payload: String
        let token: String
        let prompt: String
        let result: CLIRunResult
    }

    /// Rebuild the runner for each invocation so a memory-only session map cannot pass.
    private func ask(resume: Bool = false, as agent: MemberID? = nil) async throws -> Answer {
        let runner = CLIProcessRunner(executors: CLIExecutors(
            codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()),
            zcode: ZCodeCLI(inspector: UnexpectedInspector()), deepSeekTemporary: temporary))
        let target = agent ?? member
        runner.setDefaults(target, executor: .deepseek, model: "", effort: "")
        var options = CLIRunOptions()
        if resume { options.session = SessionPlan(resumeID: session, fallbackPrompt: "full context") }
        let settings = NativeSettings(deepseekPath: binary.path, workspacePath: source.path)
        let result = try await runner.runDetailed(agent: target, prompt: "new turn", settings: settings,
                                                  fallbackWorkspace: source, access: .readFiles, options: options) { _ in }
        let fields = result.text.components(separatedBy: "|")
        guard fields.count == 4 else { throw CocoaError(.fileReadCorruptFile) }
        return Answer(folder: fields[0], payload: fields[1], token: fields[2], prompt: fields[3], result: result)
    }

    func testFirstTurnAndResumeRead180UnitsAtTheSameLegacyAddress() async throws {
        let path = String(repeating: "a", count: 60) + "/" + String(repeating: "b", count: 115) + ".txt"
        XCTAssertEqual(path.utf16.count, 180)
        try install(path)
        let first = try await ask()
        XCTAssertTrue(first.folder.hasSuffix("/airoom-readonly-dsh-\(key)/\(DeepSeekHarness.stableCopyID)/work"))
        XCTAssertEqual(first.payload, "fresh")
        XCTAssertEqual(first.token, "-")
        XCTAssertEqual(first.result.sessionID, session)
        let next = try await ask(resume: true)
        XCTAssertTrue(next.result.resumed)
        XCTAssertEqual(next.token, session)
        XCTAssertEqual(next.folder, first.folder)
        XCTAssertEqual(next.payload, "fresh")
        XCTAssertFalse(fm.fileExists(atPath: first.folder))
    }

    #if os(Windows)
    private var routes: WindowsDeepSeekCopies { WindowsDeepSeekCopies(temporary: temporary) }

    func testOccupiedCopyAndLongChildCanResumeAfterTheOriginalIsFreed() async throws {
        let relative = String(repeating: "a", count: 60) + "/" + String(repeating: "b", count: 115) + ".txt"
        try install(relative)
        let stale = CLICopy(temporary: temporary, deepSeekKey: key)
        let first: Answer
        do {
            defer { stale.remove() }
            let old = try stale.prepare(source: source, cancellation: CLIRunCancellation())
            try Data("updated".utf8).write(to: source.appendingPathComponent(relative))
            first = try await ask()
            XCTAssertGreaterThan(first.folder.utf16.count + 1 + relative.utf16.count, 259)
            XCTAssertTrue(first.folder.contains("/ad1-\(key)/"))
            XCTAssertEqual(first.payload, "updated")
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(old.appendingPathComponent(relative)).data, Data("fresh".utf8))
        }
        let next = try await ask(resume: true)
        XCTAssertTrue(next.result.resumed)
        XCTAssertEqual(next.token, session)
        XCTAssertEqual(next.folder, first.folder)
        XCTAssertEqual(next.payload, "updated")
    }

    func testAnInterruptedCopyIsNeverReusedAndAnAlternateSessionSurvivesRestart() async throws {
        try install()
        let stale = CLICopy(temporary: temporary, deepSeekKey: key)
        let old = try stale.prepare(source: source, cancellation: CLIRunCancellation())
        let previous = old.appendingPathComponent("note.txt")
        try Data("retained".utf8).write(to: previous)
        let other = temporary.appendingPathComponent("ad1-\(key)", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let foreign = other.appendingPathComponent("third-party")
        try Data("unrelated".utf8).write(to: foreign)
        var answers = [Answer]()
        do {
            let close = try WindowsFileFixture.denyDeletion(of: previous)
            defer { close() }
            for _ in 0..<3 {
                let next = try await ask()
                XCTAssertEqual(next.payload, "fresh")
                XCTAssertEqual(next.token, "-")
                XCTAssertEqual(next.result.sessionID, session)
                XCTAssertTrue(next.folder.contains("/ad2-\(key)/"))
                XCTAssertFalse(fm.fileExists(atPath: next.folder))
                XCTAssertEqual(try Data(contentsOf: previous), Data("retained".utf8))
                XCTAssertEqual(try Data(contentsOf: foreign), Data("unrelated".utf8))
                answers.append(next)
            }
        }
        stale.remove()
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        let resumed = try await ask(resume: true)
        XCTAssertTrue(resumed.result.resumed)
        XCTAssertEqual(resumed.token, session)
        XCTAssertTrue(answers.allSatisfy { $0.folder == resumed.folder })
        XCTAssertEqual(try Data(contentsOf: foreign), Data("unrelated".utf8))
        let markers = try fm.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("airoom-dsh-slot-") }
        XCTAssertEqual(markers.count, 1)
        let hint = try Data(contentsOf: XCTUnwrap(markers.first))
        XCTAssertEqual(hint.count, 41)
        XCTAssertNil(hint.range(of: Data(session.utf8)))
        XCTAssertNil(hint.range(of: Data(source.path.utf8)))
    }

    func testOccupiedSessionUsesTheWholePromptWithoutPassingTheOldToken() async throws {
        try install()
        let old = CLICopy(temporary: temporary, deepSeekKey: key)
        defer { old.remove() }
        let work = try old.prepare(source: source, cancellation: CLIRunCancellation())
        let next = try await ask(resume: true)
        XCTAssertEqual(next.prompt, "full context")
        XCTAssertFalse(next.result.resumed)
        XCTAssertEqual(next.token, "-")
        XCTAssertNotEqual(work.path, next.folder)
        XCTAssertTrue(fm.fileExists(atPath: work.path))
    }

    func testAnotherMemberCannotReuseTheAlternateSession() async throws {
        try install()
        let old = CLICopy(temporary: temporary, deepSeekKey: key)
        _ = try old.prepare(source: source, cancellation: CLIRunCancellation())
        let first = try await ask()
        old.remove()
        let other = try await ask(resume: true, as: MemberID(rawValue: "m-other"))
        XCTAssertFalse(other.result.resumed)
        XCTAssertEqual(other.token, "-")
        XCTAssertEqual(other.prompt, "full context")
        XCTAssertNotEqual(other.folder, first.folder)
    }

    func testMalformedOrNonregularHintsDoNotAuthorizeASessionOrGetReplaced() async throws {
        try install()
        let hint = try XCTUnwrap(routes.hints(for: session).first)
        try fm.createDirectory(at: hint, withIntermediateDirectories: false)
        let note = hint.appendingPathComponent("foreign.txt")
        try Data("foreign".utf8).write(to: note)
        let directory = try await ask(resume: true)
        XCTAssertEqual(directory.token, "-")
        XCTAssertNil(directory.result.sessionID)
        XCTAssertEqual(try Data(contentsOf: note), Data("foreign".utf8))
        try fm.removeItem(at: hint)
        let scope = member.rawValue + "\0" + source.standardizedFileURL.path
        let tag = ContentHash.sha256(Data(session.utf8)).prefix(8)
        for slot: UInt8 in [0, 17, 1] {
            let binding = Data((scope + "\0" + session + "\0" + String(slot)).utf8)
            var bytes = tag + Data([slot]) + ContentHash.sha256(binding)
            if slot == 1 { bytes.append(0) } // correct prefix, one byte too many
            try bytes.write(to: hint, options: .withoutOverwriting)
            let refusal = try await ask(resume: true)
            XCTAssertFalse(refusal.result.resumed)
            XCTAssertEqual(refusal.token, "-")
            XCTAssertEqual(refusal.prompt, "full context")
            XCTAssertNil(refusal.result.sessionID)
            XCTAssertEqual(try Data(contentsOf: hint), bytes)
            try fm.removeItem(at: hint)
        }
    }
    #endif
}
