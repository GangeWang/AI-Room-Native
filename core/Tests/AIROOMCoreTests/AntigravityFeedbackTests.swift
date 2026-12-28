import XCTest
@testable import AIROOMCore

final class AntigravityFeedbackTests: XCTestCase {
    func testEmptyTurnHasLocalizedGuidanceAndItsOwnTemporaryDirectory() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("agy-feedback-\(UUID())")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        var script = dir.appendingPathComponent("agy")
        let log = dir.appendingPathComponent("turns")
        #if os(Windows)
        // Git's sh can mount each distinct Windows temp folder as /tmp.
        // Resolve the alias before comparing the directories and checking cleanup.
        let printTemp = #"cygpath -am "$TMPDIR""#
        #else
        let printTemp = #"echo "$TMPDIR""#
        #endif
        try Data("""
        #!/bin/sh
        cat >/dev/null
        test "$TMPDIR" = "$TEMP" && test "$TMP" = "$TEMP" && test -d "$TMPDIR" || exit 3
        \(printTemp) >> "\(log.path)"
        echo '{"event":"result","result":{"status":"SUCCESS","response":"  ","num_turns":1}}'
        """.utf8).write(to: script)
        script = try TestProgram.startable(script)
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        runner.setDefaults(.claude, executor: .antigravity, model: "", effort: "")
        for lang in InterfaceLanguage.allCases {
            var settings = NativeSettings(workspacePath: dir.path, language: lang)
            settings.setPath(script.path, for: .antigravity)
            let resume = SessionPlan(resumeID: lang == .english ? "existing" : nil,
                                     fallbackPrompt: "full history must not be sent")
            do {
                _ = try await runner.runDetailed(agent: .claude, prompt: "hello", settings: settings,
                                                  fallbackWorkspace: dir, options: CLIRunOptions(session: resume),
                                                  onUpdate: { _ in })
                XCTFail("Expected no response")
            } catch let error as NativeCLIError {
                guard case .geminiNoResponse(let reported) = error else { throw error }
                XCTAssertEqual(reported, lang)
                XCTAssertTrue(error.localizedDescription.contains(lang == .english ? "attach" : "附上檔案"))
            }
        }
        let paths = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(paths.count, 2, "An empty success without an echoed id must not replay history")
        XCTAssertEqual(Set(paths).count, 2)
        for path in paths {
            #if os(Windows)
            XCTAssertTrue(URL(fileURLWithPath: path).lastPathComponent.hasPrefix("airoom-agy-"))
            #endif
            XCTAssertNotEqual(path, fm.temporaryDirectory.path)
            XCTAssertFalse(fm.fileExists(atPath: path))
        }
    }

    func testPersonaDefaultsOnlyOnNewGeminiCards() throws {
        let look = try XCTUnwrap(MemberTemplate.named("gemini"))
        var gemini = MemberCard.added(from: look, executor: .antigravity)
        XCTAssertFalse(gemini.persona.isEmpty)
        XCTAssertEqual(gemini.persona, look.suggestedPersona)
        XCTAssertEqual(MemberCard.added(from: nil, executor: .antigravity).persona, "")
        for original in ["", "自訂"] {
            gemini.persona = original
            let decoded = try JSONDecoder().decode(MemberCard.self, from: JSONEncoder().encode(gemini))
            XCTAssertEqual(decoded.persona, original)
        }
    }
}
