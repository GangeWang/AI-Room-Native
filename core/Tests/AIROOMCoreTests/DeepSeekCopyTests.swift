import Foundation
import XCTest
@testable import AIROOMCore
#if os(Windows)
import AIROOMFiles
import WinSDK
#endif

/// The real runner launches a local dsh stand-in. Its reply proves which copy,
/// input and session it actually received, without an account or a network.
final class DeepSeekCopyTests: XCTestCase {
    private let fm = FileManager.default
    /// Set in a second process of this test program that works in the first one's folder until it is killed.
    private static let shared = "AIROOM_TEST_KILLED_DSH"
    private let isSecond = ProcessInfo.processInfo.environment[shared] != nil
    private let root = ProcessInfo.processInfo.environment[shared].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory.appendingPathComponent("d5-\(UUID().uuidString.prefix(12))", isDirectory: true)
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
        if isSecond { return }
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
            .filter { $0.lastPathComponent.hasPrefix(".airoom-dsh-v2-") }
        XCTAssertEqual(markers.count, 1)
        let hint = try Data(contentsOf: XCTUnwrap(markers.first))
        XCTAssertTrue((1...4096).contains(hint.count))
        XCTAssertNil(hint.range(of: Data(session.utf8)))
        XCTAssertNil(hint.range(of: Data(source.path.utf8)))
    }

    func testSeventeenLeftoversDoNotBlockANewSessionOrItsResume() async throws {
        try install()
        let names = ["airoom-readonly-dsh-\(key)"] + (1...16).map { "ad\($0)-\(key)" }
        let occupied = names.map { temporary.appendingPathComponent($0, isDirectory: true) }
        for (number, folder) in occupied.enumerated() {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("foreign-\(number)".utf8).write(to: folder.appendingPathComponent("held"))
        }
        let answer: Answer
        do {
            let close = try WindowsFileFixture.denyDeletion(of: occupied[0].appendingPathComponent("held"))
            defer { close() }
            answer = try await ask()
            XCTAssertEqual(answer.payload, "fresh")
            XCTAssertTrue(answer.folder.contains("/ax-"))
            XCTAssertEqual(answer.result.sessionID, session)
        }
        for (number, folder) in occupied.enumerated() {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("held")), Data("foreign-\(number)".utf8))
        }
        // The owner has since moved the original. Reopening must still use the alternate.
        try fm.moveItem(at: occupied[0], to: root.appendingPathComponent("kept"))
        let next = try await ask(resume: true)
        XCTAssertTrue(next.result.resumed)
        XCTAssertEqual(next.folder, answer.folder)
        XCTAssertEqual(next.token, session)
        XCTAssertFalse(fm.fileExists(atPath: next.folder))
    }

    func testFourHundredAlternateSessionsPersistAcrossNewReadersOnDisk() throws {
        let scope = member.rawValue + "\0" + source.standardizedFileURL.path
        let writer = routes
        for number in 1...400 {
            let slot = UInt32.max - UInt32(number)
            XCTAssertEqual(try writer.route("s-\(number)", scope: scope, save: slot), slot)
        }
        let reader = routes
        for number in 1...400 {
            XCTAssertEqual(try reader.route("s-\(number)", scope: scope), UInt32.max - UInt32(number))
        }
        let pages = try fm.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)
        XCTAssertTrue((1...64).contains(pages.count))
        for file in pages {
            XCTAssertTrue(file.lastPathComponent.hasPrefix(".airoom-dsh-v2-"))
            XCTAssertLessThanOrEqual(try Data(contentsOf: file).count, 4096)
        }
    }

    func testLegacyHintStillResumesWithoutRewritingItsBytes() async throws {
        try install()
        let marker = try XCTUnwrap(routes.hints(for: session).first)
        let scope = member.rawValue + "\0" + source.standardizedFileURL.path
        let binding = Data((scope + "\0" + session + "\0" + "16").utf8)
        let bytes = ContentHash.sha256(Data(session.utf8)).prefix(8) + Data([16]) + ContentHash.sha256(binding)
        try bytes.write(to: marker, options: .withoutOverwriting)
        let answer = try await ask(resume: true)
        XCTAssertTrue(answer.result.resumed)
        XCTAssertEqual(answer.token, session)
        XCTAssertTrue(answer.folder.contains("/ad16-\(key)/"))
        XCTAssertEqual(try Data(contentsOf: marker), bytes)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: temporary.path), [marker.lastPathComponent])
    }

    func testHardLinkedHintPageIsNeitherAcceptedNorReplaced() throws {
        let scope = member.rawValue + "\0" + source.standardizedFileURL.path
        XCTAssertEqual(try routes.route(session, scope: scope, save: 17), 17)
        let page = try XCTUnwrap(fm.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil).first)
        let before = try Data(contentsOf: page)
        let outside = root.appendingPathComponent("other")
        try TransactionFiles().linkExclusive(from: page, to: outside)
        XCTAssertThrowsError(try routes.route(session, scope: scope))
        XCTAssertThrowsError(try routes.route(session, scope: scope, save: 17))
        XCTAssertEqual(try Data(contentsOf: page), before)
        XCTAssertEqual(try Data(contentsOf: outside), before)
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

    // MARK: Copies that a crash left behind

    private func lease(_ copy: String) -> URL { temporary.appendingPathComponent(DeepSeekCopyNames.lease(copy)) }

    /// The state after a crash during a run in that slot.
    private func abandon(_ copy: String) throws {
        let folder = temporary.appendingPathComponent(copy, isDirectory: true)
        try fm.createDirectory(at: folder.appendingPathComponent("old/work"), withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: folder.appendingPathComponent("old/work/note.txt"))
        try DeepSeekCopyLease.encode(WindowsRecycleFiles.identity(of: folder), name: copy).write(to: lease(copy))
    }

    private func names() throws -> [String] { try fm.contentsOfDirectory(atPath: temporary.path).sorted() }

    /// The whole program is killed while its dsh runs in the copy, as from the Task Manager.
    func testAKilledProgramTakesItsDshAlongAndTheNextTurnReclaimsTheCopy() async throws {
        if isSecond {
            binary = root.appendingPathComponent("slow-dsh.exe")
            _ = try await ask()
            return XCTFail("dsh was not killed")
        }
        try install()
        let note = root.appendingPathComponent("running")
        try TestProgram.install(#"""
        #!/usr/bin/python3 -I
        import os, time
        with open("made-by-dsh", "w") as fp:
            fp.write("half an answer")
        with open(r"\#(note.path).new", "w") as fp:
            fp.write(str(os.getpid()) + "|" + os.getcwd())
        os.rename(r"\#(note.path).new", r"\#(note.path)")
        time.sleep(60)
        """#, at: root.appendingPathComponent("slow-dsh"))
        let program = Process()
        program.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        program.arguments = ["AIROOMCoreTests.DeepSeekCopyTests/testAKilledProgramTakesItsDshAlongAndTheNextTurnReclaimsTheCopy"]
        program.environment = ProcessInfo.processInfo.environment.merging([Self.shared: root.path]) { $1 }
        program.standardOutput = FileHandle.nullDevice
        program.standardError = FileHandle.nullDevice
        try program.run()
        defer { if program.isRunning { program.terminate() } }
        let end = Date.now + 60
        while !fm.fileExists(atPath: note.path), program.isRunning, Date.now < end { try await Task.sleep(for: .milliseconds(20)) }
        let running = try String(contentsOf: note, encoding: .utf8).components(separatedBy: "|")
        let dsh = try XCTUnwrap(OpenProcess(DWORD(SYNCHRONIZE), false, XCTUnwrap(DWORD(running[0]))))
        defer { CloseHandle(dsh) }
        let copy = "airoom-readonly-dsh-\(key)"
        XCTAssertTrue(running[1].contains(copy))
        XCTAssertEqual(try names(), [lease(copy).lastPathComponent, copy])
        // Another AI Room cannot touch it while dsh works.
        let meanwhile = try await ask()
        XCTAssertTrue(meanwhile.folder.contains("/ad1-\(key)/"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: running[1]).appendingPathComponent("made-by-dsh")), Data("half an answer".utf8))
        // TerminateProcess on that one process. Windows has to end dsh.
        program.terminate()
        program.waitUntilExit()
        XCTAssertEqual(WaitForSingleObject(dsh, 10_000), 0)
        XCTAssertTrue(try names().contains(copy))
        let next = try await ask()
        XCTAssertTrue(next.folder.contains("/\(copy)/"), next.folder)
        XCTAssertEqual(next.payload, "fresh")
        XCTAssertEqual(try names().filter { !$0.hasPrefix(".airoom-dsh-v2-") }, [])
    }

    func testASessionStillResumesAtItsAddressAfterACrashInThatVerySlot() async throws {
        try install()
        let other = temporary.appendingPathComponent("airoom-readonly-dsh-\(key)", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let first = try await ask()
        XCTAssertTrue(first.folder.contains("/ad1-\(key)/"))
        let pages = try names().filter { $0.hasPrefix(".airoom-dsh-v2-") }
        let page = temporary.appendingPathComponent(try XCTUnwrap(pages.first)), hint = try Data(contentsOf: page)
        for _ in 0..<2 {
            try abandon("ad1-\(key)")
            let next = try await ask(resume: true)
            XCTAssertTrue(next.result.resumed)
            XCTAssertEqual(next.token, session)
            XCTAssertEqual(next.folder, first.folder)
            XCTAssertEqual(next.payload, "fresh")
            XCTAssertEqual(try Data(contentsOf: page), hint)
            XCTAssertEqual(try names(), (pages + [other.lastPathComponent]).sorted())
        }
    }

    func testALegacySessionResumesAfterACrashWithoutRewritingItsHint() async throws {
        try install()
        let marker = try XCTUnwrap(routes.hints(for: session).first)
        let binding = Data((member.rawValue + "\0" + source.standardizedFileURL.path + "\0" + session + "\0" + "16").utf8)
        let bytes = ContentHash.sha256(Data(session.utf8)).prefix(8) + Data([16]) + ContentHash.sha256(binding)
        try bytes.write(to: marker, options: .withoutOverwriting)
        try abandon("ad16-\(key)")
        let answer = try await ask(resume: true)
        XCTAssertTrue(answer.result.resumed)
        XCTAssertTrue(answer.folder.contains("/ad16-\(key)/"))
        XCTAssertEqual(try Data(contentsOf: marker), bytes)
        XCTAssertEqual(try names(), [marker.lastPathComponent])
    }

    func testARequestOfAnotherMemberClearsACopyBeyondTheNumberedSlots() async throws {
        try install()
        try abandon("ax-0123456789abcdef")
        let answer = try await ask(as: MemberID(rawValue: "m-other"))
        XCTAssertEqual(answer.payload, "fresh")
        XCTAssertEqual(try names(), [])
    }
    #endif
}
