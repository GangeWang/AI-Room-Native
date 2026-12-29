#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class WindowsDeskBoundaryTests: XCTestCase {
    private let fm = FileManager.default

    private func insideFixture(_ body: (URL, DeskWorkspace, UUID) throws -> Void) throws {
        let root = fm.temporaryDirectory.appendingPathComponent("airoom-desk-path-\(UUID())", isDirectory: true)
        let desk = try DeskWorkspace(root: root.appendingPathComponent("desk", isDirectory: true)) { url in
            XCTFail("An untrusted path must never be trashed.")
            return url
        }
        defer { try? WorkspaceCopies().remove(root) }
        try body(root, desk, UUID())
    }

    private func redirect(_ directory: URL, to target: URL) throws {
        try fm.moveItem(at: directory, to: target)
        try WindowsFileFixture.junction(at: directory, to: target)
    }

    func testATopicJunctionCannotSupplyAnUnrelatedPreviewOrWrite() throws {
        for path in ["", "copies", "copies/{id}", "rounds", "rounds/{id}"] {
            try insideFixture { root, desk, topic in
                let project = root.appendingPathComponent("original", isDirectory: true)
                try fm.createDirectory(at: project, withIntermediateDirectories: true)
                try desk.beginRound(topic: topic, agent: .claude, original: project.path)
                let note = desk.staging.workingDirectory(topic).appendingPathComponent("note.txt")
                try Data("external".utf8).write(to: note)
                let container: URL = switch path {
                case "": desk.root
                case "copies/{id}": desk.staging.stageDirectory(topic)
                case "rounds/{id}": desk.roundDirectory(topic)
                default: desk.root.appendingPathComponent(path, isDirectory: true)
                }
                try redirect(container, to: root.appendingPathComponent("elsewhere", isDirectory: true))
                XCTAssertFalse(desk.hasCopy(topic: topic), path)
                XCTAssertFalse(desk.canUndo(topic: topic), path)
                XCTAssertThrowsError(try desk.existingCopy(topic: topic), path)
                XCTAssertThrowsError(try desk.changes(topic: topic), path)
                XCTAssertThrowsError(try desk.preview(topic: topic, file: "note.txt"), path)
                XCTAssertThrowsError(try desk.apply(topic: topic, original: project.path), path)
                XCTAssertThrowsError(try desk.workingFolder(topic: topic, agent: .claude, original: project.path), path)
                XCTAssertThrowsError(try desk.leaveFolder(topic: topic, changesListed: false), path)
                XCTAssertThrowsError(try desk.discard(topic: topic), path)
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: project.path), [], path)
                XCTAssertEqual(try Data(contentsOf: note), Data("external".utf8), path)
            }
        }
    }

    func testMemberJunctionCannotCreateOrReadAHomeElsewhere() throws {
        for path in ["members", "members/claude", "members/claude/home"] {
            try insideFixture { root, desk, topic in
                let outside = root.appendingPathComponent("outside", isDirectory: true)
                let link = desk.root.appendingPathComponent(path, isDirectory: true)
                try fm.createDirectory(at: outside, withIntermediateDirectories: true)
                try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
                try WindowsFileFixture.junction(at: link, to: outside)
                XCTAssertThrowsError(try desk.personalFolder(.claude), path)
                XCTAssertThrowsError(try desk.beginRound(topic: topic, agent: .claude, original: ""), path)
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [], path)
            }
        }
    }

    func testAnInterruptedRoundMovedOutsideCannotBeCompletedOrReplayed() throws {
        try insideFixture { root, desk, topic in
            try desk.beginRound(topic: topic, agent: .claude, original: "")
            let round = desk.roundDirectory(topic)
            let outside = root.appendingPathComponent("other", isDirectory: true)
            try redirect(round, to: outside)
            let reopened = try DeskWorkspace(root: desk.root)
            XCTAssertThrowsError(try reopened.recoverInterruptedRound(topic: topic, agent: .claude, original: ""))
            XCTAssertThrowsError(try desk.finishRound(topic: topic, agent: .claude, original: ""))
            XCTAssertFalse(fm.fileExists(atPath: outside.appendingPathComponent("interrupted-personal").path))
            try Data("not a journal".utf8).write(to: outside.appendingPathComponent("undo.json"))
            XCTAssertNil(reopened.recoveryNotice(topic: topic, agent: .claude, original: ""))
            XCTAssertThrowsError(try reopened.recover(topic: topic, agent: .claude, original: ""))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path).sorted(), ["undo.json", "work"])
        }
    }

    func testPersonalUndoKeepsBothOriginalsWhenNTFSNamesShareOneSwiftKey() throws {
        try insideFixture { _, desk, topic in
            let home = try desk.personalFolder(.claude)
            let names = ["\u{E9}.txt", "e\u{301}.txt"]
            let first = home.appendingPathComponent(names[0])
            let second = home.appendingPathComponent(names[1])
            try Data("A".utf8).write(to: first, options: .withoutOverwriting)
            try Data("B".utf8).write(to: second, options: .withoutOverwriting)
            XCTAssertNotEqual(try WorkspaceRoot.readRegularFile(first).identity, try WorkspaceRoot.readRegularFile(second).identity)
            try desk.beginRound(topic: topic, agent: .claude, original: "")
            for file in [first, second] { try Data("C".utf8).write(to: file) }
            try desk.finishRound(topic: topic, agent: .claude, original: "")
            XCTAssertTrue(desk.canUndo(topic: topic))
            XCTAssertThrowsError(try desk.undoRound(topic: topic, agent: .claude, original: "")) { error in
                guard case WorkspaceError.unsafeFile = error else { return XCTFail("Unexpected error \(error)") }
            }
            XCTAssertTrue(desk.canUndo(topic: topic))
            for file in [first, second] { XCTAssertEqual(try Data(contentsOf: file), Data("C".utf8)) }
            let work = desk.roundDirectory(topic).appendingPathComponent("work", isDirectory: true)
            XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent(names[0])), Data("A".utf8))
            XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent(names[1])), Data("B".utf8))
        }
    }

    func testPersonalUndoKeepsANoncollidingDecomposedNameUsable() throws {
        try insideFixture { _, desk, topic in
            let file = try desk.personalFolder(.claude).appendingPathComponent("e\u{301}.txt")
            try Data("before".utf8).write(to: file, options: .withoutOverwriting)
            try desk.beginRound(topic: topic, agent: .claude, original: "")
            try Data("after".utf8).write(to: file)
            try desk.finishRound(topic: topic, agent: .claude, original: "")
            try desk.undoRound(topic: topic, agent: .claude, original: "")
            XCTAssertEqual(try Data(contentsOf: file), Data("before".utf8))
            XCTAssertFalse(desk.canUndo(topic: topic))
        }
    }

    private func renameAcrossSnapshots(_ source: URL, to destination: URL, content: Data) throws {
        let identity = try WorkspaceRoot.readRegularFile(source).identity
        let step = source.deletingLastPathComponent().appendingPathComponent("rename-step")
        try fm.moveItem(at: source, to: step)
        try fm.moveItem(at: step, to: destination)
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(destination).identity, identity)
        if try Data(contentsOf: destination) != content { try content.write(to: destination) }
    }

    private func requireSpellingRefusal(_ action: () throws -> Void) {
        XCTAssertThrowsError(try action()) { error in
            guard case WorkspaceError.unsafeFile = error else { return XCTFail("Unexpected error \(error)") }
        }
    }

    func testPersonalUndoKeepsTheSnapshotsWhenOnlyTheAccentSpellingChanges() throws {
        let old = "\u{E9}.txt", new = "e\u{301}.txt"
        for text in ["unchanged", "edited"] {
            try insideFixture { _, desk, topic in
                let home = try desk.personalFolder(.claude)
                let before = home.appendingPathComponent(old), after = home.appendingPathComponent(new)
                try Data("unchanged".utf8).write(to: before, options: .withoutOverwriting)
                try desk.beginRound(topic: topic, agent: .claude, original: "")
                try renameAcrossSnapshots(before, to: after, content: Data(text.utf8))
                try desk.finishRound(topic: topic, agent: .claude, original: "")
                requireSpellingRefusal { try desk.undoRound(topic: topic, agent: .claude, original: "") }
                XCTAssertTrue(desk.canUndo(topic: topic))
                XCTAssertFalse(fm.fileExists(atPath: before.path))
                XCTAssertEqual(try Data(contentsOf: after), Data(text.utf8))
                let round = desk.roundDirectory(topic)
                XCTAssertEqual(try Data(contentsOf: round.appendingPathComponent("work/\(old)")), Data("unchanged".utf8))
                XCTAssertEqual(try Data(contentsOf: round.appendingPathComponent("personal-after/\(new)")), Data(text.utf8))
            }
        }
    }

    func testProjectComparisonRejectsDifferentAccentSpellingsAcrossVersions() throws {
        let old = "\u{E9}.txt", new = "e\u{301}.txt"
        for text in ["unchanged", "edited"] {
            try insideFixture { root, desk, topic in
                let project = root.appendingPathComponent("project", isDirectory: true)
                try fm.createDirectory(at: project, withIntermediateDirectories: false)
                let original = project.appendingPathComponent(old)
                try Data("unchanged".utf8).write(to: original, options: .withoutOverwriting)
                let work = try desk.workingFolder(topic: topic, agent: .claude, original: project.path)
                try renameAcrossSnapshots(work.appendingPathComponent(old), to: work.appendingPathComponent(new),
                                          content: Data(text.utf8))
                requireSpellingRefusal { _ = try desk.staging.changes(id: topic) }
                requireSpellingRefusal { _ = try desk.staging.apply(id: topic, original: project) }
                requireSpellingRefusal { try desk.staging.writeBack(id: topic, original: project, remembers: true) }
                XCTAssertEqual(try Data(contentsOf: original), Data("unchanged".utf8))
                XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent(new).path))
                XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent(new)), Data(text.utf8))
                XCTAssertFalse(fm.fileExists(atPath: desk.staging.stageDirectory(topic).appendingPathComponent("written").path))
            }
        }
    }
}
#endif
