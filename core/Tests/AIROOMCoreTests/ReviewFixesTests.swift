import XCTest
@testable import AIROOMCore

/// Fixes for the in-app roundtable review of the Mac code (2026-12-02).
final class ReviewFixesTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("review-fixes-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    private func write(_ text: String, _ path: String, in folder: URL) throws {
        let file = folder.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func testReservedRunCanBeCancelledBeforeRunnerStarts() async throws {
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        let id = UUID()
        runner.reserve(id)
        XCTAssertTrue(runner.cancel(id: id))
        do {
            _ = try await runner.run(id: id, agent: .claude, prompt: "fixture", settings: NativeSettings(),
                                     fallbackWorkspace: root, onUpdate: { _ in })
            XCTFail("The cancelled request must stop before resolving or launching a CLI")
        } catch NativeCLIError.cancelled {
            XCTAssertEqual(NativeCLIError.cancelled.localizedDescription, "已停止")
            XCTAssertFalse(runner.cancel(id: id), "Finished reservations are removed")
        }
    }

    func testWorkspacePreparationChecksCancellation() throws {
        let original = root.appendingPathComponent("project")
        try write("project fixture", "nested/document.txt", in: original)
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("store"))
        let id = UUID()
        XCTAssertThrowsError(try staging.prepare(id: id, source: original) { throw CancellationError() }) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertFalse(fm.fileExists(atPath: staging.stageDirectory(id).path))
    }

    // MARK: P0-1 write-back never replaces a file the copy withheld

    func testAddingOverAWithheldFileIsAConflictAndTheOriginalSurvives() throws {
        let original = root.appendingPathComponent("project")
        let secret = "ACCESS_TOKEN=abcd1234efgh5678\n"
        try write(secret, "Config.swift", in: original)
        try write("let x = 1\n", "Main.swift", in: original)
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("store"), releases: ReleasedFiles())
        let id = UUID()
        let work = try staging.prepare(id: id, source: original)
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("Config.swift").path), "withheld from the copy")
        // A member, not seeing Config.swift, "adds" one.
        try write("struct Config {}\n", "Config.swift", in: work)
        XCTAssertEqual(try staging.changes(id: id), [FileChange(path: "Config.swift", kind: .added)])
        XCTAssertThrowsError(try staging.apply(id: id, original: original)) { error in
            guard case WorkspaceError.conflict(let paths) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(paths, ["Config.swift"])
        }
        XCTAssertEqual(try String(contentsOf: original.appendingPathComponent("Config.swift"), encoding: .utf8), secret)
    }

    func testOrdinaryWriteBackStillWorks() throws {
        let original = root.appendingPathComponent("project")
        try write("let x = 1\n", "Main.swift", in: original)
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("store"), releases: ReleasedFiles())
        let id = UUID()
        let work = try staging.prepare(id: id, source: original)
        try write("let x = 2\n", "Main.swift", in: work)
        try write("let y = 3\n", "New.swift", in: work)
        let applied = try staging.apply(id: id, original: original)
        XCTAssertEqual(Set(applied.map(\.path)), ["Main.swift", "New.swift"])
        XCTAssertEqual(try String(contentsOf: original.appendingPathComponent("Main.swift"), encoding: .utf8), "let x = 2\n")
        // The owner changed a file meanwhile: refused, as before.
        try write("let x = 3\n", "Main.swift", in: work)
        try write("owner edit\n", "Main.swift", in: original)
        XCTAssertThrowsError(try staging.apply(id: id, original: original))
    }

    // MARK: P1-1 a CLI that quit before reading its prompt doesn't abort the app

    func testWritingToAClosedPipeFailsInsteadOfCrashing() {
        #if !os(Windows)
        _ = signal(SIGPIPE, SIG_IGN)
        #endif
        let pipe = Pipe()
        try? pipe.fileHandleForReading.close()
        let reached = expectation(description: "not delivered")
        reached.isInverted = true
        let writer = StdinWriter(handle: pipe.fileHandleForWriting, input: Data(count: 1_048_576), onWritten: { reached.fulfill() })
        writer.start()
        writer.wait()
        XCTAssertFalse(writer.wrote)
        wait(for: [reached], timeout: 0.2)
    }

    func testAPromptLargerThanThePipeIsWrittenWhileTheReaderReads() {
        let pipe = Pipe()
        let input = Data(repeating: 0x61, count: 1_048_576) // far past a 64 KB pipe buffer
        let writer = StdinWriter(handle: pipe.fileHandleForWriting, input: input, onWritten: {})
        writer.start()
        let read = pipe.fileHandleForReading.readDataToEndOfFile()
        writer.wait()
        XCTAssertTrue(writer.wrote)
        XCTAssertEqual(read.count, input.count)
    }

    // MARK: Codex waits while the server keeps reporting

    func testCodexTimesOutOnSilenceNotOnLength() {
        let idle = CodexAppServerRunner.idleTimeout
        XCTAssertNil(CodexAppServerRunner.timeout(now: 1_200, started: 0, lastHeard: 1_199, idle: idle), "20 minutes, still talking")
        XCTAssertNotNil(CodexAppServerRunner.timeout(now: 1_200, started: 0, lastHeard: 1_200 - idle, idle: idle), "silent too long")
        XCTAssertNotNil(CodexAppServerRunner.timeout(now: CodexAppServerRunner.turnLimit, started: 0,
                                                     lastHeard: CodexAppServerRunner.turnLimit, idle: idle), "hard cap")
    }

    // MARK: P0-2 B: credentials, not code that mentions them

    private func verdict(_ text: String, _ name: String) throws -> WithholdReason? {
        try write(text, name, in: root)
        let file = root.appendingPathComponent(name)
        return PrivacyGuard.contentVerdict(of: file, size: (try? fm.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0)
    }

    func testCodeThatHandlesPasswordsIsNotWithheld() throws {
        XCTAssertNil(try verdict("let password = keychain.read()\nfunc seal(password: String, salt: Data) {}\n", "Seal.swift"))
        XCTAssertNil(try verdict("let apiKey = settings.apiKey\nheaders[\"Authorization\"] = \"Bearer \\(token)\"\n", "Client.swift"))
        XCTAssertNil(try verdict("PASSWORD: required for the demo server\n", "README.md"))
    }

    func testLiteralCredentialsAreWithheld() throws {
        XCTAssertEqual(try verdict("let password = \"hunter2hunter2\"\n", "A.swift"), .secretContent)
        XCTAssertEqual(try verdict("ACCESS_TOKEN=abcd1234efgh5678\n", "B.swift"), .secretContent)
        XCTAssertEqual(try verdict("{\"api_key\": \"abcd1234efgh\"}\n", "c.json"), .secretContent)
        XCTAssertEqual(try verdict("key = sk-ant-abcdefghijklmnopqrstu\n", "notes.md"), .secretContent)
        XCTAssertEqual(try verdict("-----BEGIN PRIVATE KEY-----\nabc\n", "d.txt"), .secretContent)
        // The broad rule still holds in configuration files.
        XCTAssertEqual(try verdict("database:\n  password: s3cretValue9\n", "config.yaml"), .secretContent)
        XCTAssertNil(try verdict("database:\n  password: s3cretValue9\n", "Schema.swift"))
    }

    func testPromptsAndRepliesFollowTheSameRules() {
        XCTAssertFalse(PrivacyGuard.containsSecrets("func seal(password: String, completion: Handler)"))
        XCTAssertEqual(PrivacyGuard.redact("func seal(password: String, completion: Handler)"), "func seal(password: String, completion: Handler)")
        XCTAssertTrue(PrivacyGuard.containsSecrets("PASSWORD=correcthorse9"))
        XCTAssertTrue(PrivacyGuard.containsSecrets("token: ghp_abcdefghijklmnopqrstuvwx"))
    }

    func testLargeTextIsScannedUpToTheLimit() throws {
        let line = String(repeating: "let value = 1\n", count: 1_048_576 / 14 * 2) // ~2 MB, was skipped at 1 MB
        XCTAssertNil(try verdict(line, "Big.swift"))
        let file = root.appendingPathComponent("Huge.json")
        _ = fm.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(PrivacyGuard.scanLimit + 1))
        try handle.close()
        XCTAssertEqual(PrivacyGuard.contentVerdict(of: file, size: PrivacyGuard.scanLimit + 1), .tooLargeToScan)
    }

    // MARK: P0-2 A: never silent

    func testSurveyListsWhatACopyLeavesOutAndWhy() throws {
        let folder = root.appendingPathComponent("p")
        try write("x", ".env", in: folder)
        try write("x", "node_modules/a/index.js", in: folder)
        try write("x", ".git/HEAD", in: folder)
        try write("let password = \"hunter2hunter2\"\n", "Sources/Login.swift", in: folder)
        try write("let x = 1\n", "Sources/Main.swift", in: folder)
        let found = try WorkspaceStaging.survey(folder, releases: ReleasedFiles())
        XCTAssertEqual(found.map(\.path), [".env", "node_modules", "Sources/Login.swift"])
        XCTAssertEqual(found.map(\.reason), [.sensitivePath, .toolFolder, .secretContent])
        XCTAssertEqual(found.map(\.reason.releasable), [false, false, true])
        XCTAssertNotNil(found[2].digest)
        let note = WithheldFile.note(found)
        XCTAssertTrue(note.contains("Sources/Login.swift（內容像金鑰或密碼）"))
        XCTAssertTrue(note.contains("node_modules/"))
        XCTAssertTrue(note.contains("不要在副本裡建立同名檔案"))
        XCTAssertEqual(WithheldFile.note([]), "")
    }

    // MARK: P0-2 D: released by content

    func testAReleasedFileIsCopiedUntilItChanges() throws {
        let folder = root.appendingPathComponent("p")
        try write("let password = \"hunter2hunter2\"\n", "Fixture.swift", in: folder)
        let digest = try XCTUnwrap(WorkspaceStaging.survey(folder, releases: ReleasedFiles()).first?.digest)
        let releases = ReleasedFiles([digest])
        XCTAssertEqual(try WorkspaceStaging.survey(folder, releases: releases), [])
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("store"), releases: releases)
        let id = UUID()
        let work = try staging.prepare(id: id, source: folder)
        XCTAssertTrue(fm.fileExists(atPath: work.appendingPathComponent("Fixture.swift").path))
        // A member edits it: the work copy is checked for real credentials only, so the round goes on.
        try write("let password = \"hunter2hunter3\"\n", "Fixture.swift", in: work)
        XCTAssertEqual(try staging.changes(id: id), [FileChange(path: "Fixture.swift", kind: .modified)])
        // Changed in the original: no longer released.
        try write("let password = \"another-secret\"\n", "Fixture.swift", in: folder)
        XCTAssertEqual(try WorkspaceStaging.survey(folder, releases: releases).map(\.path), ["Fixture.swift"])
    }

    func testAWorkCopyWithARealCredentialIsStillRefused() throws {
        let folder = root.appendingPathComponent("p")
        try write("let x = 1\n", "Main.swift", in: folder)
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("store"), releases: ReleasedFiles())
        let id = UUID()
        let work = try staging.prepare(id: id, source: folder)
        try write("let key = \"sk-ant-abcdefghijklmnopqrstu\"\n", "Main.swift", in: work)
        XCTAssertThrowsError(try staging.changes(id: id))
    }

    func testReleasesAreSavedAndNeverImported() throws {
        var settings = NativeSettings()
        let file = WithheldFile(path: "Fixture.swift", reason: .secretContent, digest: "abc")
        XCTAssertFalse(settings.isReleased(file))
        settings.releasedFiles = [ReleasedFile(folder: "/p", path: "Fixture.swift", digest: "abc")]
        XCTAssertTrue(settings.isReleased(file))
        let decoded = try JSONDecoder().decode(NativeSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.releasedFiles.map(\.digest), ["abc"])
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
        old.removeValue(forKey: "releasedFiles")
        XCTAssertEqual(try JSONDecoder().decode(NativeSettings.self, from: JSONSerialization.data(withJSONObject: old)).releasedFiles, [])
        var state = SavedState()
        state.settings = settings
        state.clearMachineSettings()
        XCTAssertEqual(state.settings.releasedFiles, [])
    }
}
