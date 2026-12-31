import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class FileLockTableTests: XCTestCase {
    private let a = UUID(), b = UUID()
    #if os(Windows)
    private let virtualRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("airoom-lock-\(UUID())/root", isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: virtualRoot, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: virtualRoot.deletingLastPathComponent()) }

    /// A link can appear between two claims. Windows follows links itself, so these are real junctions.
    private final class LinkedFiles: FileManager, @unchecked Sendable {
        func link(_ path: String, to destination: String?) {
            let link = URL(fileURLWithPath: path), folder = link.deletingLastPathComponent()
            guard let destination else {
                try? removeItem(at: link)
                XCTAssertNoThrow(try createDirectory(at: link, withIntermediateDirectories: true))
                return
            }
            // "/etc" stands for a folder outside the worktree.
            let target = destination.hasPrefix("/") ? folder.deletingLastPathComponent().appendingPathComponent("outside")
                : folder.appendingPathComponent(destination)
            XCTAssertNoThrow(try createDirectory(at: target, withIntermediateDirectories: true))
            try? removeItem(at: link)
            XCTAssertNoThrow(try WindowsFileFixture.junction(at: link, to: target))
        }
    }
    #else
    private let virtualRoot = URL(fileURLWithPath: "/airoom-lock-fixture", isDirectory: true)

    /// Symlinks that exist only in the test, so a link can appear between two claims.
    private final class LinkedFiles: FileManager {
        private let lock = NSLock()
        private var links: [String: String] = [:]
        func link(_ path: String, to destination: String?) { lock.lock(); links[path] = destination; lock.unlock() }
        override func destinationOfSymbolicLink(atPath path: String) throws -> String {
            lock.lock(); defer { lock.unlock() }
            guard let destination = links[path] else { throw CocoaError(.fileReadNoSuchFile) }
            return destination
        }
    }
    #endif

    /// A link to a folder; on Windows a junction, which any account may make.
    private func link(_ url: URL, to destination: String) throws {
        #if os(Windows)
        let relative = !URL(fileURLWithPath: destination).path.elementsEqual(destination)
        try WindowsFileFixture.junction(at: url, to: relative ? url.deletingLastPathComponent().appendingPathComponent(destination)
                                        : URL(fileURLWithPath: destination))
        #else
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
        #endif
    }

    func testALinkMadeAfterAClaimCannotOpenASecondLockOnTheSameFile() {
        let files = LinkedFiles()
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["docs/x.md"], for: a), .granted(["docs/x.md"]))
        files.link(virtualRoot.path + "/docs", to: "src")
        XCTAssertEqual(table.claim(["src/x.md"], for: b), .busy(["docs/x.md": a]), "docs/x.md now lands on src/x.md.")
        XCTAssertEqual(table.holder(of: "src/x.md"), a)
        XCTAssertEqual(table.claim(["src/x.md"], for: a), .granted(["docs/x.md"]), "The holder may name it either way.")
        XCTAssertEqual(table.paths(heldBy: a), ["docs/x.md"])
        XCTAssertTrue(table.release("src/x.md", for: a))
        XCTAssertTrue(table.isEmpty)
    }

    func testRepointingALinkAfterAClaimKeepsTheFileItNowReaches() {
        let files = LinkedFiles()
        files.link(virtualRoot.path + "/docs", to: "src")
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["docs/x.md"], for: a), .granted(["src/x.md"]))
        files.link(virtualRoot.path + "/docs", to: "lib")
        XCTAssertEqual(table.claim(["lib/x.md"], for: b), .busy(["src/x.md": a]), "What A asked for now lands on lib/x.md.")
        XCTAssertEqual(table.claim(["src/x.md"], for: b), .busy(["src/x.md": a]), "Where it landed stays held too.")
        XCTAssertNil(table.holder(of: "lib/y.md"))
        files.link(virtualRoot.path + "/docs", to: "/etc")
        XCTAssertEqual(table.claim(["lib/x.md"], for: b), .granted(["lib/x.md"]), "A link out of the worktree covers nothing here.")
    }

    func testThePlaceALinkLedToIsFollowedAsWell() {
        let files = LinkedFiles()
        files.link(virtualRoot.path + "/docs", to: "src")
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["docs/x.md"], for: a), .granted(["src/x.md"]))
        files.link(virtualRoot.path + "/docs", to: "other")
        files.link(virtualRoot.path + "/src", to: "lib")
        for path in ["src/x.md", "lib/x.md", "docs/x.md", "other/x.md"] {
            XCTAssertEqual(table.claim([path], for: b), .busy(["src/x.md": a]), path)
        }
    }

    func testRetargetedClaimsReportBothOwnersAndHaveNoExclusiveHolder() {
        let files = LinkedFiles()
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["draft.md"], for: a), .granted(["draft.md"]))
        XCTAssertEqual(table.claim(["report.md"], for: b), .granted(["report.md"]))

        files.link(virtualRoot.path + "/draft.md", to: "report.md")
        XCTAssertEqual(table.holders(of: "report.md"), [a, b])
        XCTAssertNil(table.holder(of: "report.md"))
        XCTAssertEqual(table.claim(["report.md"], for: a), .busy(["report.md": b]))
    }

    func testReleasingAnExactClaimLeavesTheOtherClaimHeld() {
        let files = LinkedFiles()
        var table = FileLockTable(root: virtualRoot, files: files)
        XCTAssertEqual(table.claim(["draft.md", "report.md"], for: a), .granted(["draft.md", "report.md"]))

        files.link(virtualRoot.path + "/draft.md", to: "report.md")
        XCTAssertTrue(table.release("report.md", for: a))
        XCTAssertEqual(table.paths(heldBy: a), ["draft.md"])
        XCTAssertEqual(table.holder(of: "report.md"), a)
        XCTAssertTrue(table.release("draft.md", for: a))
        XCTAssertTrue(table.isEmpty)
    }

    /// Claims are made on the main actor, and every lookup asks the disk.
    func testAClaimLooksUpEachPathAndEachHoldOnce() {
        let files = LinkedFiles()
        var lookups = 0
        var table = FileLockTable(root: virtualRoot) { lookups += 1; return WorktreePath.resolve($0, hops: 0, files: files) }
        let first = (0..<20).map { "src/a\($0).md" }, second = (0..<10).map { "src/b\($0).md" }
        XCTAssertEqual(table.claim(first, for: a), .granted(first))
        XCTAssertEqual(lookups, 1 + 20, "The root and each path.")
        lookups = 0
        XCTAssertEqual(table.claim(second, for: b), .granted(second))
        XCTAssertEqual(lookups, 1 + 10 + 20, "And where each held file lands now.")

        files.link(virtualRoot.path + "/docs", to: "src")
        XCTAssertEqual(table.claim(["docs/c.md"], for: b), .granted(["src/c.md"]))
        lookups = 0
        XCTAssertEqual(table.claim(["src/d.md"], for: b), .granted(["src/d.md"]))
        XCTAssertEqual(lookups, 1 + 1 + 30 + 2, "Behind a link, the name asked for and the place it led to can both move.")
        lookups = 0
        XCTAssertEqual(table.holder(of: "src/a0.md"), a)
        XCTAssertEqual(lookups, 1 + 1 + 31 + 2)
    }

    /// NTFS and ext4 keep both names below, while Swift finds the two texts equal.
    func testALinkToANameThatLooksTheSameIsStillFollowed() {
        let root = virtualRoot.path, link = root + "/cafe\u{301}/"
        var target = "caf\u{E9}"
        var table = FileLockTable(root: virtualRoot) { path in
            path.utf8.starts(with: link.utf8) ? root + "/" + target + "/" + String(decoding: path.utf8.dropFirst(link.utf8.count), as: UTF8.self) : path
        }
        guard case .granted(let places) = table.claim(["cafe\u{301}/x.md"], for: a) else { return XCTFail("It is free.") }
        XCTAssertEqual(places.map { Array($0.utf8) }, [Array("caf\u{E9}/x.md".utf8)])
        target = "lib"
        XCTAssertEqual(table.claim(["lib/x.md"], for: b), .busy(["caf\u{E9}/x.md": a]), "What A asked for now lands on lib/x.md.")
    }

    /// A member's shell can make a link while a claim is being worked out.
    func testALinkMadeDuringAClaimLeavesEveryFileHeld() {
        let root = virtualRoot.path
        for moment in 1...8 {
            var docs = "docs", lookups = 0
            var table = FileLockTable(root: virtualRoot) { path in
                lookups += 1
                if lookups == moment { docs = "src" }
                return path.replacingOccurrences(of: root + "/docs/", with: root + "/" + docs + "/")
            }
            guard case .granted = table.claim(["docs/x.md", "src/x.md"], for: a) else { return XCTFail("They are free.") }
            lookups = moment
            docs = "lib"
            for path in ["docs/x.md", "src/x.md", "lib/x.md"] {
                XCTAssertEqual(table.holder(of: path), a, "\(path), link made at lookup \(moment)")
            }
        }
    }

    /// The rules of the table without any shortcut: only the claims are kept, and
    /// every question follows every link again.
    private struct PlainLocks {
        typealias Hold = (path: String, requested: String, task: UUID)
        let root: URL, files: FileManager
        private(set) var holds: [Hold] = []

        init(root: URL, files: FileManager) { self.root = root; self.files = files }

        private func place(_ path: String) -> String? { WorktreePath.resolveInside(path, root: root, files: files) }
        private func covers(_ hold: Hold, _ key: String) -> Bool {
            ([hold.path] + [hold.path, hold.requested].compactMap(place)).contains { WorktreePath.lockKey($0) == key }
        }

        mutating func claim(_ paths: [String], for task: UUID) -> FileLockTable.ClaimResult {
            let invalid = paths.filter { place($0) == nil }
            if !invalid.isEmpty { return .invalid(invalid) }
            var busy: [String: UUID] = [:], granted: [String] = [], seen: Set<String> = []
            for path in paths.compactMap(place) {
                for hold in holds where hold.task != task && covers(hold, WorktreePath.lockKey(path)) { busy[hold.path] = hold.task }
            }
            if !busy.isEmpty { return .busy(busy) }
            for raw in paths {
                guard let path = place(raw), let requested = WorktreePath.normalize(raw) else { continue }
                let key = WorktreePath.lockKey(path)
                guard seen.insert(key).inserted else { continue }
                let own = holds.filter { covers($0, key) }.map(\.path).sorted()
                if own.isEmpty { holds.append((path, requested, task)) }
                granted.append(own.first { WorktreePath.lockKey($0) == key } ?? own.first ?? path)
            }
            return .granted(granted)
        }

        func holders(of path: String) -> Set<UUID> {
            guard let key = place(path).map(WorktreePath.lockKey) else { return [] }
            return Set(holds.filter { covers($0, key) }.map(\.task))
        }

        mutating func release(_ path: String, for task: UUID) -> Bool {
            guard let requested = WorktreePath.normalize(path).map(WorktreePath.lockKey) else { return false }
            let mine = holds.indices.filter { holds[$0].task == task }
            var matches = mine.filter { WorktreePath.lockKey(holds[$0].path) == requested }
            if matches.isEmpty { matches = mine.filter { WorktreePath.lockKey(holds[$0].requested) == requested } }
            if matches.isEmpty, let key = place(path).map(WorktreePath.lockKey) { matches = mine.filter { covers(holds[$0], key) } }
            guard matches.count == 1 else { return false }
            holds.remove(at: matches[0])
            return true
        }
    }

    /// The same sequence for the same seed on every platform.
    private struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    func testEveryAnswerMatchesTheRulesWhileLinksComeAndGo() {
        // A real junction takes a new process on Windows, a link in memory nothing.
        #if os(Windows)
        let seeds = 1...3
        #else
        let seeds = 1...12
        #endif
        let files = LinkedFiles(), tasks = [a, b, UUID()]
        // Each folder can lead only to a later one, so that there are chains but no loops.
        let folders = ["docs", "src", "lib", "part"]
        var results: Set<String> = []
        for seed in seeds {
            var random = SeededRandom(state: UInt64(seed))
            for folder in folders { files.link(virtualRoot.path + "/" + folder, to: nil) }
            var table = FileLockTable(root: virtualRoot, files: files), rules = PlainLocks(root: virtualRoot, files: files)
            func path() -> String {
                let names = [folders.randomElement(using: &random)!, ["a.md", "A.md", "b.md", "new/c.md"].randomElement(using: &random)!]
                switch Int.random(in: 0..<20, using: &random) {
                case 0: return names[0]
                case 1: return "./" + names[0] + "//" + names[1] + "\n"
                case 2: return PathRules.current == .windows ? names.joined(separator: "\\") : names.joined(separator: "/./")
                case 3: return names[0].uppercased() + "/" + names[1]
                case 4: return ["../x", ".git/x", names[0] + "/../x"].randomElement(using: &random)!
                default: return names.joined(separator: "/")
                }
            }
            for step in 1...50 {
                let task = tasks.randomElement(using: &random)!, place = "seed \(seed), step \(step)"
                switch Int.random(in: 0..<12, using: &random) {
                case 0, 1:
                    let from = Int.random(in: 0..<3, using: &random)
                    let target = ([nil, "/etc"] + folders[(from + 1)...].map(Optional.init)).randomElement(using: &random)!
                    files.link(virtualRoot.path + "/" + folders[from], to: target)
                case 2, 3, 4:
                    let released = path()
                    XCTAssertEqual(table.release(released, for: task), rules.release(released, for: task), place)
                default:
                    let wanted = (0..<Int.random(in: 1...4, using: &random)).map { _ in path() }
                    let answer = table.claim(wanted, for: task)
                    XCTAssertEqual(answer, rules.claim(wanted, for: task), "\(place): \(wanted)")
                    results.insert(String("\(answer)".prefix(5)))
                }
                let asked = path()
                XCTAssertEqual(table.holders(of: asked), rules.holders(of: asked), "\(place): \(asked)")
                for task in tasks {
                    XCTAssertEqual(table.paths(heldBy: task), rules.holds.filter { $0.task == task }.map(\.path).sorted(), place)
                }
            }
        }
        XCTAssertEqual(results, ["grant", "busy(", "inval"], "Every kind of answer was compared.")
    }

    func testPathsAreNormalizedInsideTheWorktree() {
        XCTAssertEqual(WorktreePath.normalize("notes.md"), "notes.md")
        XCTAssertEqual(WorktreePath.normalize("./docs//guide.md\n"), "docs/guide.md")
        XCTAssertEqual(WorktreePath.normalize("src/./a.swift"), "src/a.swift")
        XCTAssertEqual(WorktreePath.normalize(" a.txt"), " a.txt", "Spaces can be part of a file name.")
        XCTAssertEqual(WorktreePath.normalize(" a.txt ", rules: .posix), " a.txt ")
        XCTAssertNil(WorktreePath.normalize(" a.txt ", rules: .windows), "Windows would open \" a.txt\".")
        for outside in ["", "  ", "/etc/passwd", "~/x", "../x", "a/../../x", "a/..", ".git/config", "a/.git/HEAD",
                        ".GIT/config", "a/.Git/HEAD", ".gIt", ".", "a\0b", "src/", "a\nb"] {
            XCTAssertNil(WorktreePath.normalize(outside), outside)
        }
    }

    func testSymlinksPointingOutsideAreCaught() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("worktree-\(UUID().uuidString)")
        let root = sandbox.appendingPathComponent("work"), outside = sandbox.appendingPathComponent("outside")
        try fm.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        try link(root.appendingPathComponent("out"), to: outside.path)
        try link(root.appendingPathComponent("up"), to: "../outside")
        try link(root.appendingPathComponent("dangling"), to: outside.appendingPathComponent("not-yet").path)
        try link(root.appendingPathComponent("docs"), to: "src")

        XCTAssertTrue(WorktreePath.staysInside("src/new.swift", root: root))
        XCTAssertTrue(WorktreePath.staysInside("docs/new.md", root: root), "A link to a folder inside is fine.")
        var table = FileLockTable(root: root)
        XCTAssertEqual(table.claim(["docs/new.md"], for: a), .granted(["src/new.md"]))
        XCTAssertEqual(table.claim(["src/new.md"], for: b), .busy(["src/new.md": a]))
        XCTAssertEqual(table.holder(of: "docs/new.md"), a)
        XCTAssertTrue(table.release("src/new.md", for: a))
        XCTAssertTrue(WorktreePath.staysInside("brand/new/file.txt", root: root))
        XCTAssertFalse(WorktreePath.staysInside("out/x.txt", root: root))
        XCTAssertFalse(WorktreePath.staysInside("up/x.txt", root: root))
        XCTAssertFalse(WorktreePath.staysInside("dangling", root: root), "Writing through it would land outside.")
    }

    func testSymlinkLoopsAreNotInside() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("loop-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try link(root.appendingPathComponent("a"), to: "b")
        try link(root.appendingPathComponent("b"), to: "a")
        XCTAssertFalse(WorktreePath.staysInside("a/x", root: root))
    }

    func testCaseAndUnicodeSpellingsShareOneLock() {
        // APFS treats these as one file, so they must be one lock.
        XCTAssertEqual(WorktreePath.lockKey("Notes.md"), WorktreePath.lockKey("notes.MD"))
        XCTAssertEqual(WorktreePath.lockKey("caf\u{E9}.txt"), WorktreePath.lockKey("cafe\u{301}.txt"))
        var table = FileLockTable(root: virtualRoot)
        XCTAssertEqual(table.claim(["Notes.md"], for: a), .granted(["Notes.md"]))
        XCTAssertEqual(table.claim(["notes.md"], for: b), .busy(["Notes.md": a]))
    }

    func testClaimsAreAllOrNothing() {
        var table = FileLockTable(root: virtualRoot)
        XCTAssertEqual(table.claim(["a.txt"], for: a), .granted(["a.txt"]))
        XCTAssertEqual(table.claim(["b.txt", "a.txt"], for: b), .busy(["a.txt": a]))
        XCTAssertNil(table.holder(of: "b.txt"), "Nothing is claimed when one file is busy.")
        XCTAssertEqual(table.claim(["b.txt", "../c"], for: b), .invalid(["../c"]))
        XCTAssertNil(table.holder(of: "b.txt"), "Nothing is claimed when one path is invalid.")
    }

    func testATaskMayClaimWhatItAlreadyHolds() {
        var table = FileLockTable(root: virtualRoot)
        _ = table.claim(["a.txt"], for: a)
        XCTAssertEqual(table.claim(["a.txt", "b.txt", "./b.txt"], for: a), .granted(["a.txt", "b.txt"]))
        XCTAssertEqual(table.paths(heldBy: a), ["a.txt", "b.txt"])
    }

    func testOnlyTheHolderCanRelease() {
        var table = FileLockTable(root: virtualRoot)
        _ = table.claim(["a.txt"], for: a)
        XCTAssertFalse(table.release("a.txt", for: b))
        XCTAssertEqual(table.holder(of: "a.txt"), a)
        XCTAssertTrue(table.release("A.TXT", for: a))
        XCTAssertNil(table.holder(of: "a.txt"))
        XCTAssertEqual(table.claim(["a.txt"], for: b), .granted(["a.txt"]))
    }

    func testReleaseAllAndClear() {
        var table = FileLockTable(root: virtualRoot)
        _ = table.claim(["a.txt", "b.txt"], for: a)
        _ = table.claim(["c.txt"], for: b)
        XCTAssertEqual(table.releaseAll(for: a), ["a.txt", "b.txt"])
        XCTAssertEqual(table.holder(of: "c.txt"), b)
        table.clear()
        XCTAssertTrue(table.isEmpty)
    }
}
