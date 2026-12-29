#if os(Windows)
import AIROOMFiles
import AIROOMProcesses
import Foundation
import XCTest
@testable import AIROOMCore

/// Exercise real NTFS paths without changing TEMP for the rest of the test process.
final class WindowsCLIDirectoryTests: XCTestCase {
    private let files = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("cwd-\(UUID().uuidString.prefix(12))", isDirectory: true)
    private var source: URL { root.appendingPathComponent("site", isDirectory: true) }
    private var missing: URL { root.appendingPathComponent("not-a-model.exe") }

    override func setUpWithError() throws {
        try files.createPrivateDirectory(root)
        try files.createPrivateDirectory(source)
        try Data("fixture".utf8).write(to: source.appendingPathComponent("note.txt"))
    }

    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func directory(_ units: Int, ending: [String] = []) throws -> (base: URL, work: URL) {
        let padding = units - root.path.utf16.count - 1 - ending.reduce(0) { $0 + 1 + $1.utf16.count }
        let prefix = "茶🍵\(UUID().uuidString.prefix(8))"
        guard padding >= prefix.utf16.count, padding <= 255 else { throw CocoaError(.fileWriteInvalidFileName) }
        let name = prefix + String(repeating: "w", count: padding - prefix.utf16.count)
        try WindowsFileFixture.makeFolder(named: name, in: root)
        let base = root.appendingPathComponent(name, isDirectory: true)
        var folder = base
        for part in ending {
            try WindowsFileFixture.makeFolder(named: part, in: folder)
            folder.appendPathComponent(part, isDirectory: true)
        }
        XCTAssertEqual(folder.path.utf16.count, units)
        return (base, folder)
    }

    private struct Probe: StagedCLI {
        let agent = Executor.claude
        let temporary: URL
        func copy(for attempt: CLIAttempt) -> CLICopy { CLICopy(temporary: temporary) }
        func run(_ attempt: CLIAttempt, in folder: URL) throws -> CLIRunResult {
            if !attempt.access.editsInPlace {
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("note.txt")), Data("fixture".utf8))
            }
            return CLIRunResult(text: folder.path)
        }
    }

    private func attempt(_ cwd: URL, _ access: ExecutionAccess) -> CLIAttempt {
        CLIAttempt(member: .claude, binary: missing, cwd: cwd, prompt: "fixture", language: .english, access: access,
                   options: CLIRunOptions(), cancellation: CLIRunCancellation(), delivered: {}, onUpdate: { _ in })
    }

    private func checkLaunch(_ folder: URL, length: Int) throws {
        XCTAssertEqual(folder.path.utf16.count, length)
        let staged = attempt(folder, .stagedWrite)
        let probe = Probe(temporary: root)
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:/Windows"
        let binary = URL(fileURLWithPath: system).appendingPathComponent("System32/cmd.exe")
        let child = ChildProcess(executable: binary, arguments: ["/d", "/c", "exit 0"], directory: folder)
        if length == 258 {
            XCTAssertEqual(try staged.staged(probe).text, folder.path)
            XCTAssertEqual(try child.runReadingOutput(timeout: 20) { _ in }, 0)
        } else {
            XCTAssertThrowsError(try staged.staged(probe)) {
                XCTAssertEqual($0 as? WindowsCopyBudget, WindowsCopyBudget(file: PathRules.windows.native(folder.path), excess: 1))
            }
            XCTAssertThrowsError(try child.runReadingOutput(timeout: 20) { _ in }) {
                XCTAssertEqual(($0 as? WindowsWorkingDirectoryLimit)?.excess, 1)
                XCTAssertTrue($0.localizedDescription.contains("1 character too long"), $0.localizedDescription)
                XCTAssertFalse($0.localizedDescription.contains("UTF-16"))
            }
        }
    }

    func testOldDeskAndPersonalFolderRemainAccessibleAtTheLaunchBoundary() throws {
        for length in [258, 259] {
            let topic = UUID()
            let old = try directory(length, ending: ["copies", topic.uuidString, "work"])
            try WindowsFileFixture.makeFolder(named: "baseline", in: old.work.deletingLastPathComponent())
            try WindowsFileFixture.makeFolder(named: "long-child", in: old.work)
            let desk = try DeskWorkspace(root: old.base)
            let work = try desk.workingFolder(topic: topic, agent: .claude, original: source.path)
            XCTAssertEqual(work.path, old.work.path)
            try checkLaunch(work, length: length)
            XCTAssertEqual(try desk.existingCopy(topic: topic)?.path, work.path)
            XCTAssertEqual(try files.children(of: work).map(\.lastPathComponent), ["long-child"])

            let home = try directory(length, ending: ["members", MemberID.claude.handle, "home"])
            let personal = try DeskWorkspace(root: home.base).workingFolder(topic: topic, agent: .claude, original: "")
            XCTAssertEqual(personal.path, home.work.path)
            try checkLaunch(personal, length: length)
        }
    }

    func testReopenedIntegrationRoundReusesItsLegacyDirectoryWithoutAChildPathScan() throws {
        for length in [258, 259] {
            let flow = UUID(), round = UUID()
            let old = try directory(length, ending: ["flows", flow.uuidString, "rounds", round.uuidString, "work"])
            try WindowsFileFixture.makeFolder(named: "baseline", in: old.work.deletingLastPathComponent())
            try WindowsFileFixture.makeFolder(named: "long-child", in: old.work)
            let project = try ProjectWorkspace(root: old.base, flowID: flow)
            let work = try project.roundFolder(round, original: source.path)
            XCTAssertEqual(work.path, old.work.path)
            try checkLaunch(work, length: length)
            XCTAssertTrue(project.hasWholeRound(round))
            XCTAssertEqual(try files.children(of: work).map(\.lastPathComponent), ["long-child"])
        }
    }

    func testReadOnlyUsesTheShortActualDirectoryAndCleansUpOnPathFailure() throws {
        let temp = try directory(182).work
        let probe = Probe(temporary: temp)
        let read = attempt(source, .readOnly)
        let path = try read.staged(probe).text
        XCTAssertTrue(path.hasPrefix(temp.path))
        XCTAssertLessThan(path.utf16.count, 259)
        XCTAssertTrue(try files.children(of: temp).isEmpty)

        let name = String(repeating: "a", count: 70) + ".txt"
        try Data("too deep".utf8).write(to: source.appendingPathComponent(name))
        XCTAssertThrowsError(try read.staged(probe)) {
            XCTAssertEqual($0 as? WindowsCopyBudget, WindowsCopyBudget(file: name, excess: path.utf16.count + 1 + name.utf16.count - 259))
        }
        XCTAssertTrue(try files.children(of: temp).isEmpty)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent(name)), Data("too deep".utf8))
    }

    func testCodexRejectsBothInheritedAndScratchDirectoriesBeforeLaunching() async throws {
        let temp = try directory(230).work
        let inherited = try directory(259).work
        let runner = CodexAppServerRunner(pdfRenderer: UnexpectedPDFRenderer(), pdfFiles: LocalPDFPageFiles(), scratchRoot: temp)
        for access in [ExecutionAccess.inPlace, .readOnly] {
            do {
                _ = try await runner.run(id: UUID(), binary: missing, cwd: access == .inPlace ? inherited : source,
                                         prompt: "fixture", access: access, onUpdate: { _ in })
                XCTFail("No app-server should be launched")
            } catch let failure as WindowsCopyBudget {
                let prefix = PathRules.windows.native((access == .inPlace ? inherited : temp).path)
                XCTAssertTrue(failure.file.hasPrefix(prefix))
                XCTAssertEqual(failure.excess, failure.file.utf16.count - 258)
                XCTAssertGreaterThan(failure.excess, 0)
            }
        }
        XCTAssertTrue(try files.children(of: temp).isEmpty)
    }

    func testDeepSeekKeepsThePreviousSessionAddressAndShortensOnlyAnUnusableOne() throws {
        let key = DeepSeekHarness.copyKey(member: .claude, folder: source)
        for temp in [root, try directory(182).work] {
            let old = temp.appendingPathComponent("airoom-readonly-dsh-\(key)/\(DeepSeekHarness.stableCopyID)/work")
            var paths: [String] = []
            for _ in 0..<2 {
                let copy = CLICopy(temporary: temp, deepSeekKey: key)
                defer { copy.remove() }
                let work = try copy.prepare(source: source, cancellation: CLIRunCancellation())
                paths.append(work.path)
                if old.path.utf16.count <= 258 { XCTAssertEqual(work.path, old.path) }
                else {
                    XCTAssertTrue(work.path.contains("ad-\(key)"))
                    XCTAssertLessThan(work.path.utf16.count, 259)
                }
            }
            XCTAssertEqual(paths.first, paths.last)
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(paths.first)))
        }
    }

    func testResumingDeepSeekKeepsAnExistingDeepFileWithTheOriginalCwd() throws {
        let temp = try directory(156).work
        let key = DeepSeekHarness.copyKey(member: .claude, folder: source)
        let name = String(repeating: "a", count: 40) + ".txt"
        try Data("original".utf8).write(to: source.appendingPathComponent(name))
        let copy = CLICopy(temporary: temp, deepSeekKey: key)
        defer { copy.remove() }
        let work = try copy.prepare(source: source, cancellation: CLIRunCancellation())
        XCTAssertEqual(work.path, temp.appendingPathComponent("airoom-readonly-dsh-\(key)/\(DeepSeekHarness.stableCopyID)/work").path)
        let file = work.appendingPathComponent(name)
        XCTAssertGreaterThan(file.path.utf16.count, 259)
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).data, Data("original".utf8))
    }

    func testFreshDeepSeekCanUseAShortSlotWhenNumberedSlotsExceedTheCwdLimit() throws {
        let key = DeepSeekHarness.copyKey(member: .claude, folder: source)
        for length in [223, 224] {
            let temp = try directory(length).work
            let builder = WindowsDeepSeekCopies(temporary: temp, extra: { 17 })
            let blocked = ["ad-"] + (length == 223 ? (1...9).map { "ad\($0)-" } : [])
            var occupied: [URL: TransactionFiles.Entry] = [:]
            for prefix in blocked {
                let directory = temp.appendingPathComponent(prefix + key, isDirectory: true)
                try files.createPrivateDirectory(directory)
                occupied[directory] = try XCTUnwrap(files.entry(at: directory))
            }
            let request = attempt(source, .readFiles)
            let slot = try builder.reserve(for: request)
            defer { slot.remove() }
            let work = try slot.prepare(source: source, cancellation: request.cancellation)
            XCTAssertTrue(work.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent.hasPrefix("ax-"))
            XCTAssertEqual(work.path.utf16.count, length + 34)
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(work.appendingPathComponent("note.txt")).data, Data("fixture".utf8))
            for (folder, original) in occupied { XCTAssertEqual(try files.entry(at: folder), original) }
        }
        let over = WindowsDeepSeekCopies(temporary: try directory(225).work, extra: { 17 })
        XCTAssertThrowsError(try over.reserve(for: attempt(source, .readFiles))) { error in
            XCTAssertEqual((error as? WindowsCopyBudget)?.excess, 1)
        }
    }

    func testCancelledOrCompetingCopyCannotRemoveAnotherRequestsRoot() throws {
        let key = DeepSeekHarness.copyKey(member: .claude, folder: source)
        let first = CLICopy(temporary: root, deepSeekKey: key)
        defer { first.remove() }
        let work = try first.prepare(source: source, cancellation: CLIRunCancellation())
        for cancel in [true, false] {
            let other = CLICopy(temporary: root, deepSeekKey: key)
            let token = CLIRunCancellation()
            if cancel { token.cancel() }
            XCTAssertThrowsError(try other.prepare(source: source, cancellation: token))
            other.remove()
            XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("note.txt")), Data("fixture".utf8))
        }
    }
}
#endif
