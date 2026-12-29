#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// Whole folders on a real NTFS volume, with what a member or another program can leave in them.
final class WindowsFileTreeTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var project: URL { base.appendingPathComponent("project", isDirectory: true) }
    private var outside: URL { base.appendingPathComponent("outside", isDirectory: true) }

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("airoom-tree-\(UUID())", isDirectory: true)
        try put("v1", project.appendingPathComponent("a.txt"))
        try put("keep", outside.appendingPathComponent("deep/keep.txt"))
    }

    override func tearDownWithError() throws { if let base { try WorkspaceCopies().remove(base) } }

    private func put(_ text: String, _ file: URL) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func text(_ file: URL) throws -> String { try String(contentsOf: file, encoding: .utf8) }

    /// Foundation went round in circles over some of these, so a topic could never be discarded.
    func testDiscardingEndsWhateverAMemberLeftInTheCopy() throws {
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: project.path)
        try WindowsFileFixture.junction(at: work.appendingPathComponent("link"), to: outside)
        try WindowsFileFixture.junction(at: work.appendingPathComponent("loop"), to: work)
        try WindowsFileFixture.junction(at: work.appendingPathComponent("gone"), to: outside.appendingPathComponent("not-yet"))
        for name in [".. ", ". .", "a.md.", "nul", "ends in space ", "\u{301}x"] {
            try WindowsFileFixture.makeFolder(named: name, in: work)
        }
        try put("x", work.appendingPathComponent("objects/readonly.bin"))
        try WindowsFileFixture.setAttributes(work.appendingPathComponent("objects/readonly.bin"), readOnly: true, hidden: true)
        try put("x", work.appendingPathComponent("closed/inner/file.txt"))
        try WindowsFileFixture.setRules("D:P(D;;0x1;;;WD)(A;OICI;FA;;;WD)", on: work.appendingPathComponent("closed"))
        XCTAssertThrowsError(try fm.contentsOfDirectory(atPath: work.appendingPathComponent("closed").path), "The folder cannot be listed.")
        let started = Date()
        try desk.staging.discard(id: topic)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertFalse(fm.fileExists(atPath: work.path))
        XCTAssertEqual(try text(outside.appendingPathComponent("deep/keep.txt")), "keep")
    }

    func testAPersonalFolderMayHoldALink() throws {
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        let home = try desk.personalFolder(.claude), link = home.appendingPathComponent("tools")
        try WindowsFileFixture.junction(at: link, to: outside)
        try WindowsFileFixture.junction(at: home.appendingPathComponent("loop"), to: home)
        try put("before", home.appendingPathComponent("notes.md"))
        try desk.beginRound(topic: topic, agent: .claude, original: "")
        try put("after", home.appendingPathComponent("notes.md"))
        try put("changed", outside.appendingPathComponent("deep/keep.txt"))
        try desk.finishRound(topic: topic, agent: .claude, original: "")
        XCTAssertTrue(desk.canUndo(topic: topic))
        try desk.undoRound(topic: topic, agent: .claude, original: "")
        XCTAssertEqual(try text(home.appendingPathComponent("notes.md")), "before")
        XCTAssertEqual(try text(link.appendingPathComponent("deep/keep.txt")), "changed", "What the link leads to is not part of the undo.")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path).lowercased(), PathRules.windows.native(outside.path).lowercased())
        XCTAssertFalse(fm.fileExists(atPath: desk.roundDirectory(topic).appendingPathComponent("work/tools/deep").path) && !isLink(desk.roundDirectory(topic).appendingPathComponent("work/tools")),
                       "The link is kept as a link; what it leads to is not copied.")
    }

    private func isLink(_ url: URL) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil }

    /// Accepting and undoing change what is in a file, not who may open it.
    func testAcceptingAndUndoingKeepTheOwnersRulesAttributesAndDate() throws {
        let file = project.appendingPathComponent("a.txt"), rules = "D:P(A;;FA;;;SY)(A;;FA;;;WD)"
        try WindowsFileFixture.setRules(rules, on: file)
        try WindowsFileFixture.setAttributes(file, readOnly: false, hidden: true)
        let created = try XCTUnwrap(fm.attributesOfItem(atPath: file.path)[.creationDate] as? Date)
        Thread.sleep(forTimeInterval: 0.05)
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        try desk.beginRound(topic: topic, agent: .codex, original: project.path)
        try fm.removeItem(at: desk.staging.workingDirectory(topic).appendingPathComponent("a.txt"))
        try put("v2", desk.staging.workingDirectory(topic).appendingPathComponent("a.txt"))
        func check(_ expected: String) throws {
            XCTAssertEqual(try text(file), expected)
            XCTAssertEqual(try WindowsFileFixture.rules(of: file), rules)
            XCTAssertTrue(try WindowsFileFixture.isHidden(file))
            XCTAssertEqual(try XCTUnwrap(fm.attributesOfItem(atPath: file.path)[.creationDate] as? Date).timeIntervalSince(created), 0, accuracy: 0.001)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: project.path), ["a.txt"], "Nothing is left beside it.")
        }
        try check("v1")
        try desk.apply(topic: topic, original: project.path)
        try check("v2")
        try desk.undoRound(topic: topic, agent: .codex, original: project.path)
        try check("v1")
    }

    /// The usual file has no rules of its own and follows its folder's; it goes on doing so.
    func testAcceptingAChangeKeepsInheritedRules() throws {
        let file = project.appendingPathComponent("a.txt"), before = try WindowsFileFixture.rules(of: file)
        XCTAssertTrue(before.contains("ID;"), before)
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        try desk.beginRound(topic: topic, agent: .codex, original: project.path)
        try put("v2", desk.staging.workingDirectory(topic).appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: project.path)
        XCTAssertEqual(try text(file), "v2")
        XCTAssertEqual(try WindowsFileFixture.rules(of: file), before)
    }

    /// The owner opened the file in another program: the change waits, and nothing is lost.
    func testAFileInUseIsLeftAsItIs() throws {
        let file = project.appendingPathComponent("a.txt")
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        try desk.beginRound(topic: topic, agent: .codex, original: project.path)
        try put("v2", desk.staging.workingDirectory(topic).appendingPathComponent("a.txt"))
        let release = try WindowsFileFixture.denyDeletion(of: file)
        XCTAssertThrowsError(try desk.apply(topic: topic, original: project.path))
        XCTAssertEqual(try text(file), "v1")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: project.path), ["a.txt"])
        release()
        try desk.apply(topic: topic, original: project.path)
        XCTAssertEqual(try text(file), "v2")
    }

    func testPathsLongerThan260CharactersWork() throws {
        let deep = (0..<12).map { "folder-with-a-long-name-\($0)" }.joined(separator: "/")
        let path = deep + "/file.txt"
        XCTAssertGreaterThan(project.appendingPathComponent(path).path.count, 300)
        try put("v1", project.appendingPathComponent(path))
        let desk = try DeskWorkspace(root: base.appendingPathComponent("desk")), topic = UUID()
        // New copies must be safe for external tools. The native file layer
        // must still read, apply, undo and discard existing pre-upgrade copies.
        let fresh = UUID()
        let proposed = desk.staging.workingDirectory(fresh).appendingPathComponent(path)
        XCTAssertThrowsError(try desk.beginRound(topic: fresh, agent: .codex, original: project.path)) {
            let excess = PathRules.windows.native(proposed.path).utf16.count - 259
            XCTAssertEqual($0 as? WindowsCopyBudget, WindowsCopyBudget(file: path, excess: excess))
        }
        XCTAssertFalse(desk.hasCopy(topic: fresh))
        XCTAssertEqual(try text(project.appendingPathComponent(path)), "v1")
        let previous = try WorkspaceStaging(storage: desk.staging.storage)
        let legacy = try previous.prepare(id: topic, source: project)
        try desk.beginRound(topic: topic, agent: .codex, original: project.path)
        let work = desk.staging.workingDirectory(topic)
        XCTAssertEqual(work.path, legacy.path)
        try put("v2", work.appendingPathComponent(path))
        try put("new", work.appendingPathComponent(deep + "/another/new.txt"))
        XCTAssertEqual(try desk.apply(topic: topic, original: project.path).count, 2)
        XCTAssertEqual(try text(project.appendingPathComponent(path)), "v2")
        try desk.undoRound(topic: topic, agent: .codex, original: project.path)
        XCTAssertEqual(try text(project.appendingPathComponent(path)), "v1")
        XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent(deep + "/another/new.txt").path))
        XCTAssertNotNil(WorktreePath.resolveInside(path, root: project))
        try desk.staging.discard(id: topic)
        XCTAssertFalse(fm.fileExists(atPath: work.path))
    }

    /// OneDrive marks its files the way links are marked. They are not links.
    func testAFolderKeptInTheCloudIsAnOrdinaryFolder() throws {
        for (tag, kind) in [(UInt32(0x9000_001A), TransactionFiles.Entry.Kind.directory), (0x9000_601A, .directory), (0x8000_0023, .other), (0xA000_001D, .other)] {
            let folder = base.appendingPathComponent("tag-\(tag)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            do { try WindowsFileFixture.setTag(tag, on: folder) }
            catch { continue } // Some systems keep these tags for their own drivers.
            XCTAssertEqual(try TransactionFiles().entry(at: folder)?.kind, kind, String(tag, radix: 16))
        }
    }
}
#endif
