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
                let name = path.replacingOccurrences(of: "{id}", with: topic.uuidString)
                let container = path.isEmpty ? desk.root : desk.root.appendingPathComponent(name, isDirectory: true)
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
            let round = desk.root.appendingPathComponent("rounds/\(topic)", isDirectory: true)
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
}
#endif
