import XCTest
@testable import AIROOMCore

/// A roundtable topic with a working folder: members work in throwaway copies with every tool.
final class RoundtableFolderTests: XCTestCase {
    let claude = MemberCard(agent: .claude, name: "克勞蒂亞")
    let codex = MemberCard(agent: .codex, name: "GPT娘")

    private func topic(folder: String = "") -> RoundtableTopic {
        RoundtableTopic(title: "審查", kind: .review, material: "請審查程式碼", folder: folder,
                        members: [.claude, .codex], lead: .claude)
    }

    func testWithoutAFolderNoTools() {
        let prompt = RoundtableFlow.preparePrompt(topic(), member: claude, ownerName: "小明")
        XCTAssertTrue(prompt.contains("不要使用工具、執行命令或讀寫檔案"))
        XCTAssertFalse(prompt.contains("副本"))
    }

    func testWithAFolderTheCopyIsNamedAndCommandsAllowed() {
        var t = topic(folder: "/Users/x/AIROOMNative")
        let prepare = RoundtableFlow.preparePrompt(t, member: claude, ownerName: "小明")
        XCTAssertTrue(prepare.contains("「AIROOMNative」資料夾的完整副本"))
        XCTAssertTrue(prepare.contains("材料提到 /Users/x/AIROOMNative 或其中的檔案時，一律改看目前資料夾"))
        XCTAssertTrue(prepare.contains("執行指令"))
        XCTAssertTrue(prepare.contains("不會回到原資料夾"))
        XCTAssertFalse(prepare.contains("不要使用工具"))
        t.submissions = [RoundtableSubmission(agent: .codex, text: "CODEX_FINDINGS")]
        let review = RoundtableFlow.peerReviewPrompt(t, reviewer: claude, names: [.codex: "GPT娘"])
        XCTAssertTrue(review.contains("核對他們說的內容是否屬實"))
        // The issue list only merges what was written: no tools there.
        let findings = RoundtableFlow.findingsPrompt(t, lead: claude, names: [.codex: "GPT娘"])
        XCTAssertTrue(findings.contains("不要使用工具"))
    }

    func testDeliberationRoomGetsTheCopyRule() {
        let room = TeamRoom(entries: [RoomEntry(speaker: .user, displayName: "你", body: "請審議")],
                            roundtableID: UUID(), briefing: "b", readFolder: "/tmp/x")
        let prompt = LoungeEngine.turnPrompt(room: room, member: codex, present: [claude, codex],
                                             state: LoungeState(style: .meeting), ownerName: "小明", language: .zhTW)
        XCTAssertTrue(prompt.contains("執行指令（建置、跑測試）"))
        // A project room keeps its read-only rule.
        let project = TeamRoom(entries: room.entries, projectID: UUID(), readFolder: "/tmp/x")
        let projectPrompt = LoungeEngine.turnPrompt(room: project, member: codex, present: [claude, codex],
                                                    state: LoungeState(style: .meeting), ownerName: "小明", language: .zhTW)
        XCTAssertTrue(projectPrompt.contains("不要修改任何檔案或執行命令"))
    }

    func testFolderDecodesAndOldTopicsHaveNone() throws {
        let saved = try JSONEncoder().encode(topic(folder: "/Users/x/p"))
        XCTAssertEqual(try JSONDecoder().decode(RoundtableTopic.self, from: saved).folder, "/Users/x/p")
        var old = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        old.removeValue(forKey: "folder")
        let legacy = try JSONDecoder().decode(RoundtableTopic.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(legacy.folder, "")
    }

    #if os(Windows)
    func testWindowsFolderSuggestionsKeepTheirOrderAndIgnoreRepeatedSpellings() {
        let material = #"請看 E:\proj、e:/PROJ/，另有「D:\測試 空間\src」和 C:/茶水間。最後 "C:\New Folder\docs"."#
        XCTAssertEqual(RoundtableFlow.mentionedFolders(in: material), ["E:/proj", "D:/測試 空間/src", "C:/茶水間", "C:/New Folder/docs"])
        XCTAssertEqual(RoundtableFlow.mentionedFolders(in: #"比較 E:/one、/Users/sample/project，再看 e:\two."#),
                       ["E:/one", "/Users/sample/project", "e:/two"])
    }

    func testWindowsFolderSuggestionsDoNotProbeOtherKindsOfLocations() {
        for candidate in [#"D:\"#, #"C:relative"#, #"E:\\double"#, #"\\server\share"#, #"\\?\C:\device"#,
                          #"\\.\C:\device"#, #"D:\folder\..\outside"#, #"D:\a\."#, #"D:\NUL\other"#,
                          #"D:\file:stream"#, #"D:\GIT~1\config"#, #"E:\.git\hooks"#, #"D:\bad*\name"#,
                          #"https://example.org/D:/archive"#, #"partE:\not-a-folder"#, #"file:///C:/secret"#] {
            XCTAssertEqual(RoundtableFlow.mentionedFolders(in: candidate), [], candidate)
        }
    }
    #endif

    func testMentionedFolders() {
        XCTAssertEqual(RoundtableFlow.mentionedFolders(in: "互相審查/Users/gange/AIROOMNative的mac端的實作品質"),
                       ["/Users/gange/AIROOMNative"])
        XCTAssertEqual(RoundtableFlow.mentionedFolders(in: "看 ~/proj/app/ 和 ~/proj/app."),
                       [NSHomeDirectory() + "/proj/app"])
        XCTAssertEqual(RoundtableFlow.mentionedFolders(in: "大約~5分鐘，1~2 個人，網址 https://x.com/Users/a"), [])
        XCTAssertEqual(RoundtableFlow.mentionedFolders(in: "/Volumes/外接碟/x"), [])
    }

    func testScratchAccessPerExecutor() {
        XCTAssertTrue(ExecutionAccess.scratch.writes)
        // Mac and Linux; CommandWorkerRunTests covers Claude Code on Windows, which has no sandbox.
        XCTAssertFalse(ExecutionAccess.readFiles.writes)
        let claudeArgs = CommandPlan.arguments(for: .claude, access: .scratch, shielded: "/Users/x/My Repo/", rules: .posix)
        let tools = claudeArgs[claudeArgs.firstIndex(of: "--tools")! + 1]
        XCTAssertEqual(tools, "Bash,Read,Edit,Write,Glob,Grep")
        XCTAssertFalse(tools.contains("Web"))
        let settings = try! JSONSerialization.jsonObject(with: Data(claudeArgs[claudeArgs.firstIndex(of: "--settings")! + 1].utf8)) as! [String: Any]
        let sandbox = settings["sandbox"] as? [String: Bool]
        XCTAssertEqual(sandbox?["enabled"], true)
        XCTAssertEqual(sandbox?["allowUnsandboxedCommands"], false)
        // The original folder is off limits to the Read tool and to sandboxed Bash.
        XCTAssertEqual((settings["permissions"] as? [String: [String]])?["deny"],
                       ["Read(//Users/x/My Repo)", "Read(//Users/x/My Repo/**)"])
        // Reading runs are shielded too, without a sandbox (they have no shell).
        let reading = CommandPlan.arguments(for: .claude, access: .readFiles, shielded: "/p", rules: .posix)
        XCTAssertEqual(reading.last, #"{"permissions":{"deny":["Read(//p)","Read(//p/**)"]}}"#)
        // Glob characters: escaped for the tools, and no shell (the sandbox can't hide such a path).
        let odd = CommandPlan.arguments(for: .claude, access: .scratch, shielded: "/Users/x/odd[1]{x}", rules: .posix)
        XCTAssertEqual(odd[odd.firstIndex(of: "--tools")! + 1], "Read,Edit,Write,Glob,Grep")
        let oddSettings = try! JSONSerialization.jsonObject(with: Data(odd[odd.firstIndex(of: "--settings")! + 1].utf8)) as! [String: Any]
        XCTAssertEqual((oddSettings["permissions"] as? [String: [String]])?["deny"]?.first, #"Read(//Users/x/odd\[1\]\{x\})"#)
        // Writing runs edit the folder they're given, and tool-less runs need no settings.
        XCTAssertFalse(CommandPlan.arguments(for: .claude, access: .stagedWrite, shielded: "/p", rules: .posix).contains("--settings"))
        XCTAssertFalse(CommandPlan.arguments(for: .claude, access: .readOnly, shielded: "/p", rules: .posix).contains("--settings"))
        // Writing runs without the scratch flag keep no shell.
        XCTAssertFalse(CommandPlan.arguments(for: .claude, access: .stagedWrite, rules: .posix).contains { $0.contains("Bash") })
        XCTAssertTrue(CommandPlan.arguments(for: .codex, access: .scratch).contains("workspace-write"))
        XCTAssertEqual(DeepSeekHarness.permissionMode(.scratch), "workspace-write")
        XCTAssertEqual(ZCode.mode(for: .scratch), "build")
    }

    func testCopiesSkipBuildOutput() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rt-folder-\(UUID().uuidString)")
        let source = root.appendingPathComponent("src"), store = root.appendingPathComponent("store")
        defer { try? fm.removeItem(at: root) }
        for dir in ["Sources", ".build/debug-real", "dist/App.app", "build"] {
            try fm.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try Data("let x = 1".utf8).write(to: source.appendingPathComponent("Sources/a.swift"))
        try Data("bin".utf8).write(to: source.appendingPathComponent(".build/debug-real/AIROOM"))
        try Data("app".utf8).write(to: source.appendingPathComponent("dist/App.app/x"))
        try Data("o".utf8).write(to: source.appendingPathComponent("build/out.o"))
        try Data().write(to: source.appendingPathComponent(".DS_Store"))
        // SwiftPM keeps links inside .build; they must not fail the copy.
        try fm.createSymbolicLink(at: source.appendingPathComponent(".build/debug"),
                                  withDestinationURL: source.appendingPathComponent(".build/debug-real"))
        let staging = try WorkspaceStaging(storage: store)
        let id = UUID()
        let work = try staging.prepare(id: id, source: source)
        let copied = try fm.subpathsOfDirectory(atPath: work.path).sorted()
        // build/ and dist/ can be real source folders, so only unambiguous names are skipped.
        XCTAssertEqual(copied, ["Sources", "Sources/a.swift", "build", "build/out.o", "dist", "dist/App.app", "dist/App.app/x"])
        // Output a run builds in its copy is never reported as a change.
        try fm.createDirectory(at: work.appendingPathComponent(".build"), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: work.appendingPathComponent(".build/new"))
        XCTAssertEqual(try staging.changes(id: id), [])
    }
}
