#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// Desks, copies and other folders on a real NTFS volume, with junctions and
/// short names a member could make.
final class WindowsFolderBoundaryTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var project: URL { base.appendingPathComponent("project", isDirectory: true) }
    private var outside: URL { base.appendingPathComponent("outside", isDirectory: true) }

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("airoom-folders-\(UUID())", isDirectory: true)
        try put("config", project.appendingPathComponent(".git/config"))
        try put("v1", project.appendingPathComponent("a.txt"))
        try put("keep", outside.appendingPathComponent("deep/keep.txt"))
    }

    override func tearDownWithError() throws { if let base { try fm.removeItem(at: base) } }

    private func put(_ text: String, _ file: URL) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func text(_ file: URL) throws -> String { try String(contentsOf: file, encoding: .utf8) }

    /// A copy has no `.git`, so a member can make a real folder with its short name there.
    func testAnAcceptedChangeCannotReachTheOwnersGitFolderByItsShortName() throws {
        let short = try XCTUnwrap(WindowsFileFixture.shortName(of: project.appendingPathComponent(".git")))
        try XCTSkipIf(short == ".git", "This volume makes no short names.")
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        try desk.beginRound(topic: topic, agent: .codex, original: project.path)
        try put("planted", desk.staging.workingDirectory(topic).appendingPathComponent(short + "/hooks/post-commit"))
        XCTAssertThrowsError(try desk.changes(topic: topic), "It is refused before the owner can accept it.")
        XCTAssertThrowsError(try desk.apply(topic: topic, original: project.path))
        // Even without that check, the folder itself does not go by its short name.
        let owner = try WorkspaceDirectory(project), planted = desk.staging.workingDirectory(topic).appendingPathComponent(short + "/hooks/post-commit")
        for path in [short + "/hooks/post-commit", short + "/config"] {
            XCTAssertThrowsError(try owner.transact([.init(path: path, before: nil, after: planted)], journal: base.appendingPathComponent("journal.json")))
        }
        XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent(".git/hooks").path))
        XCTAssertEqual(try text(project.appendingPathComponent(".git/config")), "config")
    }

    /// NTFS keeps two files whose names look the same. The owner must not be
    /// shown one of them and get the other.
    func testTwoFilesWithOneVisibleNameAreNotReviewedAsOne() throws {
        for (first, second) in [("caf\u{e9}.sh", "cafe\u{301}.sh"), ("\u{30ac}.txt", "\u{30ab}\u{3099}.txt")] {
            let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
            let work = try desk.workingFolder(topic: topic, agent: .codex, original: project.path)
            try put("harmless", work.appendingPathComponent(first))
            try put("planted", work.appendingPathComponent(second))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: work.path).filter { $0 == first }.count, 2, "Both files are there.")
            XCTAssertThrowsError(try desk.changes(topic: topic), first)
            XCTAssertThrowsError(try desk.apply(topic: topic, original: project.path), first)
            try desk.staging.discard(id: topic)
        }
        // In the owner's own folder one is left out, and said to be.
        try put("one", project.appendingPathComponent("caf\u{e9}.sh"))
        try put("two", project.appendingPathComponent("cafe\u{301}.sh"))
        XCTAssertEqual(try WorkspaceStaging.survey(project, releases: ReleasedFiles()).map(\.path), ["cafe\u{301}.sh"])
    }

    /// Swift joins these characters to the separator that follows them.
    func testAFolderNameCannotHideTheFileBehindIt() throws {
        for mark in ["\u{600}", "\u{6dd}", "\u{70f}", "\u{110bd}"] {
            XCTAssertTrue(PrivacyGuard.blocked(relativePath: "docs\(mark)/.env"), mark)
            XCTAssertNil(WorktreePath.normalize("docs\(mark)/a.md"), mark)
            let source = base.appendingPathComponent("named\(mark)")
            try put("TOKEN=1", source.appendingPathComponent(".env"))
            try put("text", source.appendingPathComponent("abc.txt"))
            let staging = try WorkspaceStaging(storage: base.appendingPathComponent("copies")), id = UUID()
            _ = try staging.prepare(id: id, source: source)
            XCTAssertEqual(try staging.inventory(staging.workingDirectory(id)).keys.sorted(), ["abc.txt"], mark)
        }
    }

    /// As when a developer's files were moved to another drive.
    func testAChangeIsAcceptedIntoAProjectBelowALinkedFolder() throws {
        let linked = base.appendingPathComponent("linked")
        let real = base.appendingPathComponent("real"), original = linked.appendingPathComponent("project")
        try put("v1", real.appendingPathComponent("project/a.txt"))
        try WindowsFileFixture.junction(at: linked, to: real)
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: original.path)
        try desk.beginRound(topic: topic, agent: .codex, original: original.path)
        try put("v2", work.appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: original.path)
        XCTAssertEqual(try text(real.appendingPathComponent("project/a.txt")), "v2")
        // The project folder itself may still not be a link.
        XCTAssertThrowsError(try WorkspaceDirectory(linked))
    }

    func testNamesThatOpenSomethingElseCountAsSensitive() {
        for path in ["GIT~1/config", "sub/git~2/x", ".git./config", "notes.md:stream", "id_rsa.", "key.pem ", "NUL"] {
            XCTAssertTrue(PrivacyGuard.blocked(relativePath: path), path)
            XCTAssertFalse(PrivacyGuard.blocked(relativePath: path, rules: .posix), path)
        }
        for path in ["src/a.swift", "backup~1.md", "範例.txt"] { XCTAssertFalse(PrivacyGuard.blocked(relativePath: path), path) }
    }

    func testDiscardingACopyLeavesTheFolderBehindAJunction() throws {
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: project.path)
        try WindowsFileFixture.junction(at: work.appendingPathComponent("link"), to: outside)
        XCTAssertThrowsError(try desk.changes(topic: topic), "A link is never reviewed as a file.")
        try desk.staging.discard(id: topic)
        XCTAssertFalse(fm.fileExists(atPath: work.path))
        XCTAssertEqual(try text(outside.appendingPathComponent("deep/keep.txt")), "keep")
    }

    func testAJunctionIsComparedAsALink() throws {
        let snapshots = WorkspaceCopies().snapshots
        let trees = ["one", "two", "three", "four"].map { base.appendingPathComponent($0) }
        for tree in trees { try fm.createDirectory(at: tree, withIntermediateDirectories: true) }
        try WindowsFileFixture.junction(at: trees[0].appendingPathComponent("x"), to: outside)
        try WindowsFileFixture.junction(at: trees[1].appendingPathComponent("x"), to: outside)
        try WindowsFileFixture.junction(at: trees[2].appendingPathComponent("x"), to: project)
        try put("keep", trees[3].appendingPathComponent("x/deep/keep.txt"))
        XCTAssertTrue(try snapshots.sameTree(trees[0], trees[1]))
        XCTAssertFalse(try snapshots.sameTree(trees[0], trees[2]))
        XCTAssertFalse(try snapshots.sameTree(trees[0], trees[3]), "The same files behind a link are not the same tree.")
        XCTAssertFalse(try snapshots.sameTree(trees[3], trees[0]))
    }

    func testCopiesInsideTheProjectAreFoundThroughAnotherSpelling() throws {
        let copies = WorkspaceCopies(), alias = base.appendingPathComponent("alias")
        try WindowsFileFixture.junction(at: alias, to: project)
        XCTAssertTrue(copies.overlaps(alias, project.appendingPathComponent("copies")))
        XCTAssertTrue(copies.overlaps(URL(fileURLWithPath: project.path.uppercased()), project))
        XCTAssertFalse(copies.overlaps(alias, outside))
        XCTAssertFalse(copies.overlaps(project, base.appendingPathComponent("project-2")))
        let staging = try WorkspaceStaging(storage: alias.appendingPathComponent("copies"))
        XCTAssertThrowsError(try staging.prepare(id: UUID(), source: project))
    }

    /// A rule that names a link does not cover the folder behind it on Windows.
    func testClaudeIsKeptOutOfALinkedFolderUnderBothNames() throws {
        let alias = base.appendingPathComponent("alias")
        try WindowsFileFixture.junction(at: alias, to: project)
        let arguments = CommandPlan.arguments(for: .claude, access: .scratch, shielded: alias.path)
        let settings = try XCTUnwrap(arguments.firstIndex(of: "--settings").map { arguments[$0 + 1] })
        for folder in [alias, project] {
            let rule = try XCTUnwrap(CommandPlan.claudeRulePath(folder.path))
            XCTAssertTrue(settings.contains("\"Read(\(rule))\""), rule)
            XCTAssertTrue(settings.contains("\"Read(\(rule)/**)\""), rule)
        }
    }

    /// The rules for a large project are longer than a command line may be.
    func testClaudeReadsItsRulesFromAFileThatIsGoneAfterwards() throws {
        let hidden = (0..<900).map { project.path + "/folder-with-a-rather-long-name-\($0)" }
        let attempt = CLIAttempt(member: .claude, binary: URL(fileURLWithPath: "C:/claude.exe"), cwd: project, prompt: "", language: .english,
                                 access: .inPlace, options: CLIRunOptions(worker: CommandWorkerRun(tools: nil, shielded: hidden)),
                                 cancellation: CLIRunCancellation(), delivered: {}, onUpdate: { _ in })
        let seen = Seen()
        let stream = CLIStream { command, _, delivered, receive in
            let index = try XCTUnwrap(command.arguments.firstIndex(of: "--settings"))
            let file = command.arguments[index + 1]
            XCTAssertLessThan(command.arguments.joined(separator: " ").utf16.count, 4_000)
            let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [String: Any])
            XCTAssertEqual(((settings["permissions"] as? [String: Any])?["deny"] as? [String])?.count, 1_800)
            seen.path = file
            delivered()
            try receive(Data(#"{"type":"result","result":"ok"}"#.utf8))
            try receive(Data())
            return .init(status: 0, errors: Data())
        }
        XCTAssertEqual(try attempt.submit(.claude, in: project, input: Data(), environment: [:], stream: stream).text, "ok")
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(seen.path)))
    }

    private final class Seen: @unchecked Sendable { var path: String? }

    func testClaudeIsNotStartedWhenTheOriginalFolderCannotBeHidden() throws {
        let attempt = CLIAttempt(member: .claude, binary: URL(fileURLWithPath: "C:/claude.exe"),
                                 cwd: URL(fileURLWithPath: "\\\\192.0.2.21\\share\\project", isDirectory: true), prompt: "", language: .english,
                                 access: .scratch, options: CLIRunOptions(), cancellation: CLIRunCancellation(), delivered: {}, onUpdate: { _ in })
        let stream = CLIStream { _, _, _, _ in
            XCTFail("Claude was started.")
            throw CocoaError(.featureUnsupported)
        }
        XCTAssertThrowsError(try attempt.submit(.claude, in: project, input: Data(), environment: [:], stream: stream)) {
            guard case .invalidWorkspace? = $0 as? NativeCLIError else { return XCTFail("\($0)") }
        }
    }

    func testAFolderSavedOnAMacIsNotTakenForOneOnThisDrive() throws {
        // `/Users/me/project` can exist on the current drive as well.
        let before = fm.currentDirectoryPath, here = String(project.path.dropFirst(2))
        XCTAssertTrue(fm.changeCurrentDirectoryPath(base.path))
        defer { XCTAssertTrue(fm.changeCurrentDirectoryPath(before)) }
        XCTAssertTrue(fm.fileExists(atPath: here), "Windows itself finds it.")
        var settings = NativeSettings()
        settings.workspacePath = here
        XCTAssertThrowsError(try CommandPlan.workingDirectory(settings: settings, fallback: project))
        settings.workspacePath = project.path
        XCTAssertNoThrow(try CommandPlan.workingDirectory(settings: settings, fallback: outside))
        XCTAssertThrowsError(try WorkspaceStaging(storage: base.appendingPathComponent("copies")).prepare(id: UUID(), source: URL(fileURLWithPath: here)))
    }

    func testAnImportedMemberCannotNameAFolderElsewhere() throws {
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk"))
        for id in ["..\\..\\outside", "..", "../../x", "C:x", "NUL", "name."] {
            XCTAssertThrowsError(try desk.personalFolder(MemberID(rawValue: id)), id)
        }
        XCTAssertNoThrow(try desk.personalFolder(.claude))
        XCTAssertNoThrow(try desk.personalFolder(MemberID(rawValue: UUID().uuidString)))
    }

    func testAGeneratedImageIsReadOnlyFromInsideTheStore() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        let store = base.appendingPathComponent("store"), image = store.appendingPathComponent("images/a.png")
        try fm.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: image)
        try png.write(to: outside.appendingPathComponent("b.png"))
        try WindowsFileFixture.junction(at: store.appendingPathComponent("link"), to: outside)
        func read(_ path: String) throws -> Data {
            try GeneratedImages.bytes(of: GeneratedImagePayload(itemID: "a", savedPath: path), codexHome: store).data
        }
        XCTAssertEqual(try read(image.path), png)
        XCTAssertEqual(try read(PathRules.windows.native(image.path).uppercased()), png, "Windows ignores case.")
        let started = Date()
        for path in [outside.appendingPathComponent("b.png").path, store.path + "\\link\\b.png", store.path + "\\..\\outside\\b.png",
                     "\\\\192.0.2.22\\share\\a.png", String(image.path.dropFirst(2)), "a.png"] {
            XCTAssertThrowsError(try read(path), path) { XCTAssertEqual($0 as? ImageGenerationError, .outsideStore, path) }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "Another computer is never asked; this address would not answer for longer.")
    }

    func testADesktopLinkNamesALocalFolderInWindowsSpelling() throws {
        func folder(_ path: String) throws -> String? {
            let link = try DesktopAppHandoff.newCodeSession(agent: .claude, selectedWorkspace: path)
            return URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "folder" }?.value
        }
        let native = PathRules.windows.native(project.path)
        XCTAssertEqual(try folder(project.path), native)
        XCTAssertEqual(try folder(native + "\\"), native)
        XCTAssertEqual(try folder("C:\\"), "C:\\")
        let started = Date()
        for path in ["project", "C:project", String(project.path.dropFirst(2)), "\\\\192.0.2.23\\share", project.path + "/a.txt",
                     project.path + "/missing", "\\\\?\\" + native] {
            XCTAssertThrowsError(try folder(path), path)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "A network share is refused without asking for it.")
    }
}
#endif
