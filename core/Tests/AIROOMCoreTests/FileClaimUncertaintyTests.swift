import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// What a claim does when the disk cannot be read, or changes while it is read.
/// A holds docs/x.md, docs then leads to src, and B asks for src/x.md.
final class FileClaimUncertaintyTests: XCTestCase {
    private let a = UUID(), b = UUID()
    private var sandbox: URL!
    private var root: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-claims-\(UUID())", isDirectory: true)
        root = sandbox.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: sandbox) }

    /// The real questions and answers of this system, with failures and changes put in between.
    private final class Disk {
        let files = LinkedFiles()
        let root: URL
        private(set) var reads = 0
        /// Called with the number of this reading, before the answer.
        var before: (Int) -> Void = { _ in }
        /// Another answer for a question, by how often that question was asked.
        var instead: (PathQuestion, Int) -> PathAnswer? = { _, _ in nil }
        private var asked: [PathQuestion: Int] = [:]

        init(root: URL) { self.root = root }

        func read(_ question: PathQuestion) -> PathAnswer {
            reads += 1
            before(reads)
            asked[question, default: 0] += 1
            return instead(question, asked[question]!) ?? WorktreePath.reader(files)(question)
        }
        func startCounting() { reads = 0; asked = [:] }
        func link(_ name: String, to target: String?) { files.link(root.path + "/" + name, to: target) }
        /// How often nothing but "unknown" is said about docs. nil is always.
        func failForDocs(_ times: Int?) {
            startCounting()
            instead = { $0.path.contains("docs") && $1 <= times ?? .max ? .unknown : nil }
        }
        func recover() { startCounting(); instead = { _, _ in nil } }
    }

    /// A claimed docs/x.md while docs was no link.
    /// Each time in a new worktree: on Windows the links are real and would still be there.
    private func heldByA() -> (FileLockTable, Disk) {
        root = sandbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        XCTAssertNoThrow(try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true))
        let disk = Disk(root: root)
        var table = FileLockTable(root: root, read: disk.read)
        XCTAssertEqual(table.claim(["docs/x.md"], for: a), .granted(["docs/x.md"]))
        return (table, disk)
    }

    private let wanted = ["src/x.md", "unrelated.md"]

    func testAReadingThatFailsOnceIsAskedAgain() {
        for failures in 1..<PathReadings.tries {
            var (table, disk) = heldByA()
            disk.link("docs", to: "src")
            disk.failForDocs(failures)
            XCTAssertEqual(table.claim(wanted, for: b), .busy(["docs/x.md": a]), "\(failures) failures")
            XCTAssertEqual(table.holders(of: "src/x.md"), [a])
            XCTAssertEqual(table.paths(heldBy: b), [], "Not even the unrelated file.")
        }
    }

    func testAHolderThatCannotBeFollowedStopsTheWholeClaim() {
        var (table, disk) = heldByA()
        disk.link("docs", to: "src")
        disk.failForDocs(nil)
        XCTAssertEqual(table.claim(wanted, for: b), .undetermined(["docs/x.md"]))
        XCTAssertLessThan(disk.reads, 100, "It gives up soon: this is the main actor.")
        XCTAssertEqual(table.claim(["unrelated.md"], for: b), .undetermined(["docs/x.md"]), "docs/x.md may lead to any file.")
        XCTAssertEqual(table.paths(heldBy: a), ["docs/x.md"])
        XCTAssertEqual(table.paths(heldBy: b), [])
        XCTAssertEqual(table.ownership(of: "src/x.md"), .init(holders: [], isCertain: false))
        XCTAssertEqual(table.ownership(of: "docs/x.md"), .init(holders: [a], isCertain: false), "Its own name is enough to know A.")
        XCTAssertNil(table.holder(of: "docs/x.md"))

        disk.recover()
        XCTAssertEqual(table.claim(wanted, for: b), .busy(["docs/x.md": a]))
        XCTAssertEqual(table.ownership(of: "src/x.md"), .init(holders: [a], isCertain: true))
        table.releaseAll(for: a)
        XCTAssertEqual(table.claim(wanted, for: b), .granted(wanted))
        XCTAssertEqual(table.holder(of: "src/x.md"), b)
    }

    func testALinkMadeAtAnyReadingIsNoticed() {
        var (steady, calm) = heldByA()
        calm.startCounting()
        XCTAssertEqual(steady.claim(wanted, for: b), .granted(wanted))
        XCTAssertEqual(calm.reads % 2, 0, "Everything was read, then checked once.")
        // From the first reading of a claim to the last one before it is checked.
        for moment in 1...calm.reads / 2 {
            var (table, disk) = heldByA()
            disk.startCounting()
            disk.before = { [unowned disk] in if $0 == moment { disk.link("docs", to: "src") } }
            XCTAssertEqual(table.claim(wanted, for: b), .busy(["docs/x.md": a]), "link made at reading \(moment)")
            XCTAssertEqual(table.holders(of: "src/x.md"), [a])
            XCTAssertEqual(table.paths(heldBy: b), [])
        }
        // Later than that it is a link made after the claim: both are known, and nobody is the only one.
        for moment in calm.reads / 2 + 1...calm.reads {
            var (table, disk) = heldByA()
            disk.startCounting()
            disk.before = { [unowned disk] in if $0 == moment { disk.link("docs", to: "src") } }
            if table.claim(wanted, for: b) == .granted(wanted) {
                XCTAssertEqual(table.ownership(of: "src/x.md"), .init(holders: [a, b], isCertain: true), "link made at reading \(moment)")
                XCTAssertNil(table.holder(of: "src/x.md"))
            } else {
                XCTAssertEqual(table.paths(heldBy: b), [])
            }
        }
    }

    func testADiskThatNeverHoldsStillGrantsNothing() {
        var (table, disk) = heldByA()
        disk.startCounting()
        disk.instead = { $0.path.contains("docs") && $1.isMultiple(of: 2) ? .present : nil }
        guard case .undetermined = table.claim(wanted, for: b) else { return XCTFail("No answer held.") }
        XCTAssertEqual(table.paths(heldBy: b), [])
        XCTAssertFalse(table.ownership(of: "src/x.md").isCertain)
        disk.recover()
        XCTAssertEqual(table.claim(wanted, for: b), .granted(wanted))
    }

    func testAPathThatCannotBeFollowedIsNotCalledInvalid() {
        let disk = Disk(root: root)
        var table = FileLockTable(root: root, read: disk.read)
        disk.failForDocs(nil)
        XCTAssertEqual(table.claim(["docs/x.md", "src/x.md"], for: b), .undetermined(["docs/x.md"]))
        XCTAssertTrue(table.isEmpty)
        XCTAssertEqual(table.claim(["docs/x.md", "../x.md"], for: b), .invalid(["../x.md"]), "Waiting does not help that one.")
        disk.instead = { _, _ in .unknown }
        XCTAssertEqual(table.claim(["src/x.md"], for: b), .undetermined(["src/x.md"]), "Not even the root.")
        disk.recover()
        XCTAssertEqual(table.claim(["docs/x.md", "src/x.md"], for: b), .granted(["docs/x.md", "src/x.md"]))
    }

    func testOnesOwnUnreadableFileDoesNotStopOneself() {
        var (table, disk) = heldByA()
        disk.failForDocs(nil)
        XCTAssertEqual(table.claim(["other.md"], for: a), .granted(["other.md"]))
        XCTAssertEqual(table.ownership(of: "other.md"), .init(holders: [a], isCertain: true))
        XCTAssertFalse(table.ownership(of: "third.md").isCertain)
        XCTAssertTrue(table.release("docs/x.md", for: a), "By its own name.")
        XCTAssertEqual(table.ownership(of: "third.md"), .init(holders: [], isCertain: true))
    }

    func testReleasingByAnotherNameWaitsUntilTheLinkCanBeRead() {
        var (table, disk) = heldByA()
        XCTAssertEqual(table.claim(["lib/x.md"], for: a), .granted(["lib/x.md"]))
        disk.link("docs", to: "src")
        disk.link("alias", to: "lib")
        disk.failForDocs(nil)
        XCTAssertFalse(table.release("src/x.md", for: a))
        XCTAssertTrue(table.release("alias/x.md", for: a), "This one is certain, and docs/x.md stays held whatever it covers.")
        XCTAssertEqual(table.paths(heldBy: a), ["docs/x.md"])
        disk.recover()
        XCTAssertTrue(table.release("src/x.md", for: a))
        XCTAssertTrue(table.isEmpty)
    }

    /// Each time the folders are read again, docs has changed by the time they are checked.
    func testReleasingByAnotherNameNeedsAnAnswerThatHeld() {
        var (table, disk) = heldByA()
        XCTAssertEqual(table.claim(["lib/x.md"], for: a), .granted(["lib/x.md"]))
        // Read, checked, and so on. Only the last reading says that src/x.md is docs/x.md.
        var docs: [String?] = [nil, "misc", nil, "misc", "src", nil], first: PathQuestion?
        disk.startCounting()
        disk.instead = { [unowned disk] question, _ in
            first = first ?? question
            if question == first, !docs.isEmpty { disk.link("docs", to: docs.removeFirst()) }
            return nil
        }
        XCTAssertFalse(table.release("src/x.md", for: a))
        XCTAssertTrue(docs.isEmpty, "Every attempt was made.")
        disk.recover()
        XCTAssertEqual(table.paths(heldBy: a), ["docs/x.md", "lib/x.md"])
        XCTAssertEqual(table.claim(["docs/x.md", "unrelated.md"], for: b), .busy(["docs/x.md": a]))
        XCTAssertEqual(table.paths(heldBy: b), [])

        disk.link("docs", to: "src")
        XCTAssertTrue(table.release("src/x.md", for: a), "Now it holds.")
        XCTAssertEqual(table.paths(heldBy: a), ["lib/x.md"])
    }

    func testARestoredClaimIsKeptWhileItsLinkCannotBeRead() {
        let disk = Disk(root: root)
        var table = FileLockTable(root: root, read: disk.read)
        disk.link("docs", to: "src")
        disk.failForDocs(nil)
        table.restore("docs/x.md", for: a)
        table.restore("./docs/x.md", for: b)
        table.restore("../x.md", for: a)
        XCTAssertEqual(table.paths(heldBy: a), ["docs/x.md"])
        XCTAssertEqual(table.paths(heldBy: b), [], "It is A's already.")
        XCTAssertEqual(table.claim(wanted, for: b), .undetermined(["docs/x.md"]))
        disk.recover()
        XCTAssertEqual(table.claim(wanted, for: b), .busy(["docs/x.md": a]))
        table.clear()
        table.restore("docs/x.md", for: a)
        XCTAssertEqual(table.paths(heldBy: a), ["src/x.md"])
    }

    func testPathsShareTheReadingsOfTheirFolders() {
        let disk = Disk(root: root)
        var table = FileLockTable(root: root, read: disk.read)
        let first = (0..<200).map { "src/module\($0 % 7)/part/file\($0).swift" }
        guard case .granted = table.claim(first, for: a) else { return XCTFail("They are free.") }
        let alone = disk.reads
        // Each file, the folders above the files and, on Windows, a second look at where the names end.
        XCTAssertLessThan(alone, 200 + 7 * 2 + 40, "Nobody else holds anything, so nothing is checked.")
        disk.startCounting()
        guard case .granted = table.claim(["src/other.swift"], for: b) else { return XCTFail("It is free.") }
        XCTAssertLessThan(disk.reads, 2 * (alone + 10), "Once to read and once to check.")
    }

    func testReadingsKeepNamesApartThatOnlyLookTheSame() {
        var asked = 0
        let readings = PathReadings { asked += 1; return .leads(to: $0.path) }
        for name in ["caf\u{E9}", "cafe\u{301}", "caf\u{E9}"] {
            guard case .leads(let place) = readings.answer(PathQuestion(.entry, name)) else { return XCTFail(name) }
            XCTAssertTrue(place.utf8.elementsEqual(name.utf8))
        }
        XCTAssertEqual(asked, 2)
        XCTAssertNotEqual(PathQuestion(.entry, "caf\u{E9}"), PathQuestion(.entry, "cafe\u{301}"))
        XCTAssertNotEqual(PathAnswer.leads(to: "caf\u{E9}"), .leads(to: "cafe\u{301}"))
        XCTAssertNotEqual(PathQuestion(.entry, "a"), PathQuestion(.target, "a"))
    }

    #if !os(Windows)
    /// What FileManager says, with the failures of a real disk in between.
    private final class FailingFiles: FileManager {
        var links: [String: String] = [:]
        var failures = 0
        var error: any Error = CocoaError(.fileReadUnknown)
        override func destinationOfSymbolicLink(atPath path: String) throws -> String {
            if path.hasSuffix("/docs"), failures > 0 { failures -= 1; throw error }
            guard let destination = links[path] else { throw CocoaError(.fileReadNoSuchFile) }
            return destination
        }
    }

    func testAFailureOfFileManagerIsNotTheSameAsNoLink() {
        for error in [CocoaError(.fileReadUnknown), CocoaError(.fileReadNoPermission), POSIXError(.EIO),
                      CocoaError(.fileReadUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.EIO)])] as [any Error] {
            for failures in [1, 2, 100] {
                let files = FailingFiles(), root = URL(fileURLWithPath: "/work", isDirectory: true)
                var table = FileLockTable(root: root, files: files)
                XCTAssertEqual(table.claim(["docs/x.md"], for: a), .granted(["docs/x.md"]))
                files.links["/work/docs"] = "src"
                (files.failures, files.error) = (failures, error)
                XCTAssertEqual(table.claim(wanted, for: b), failures < 3 ? .busy(["docs/x.md": a]) : .undetermined(["docs/x.md"]), "\(error)")
                XCTAssertEqual(table.paths(heldBy: b), [])
            }
        }
    }

    func testTheSystemsOwnAnswersAreToldApart() throws {
        let fm = FileManager.default
        func answer(_ path: String) -> PathAnswer { PathAnswer(entry: root.path + "/" + path, files: fm) }
        try fm.createDirectory(at: root.appendingPathComponent("dir/in"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("file"))
        try fm.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: "dir")
        XCTAssertEqual(answer("dir"), .present)
        XCTAssertEqual(answer("file"), .present)
        XCTAssertEqual(answer("link"), .leads(to: "dir"))
        XCTAssertEqual(answer("none"), .absent)
        XCTAssertEqual(answer("file/below"), .absent)
        XCTAssertEqual(answer(String(repeating: "x", count: 300)), .absent, "No such name can exist.")

        try XCTSkipIf(geteuid() == 0, "Nothing is closed to root.")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path + "/dir")
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path + "/dir") }
        XCTAssertEqual(answer("dir/in"), .unknown)
        var table = FileLockTable(root: root)
        XCTAssertEqual(table.claim(["dir/in/x.md", "file"], for: a), .undetermined(["dir/in/x.md"]))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path + "/dir")
        XCTAssertEqual(table.claim(["dir/in/x.md", "file"], for: a), .granted(["dir/in/x.md", "file"]))
    }

    func testAVeryDeepPathIsNotReadLevelByLevel() throws {
        var reads = 0
        var table = FileLockTable(root: root, read: { reads += 1; return WorktreePath.reader(.default)($0) })
        let deep = (0..<4_000).map { "p\($0)" }.joined(separator: "/")
        XCTAssertEqual(table.claim([deep], for: a), .granted([deep]))
        XCTAssertLessThan(reads, 100, "Nothing is below a folder that is not there.")
        // The link to src/new/.. leads through a folder that is not there and out of it again.
        try FileManager.default.createSymbolicLink(atPath: root.path + "/lib", withDestinationPath: "p0")
        try FileManager.default.createSymbolicLink(atPath: root.path + "/p0", withDestinationPath: "src/new/../../other")
        XCTAssertEqual(table.claim(["other/" + deep.dropFirst(3)], for: b), .busy([deep: a]))
        XCTAssertEqual(table.claim(["lib/" + deep.dropFirst(3)], for: b), .busy([deep: a]))
    }
    #endif
}
