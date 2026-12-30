#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

final class WindowsDeletionReviewTests: XCTestCase {
    private let fm = FileManager.default
    private let id = Foundation.UUID()
    private var root: URL!
    private var site: URL { root.appendingPathComponent("project") }
    private var old: URL { site.appendingPathComponent("old.txt") }
    private var keep: URL { site.appendingPathComponent("keep.txt") }
    private var link: URL { root.appendingPathComponent("sibling.txt") }
    private var desk: DeskWorkspace!
    private var project: ProjectWorkspace!
    private var work: URL!
    private var reported: [FileChange] = []

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("kept-\(Foundation.UUID())")
        try fm.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old)
        try Data("before".utf8).write(to: keep)
    }

    override func tearDownWithError() throws {
        if let root { try WorkspaceCopies().remove(root) }
    }

    private func prepare(project useProject: Bool = false, hardLink: Bool = true) throws {
        if useProject {
            project = try ProjectWorkspace(root: root.appendingPathComponent("flows"), flowID: Foundation.UUID())
            work = try project.roundFolder(id, original: site.path)
        } else {
            desk = try DeskWorkspace(root: root.appendingPathComponent("desk"))
            try desk.beginRound(topic: id, agent: .claude, original: site.path)
            work = desk.staging.workingDirectory(id)
        }
        try fm.removeItem(at: work.appendingPathComponent("old.txt"))
        try Data("after".utf8).write(to: work.appendingPathComponent("keep.txt"))
        if useProject { reported = try project.roundChanges(id) }
        if hardLink { try makeLink() }
    }

    private func makeLink() throws {
        let ok = PathRules.windows.native(link.path).withCString(encodedAs: UTF16.self) { name in
            PathRules.windows.native(old.path).withCString(encodedAs: UTF16.self) { CreateHardLinkW(name, $0, nil) }
        }
        guard ok else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
    }

    private func write(_ review: DeletionReview? = nil) throws {
        if let project {
            try project.acceptRound(id, original: site.path, reported: reported, review: review)
        } else {
            try desk.apply(topic: id, original: site.path, review: review)
        }
    }

    private func ask() throws -> DeletionReview.Request {
        let first = DeletionReview()
        XCTAssertThrowsError(try write(first)) { XCTAssertTrue($0 is DeletionReview.NeedsDecision, "\($0)") }
        let request = try XCTUnwrap(first.request)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("old.txt").path))
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("keep.txt")), Data("after".utf8))
        return request
    }

    private func hardLinkDecision(project: Bool) throws {
        try prepare(project: project)
        let original = try WorkspaceRoot.readRegularFile(old).identity
        XCTAssertThrowsError(try write()) { XCTAssertEqual(($0 as? WindowsUndoRefusal)?.reason, .links) }
        let question = try ask()
        XCTAssertEqual(question.protected.map(\.path), [old.path])
        XCTAssertEqual(question.protected.map(\.reason), [.links])
        XCTAssertEqual(question.remaining, [.init(path: "keep.txt", kind: .modified)])
        try write(DeletionReview(confirming: question))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(old).identity, original)
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(link).identity, original)
        if project {
            let receipt = self.project.rounds.stageDirectory(id).appendingPathComponent("written/files.json")
            let files = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [[String: Any]])
            XCTAssertEqual(files.compactMap { $0["path"] as? String }, ["keep.txt"])
            // A failed save must not turn a previous decision into blanket consent.
            XCTAssertThrowsError(try write()) { XCTAssertEqual(($0 as? WindowsUndoRefusal)?.reason, .links) }
        } else {
            XCTAssertTrue(try desk.changes(topic: id).isEmpty)
            XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("old.txt")), Data("old".utf8))
            try desk.undoRound(topic: id, agent: .claude, original: site.path)
            XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(old).identity, original)
        }
    }

    func testDeskOnlyWritesOtherFileAfterConsentAndUndoLeavesLinksAlone() throws {
        try hardLinkDecision(project: false)
    }

    func testProjectOnlyReceiptsOtherFileAfterConsent() throws {
        try hardLinkDecision(project: true)
    }

    func testEveryProtectedPathAndReasonIsShownAndKept() throws {
        let custom = site.appendingPathComponent("acl.txt")
        try Data("private".utf8).write(to: custom)
        try prepare()
        try fm.removeItem(at: work.appendingPathComponent("acl.txt"))
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: custom)
        let previous = try WindowsFileFixture.rules(of: custom)
        let question = try ask()
        XCTAssertEqual(question.protected.map(\.path), [custom.path, old.path])
        XCTAssertEqual(question.protected.map(\.reason), [.customAccess, .links])
        let decision = DeletionReview(confirming: question)
        XCTAssertNil(decision.note(english: true))
        try write(decision)
        let note = try XCTUnwrap(decision.note(english: true))
        XCTAssertTrue(note.contains("Kept 2 files"))
        XCTAssertTrue(note.contains(#""acl.txt" (custom permissions)"#))
        XCTAssertTrue(note.contains(#""old.txt" (hard links)"#))
        XCTAssertFalse(note.contains(site.path))
        XCTAssertEqual(try WindowsFileFixture.rules(of: custom), previous)
        XCTAssertEqual(try Data(contentsOf: custom), Data("private".utf8))
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(old).identity, try WorkspaceRoot.readRegularFile(link).identity)
    }

    func testChangedSiblingWithSameNameAndSizeCannotUseOldConsent() throws {
        try prepare()
        let question = try ask()
        try Data("other".utf8).write(to: work.appendingPathComponent("keep.txt"))
        XCTAssertThrowsError(try write(DeletionReview(confirming: question)))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
    }

    func testPreviouslyProtectedDeletionCannotBecomeAnAuthorizedDeletion() throws {
        try prepare(project: true)
        let question = try ask()
        try fm.removeItem(at: link)
        XCTAssertThrowsError(try write(DeletionReview(confirming: question)))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
    }

    func testNewHardLinkWithIdenticalContentRequiresNewConsent() throws {
        try prepare()
        let question = try ask()
        try fm.moveItem(at: old, to: root.appendingPathComponent("former.txt"))
        try fm.removeItem(at: link)
        try Data("old".utf8).write(to: old)
        try makeLink()
        XCTAssertThrowsError(try write(DeletionReview(confirming: question)))
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
    }

    func testOwnerChangedOriginalStillConflictsEvenWhenProtected() throws {
        try prepare()
        try Data("owner".utf8).write(to: old)
        let review = DeletionReview()
        XCTAssertThrowsError(try write(review)) {
            guard case WorkspaceError.conflict = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertNil(review.request)
        XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        XCTAssertEqual(try Data(contentsOf: old), Data("owner".utf8))
    }

    private func retryAfterOwnerDeletion(project: Bool) throws {
        try prepare(project: project)
        XCTAssertThrowsError(try write())
        try fm.removeItem(at: old)
        try write()
        XCTAssertEqual(try Data(contentsOf: keep), Data("after".utf8))
        if !project {
            XCTAssertTrue(try desk.changes(topic: id).isEmpty)
            try desk.undoRound(topic: id, agent: .claude, original: site.path)
            XCTAssertEqual(try Data(contentsOf: keep), Data("before".utf8))
        }
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: link), Data("old".utf8))
    }

    func testDeskRetryAfterManualRemovalNeverRecreatesOwnersDeletion() throws {
        try retryAfterOwnerDeletion(project: false)
    }

    func testProjectRetryAfterManualRemovalWritesSibling() throws {
        try retryAfterOwnerDeletion(project: true)
    }

    func testManuallyRemovedModificationIsStillAConflict() throws {
        try prepare()
        try fm.removeItem(at: old)
        try fm.removeItem(at: keep)
        XCTAssertThrowsError(try write())
        XCTAssertFalse(fm.fileExists(atPath: keep.path))
    }
}
#endif
