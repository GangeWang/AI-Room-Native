#if os(Windows)
import AIROOMFiles
@testable import AIROOMCore
import Foundation
import XCTest

final class WindowsRetainedSnapshotTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("rs-\(UUID())", isDirectory: true)
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }
    private var rounds: URL { data.appendingPathComponent("desk/rounds", isDirectory: true) }
    private var catalog: WorkspaceRecycleCatalog { WorkspaceRecycleCatalog(root: data) }
    private let payload = Data("old snapshot".utf8)

    override func setUpWithError() throws { try fm.createDirectory(at: rounds, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func folder(_ name: String, marked: Bool = false) throws -> URL {
        let folder = rounds.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try payload.write(to: folder.appendingPathComponent("draft.txt"))
        if marked { try Data().write(to: folder.appendingPathComponent("retained")) }
        return folder
    }

    func testOnlyTheFirstVisitCollectsLegacyAndReservedSnapshotsAndNeverRecollectsARestore() throws {
        let old = try folder("retained-\(UUID())-\(UUID())")
        let slot = try WorkspacePaths.resolve(rounds, UUID(), reserve: true)
        let short = try folder("keep-\(slot.lastPathComponent)-\(UUID().uuidString.suffix(12))")
        let marked = try folder(UUID().uuidString, marked: true)
        let active = try folder(slot.lastPathComponent)
        let expected = Set([old.path, short.path, marked.path])
        XCTAssertTrue(try catalog.contents().isEmpty)
        XCTAssertTrue(try catalog.retainedOnOpen().isEmpty)
        let saved = try catalog.contents()
        XCTAssertEqual(Set(saved.map { $0.original.path }), expected)
        for item in saved {
            XCTAssertEqual(try Data(contentsOf: item.location.appendingPathComponent("draft.txt")), payload)
            try catalog.restore(item.id)
        }
        for _ in 0..<2 {
            let rows = try WorkspaceRecycleCatalog(root: data).retainedOnOpen()
            XCTAssertEqual(Set(rows.map { $0.original.path }), expected)
            XCTAssertTrue(try catalog.contents().isEmpty)
        }
        for location in [active, marked, old, short] {
            XCTAssertEqual(try Data(contentsOf: location.appendingPathComponent("draft.txt")), payload)
        }
    }

    func testOccupiedSnapshotShowsItsReasonAndRetryOnlyMovesThatSelection() throws {
        let busy = try folder(UUID().uuidString, marked: true)
        do {
            let close = try WindowsFileFixture.denyDeletion(of: busy.appendingPathComponent("draft.txt"))
            defer { close() }
            let item = try XCTUnwrap(catalog.retainedOnOpen().first)
            XCTAssertEqual(item.reason, .busy)
            XCTAssertEqual(item.original.path, busy.path)
            XCTAssertThrowsError(try catalog.retry(item))
            XCTAssertTrue(try catalog.contents().isEmpty)
        }
        let second = try folder("retained-\(UUID())-\(UUID())")
        let ready = try catalog.retainedOnOpen()
        XCTAssertEqual(ready.count, 2)
        let item = try XCTUnwrap(ready.first { $0.original.path == busy.path })
        XCTAssertNil(item.reason)
        XCTAssertEqual(item.sizeBytes, Int64(payload.count))
        try catalog.retry(item)
        XCTAssertThrowsError(try catalog.retry(item))
        XCTAssertEqual(try catalog.contents().map { $0.original.path }, [busy.path])
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent("draft.txt")), payload)
    }

    func testActiveOrUnfinishedWorkStaysOutAndAReleasedMarkerOrNewJournalCancelsRetry() throws {
        let topic = UUID()
        let active = try folder(topic.uuidString)
        let old = try folder("retained-\(topic)-\(UUID())")
        let stage = data.appendingPathComponent("desk/copies/\(topic)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let journal = stage.appendingPathComponent("write-back.json")
        try payload.write(to: journal)
        XCTAssertTrue(try catalog.retainedOnOpen().isEmpty)
        XCTAssertTrue(try catalog.contents().isEmpty)
        try fm.removeItem(at: journal)
        let selected = try XCTUnwrap(catalog.retainedOnOpen().first)
        XCTAssertEqual(selected.original.path, old.path)
        for record in [active.appendingPathComponent("undo.json"), old.appendingPathComponent("undo.json"), journal] {
            try payload.write(to: record)
            XCTAssertThrowsError(try catalog.retry(selected))
            XCTAssertTrue(try catalog.retainedOnOpen().isEmpty)
            XCTAssertEqual(try Data(contentsOf: record), payload)
            try fm.removeItem(at: record)
        }
        let marked = try folder(UUID().uuidString, marked: true)
        let choice = try XCTUnwrap(catalog.retainedOnOpen().first { $0.original.path == marked.path })
        try fm.removeItem(at: marked.appendingPathComponent("retained"))
        XCTAssertThrowsError(try catalog.retry(choice))
        XCTAssertTrue(try catalog.contents().isEmpty)
        for item in [active, old, marked] { XCTAssertEqual(try Data(contentsOf: item.appendingPathComponent("draft.txt")), payload) }
    }

    func testRetryRejectsReplacementAndRedirectedAncestorsBeforeReadingTheirChildren() throws {
        XCTAssertTrue(try catalog.retainedOnOpen().isEmpty)
        let first = try folder(UUID().uuidString, marked: true)
        let item = try XCTUnwrap(catalog.retainedOnOpen().first)
        let aside = root.appendingPathComponent("aside")
        try fm.moveItem(at: first, to: aside)
        let replacement = try folder(first.lastPathComponent, marked: true)
        XCTAssertThrowsError(try catalog.retry(item))
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.moveItem(at: rounds, to: outside)
        try WindowsFileFixture.junction(at: rounds, to: outside)
        XCTAssertThrowsError(try catalog.retainedOnOpen())
        XCTAssertThrowsError(try catalog.retry(item))
        XCTAssertTrue(try catalog.contents().isEmpty)
        let redirected = outside.appendingPathComponent(replacement.lastPathComponent)
        for item in [aside, redirected] { XCTAssertEqual(try Data(contentsOf: item.appendingPathComponent("draft.txt")), payload) }
    }

    func testAnIndexJunctionNeverAuthorizesReadingActingOrRemovingALocalCopy() throws {
        let old = try folder("retained-\(UUID())-\(UUID())")
        XCTAssertTrue(try catalog.retainedOnOpen().isEmpty)
        let item = try XCTUnwrap(catalog.contents().first)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        try WindowsFileFixture.junction(at: data.appendingPathComponent("ri"), to: outside)
        XCTAssertThrowsError(try catalog.contents())
        XCTAssertThrowsError(try catalog.restore(item.id))
        XCTAssertThrowsError(try catalog.remove(item.id))
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: item.location.appendingPathComponent("draft.txt")), payload)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
    }
}
#endif
