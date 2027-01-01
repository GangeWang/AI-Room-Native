#if os(Windows)
import AIROOMFiles
import AIROOMProcesses
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// Real files, real handles and real processes that end in the middle of a step.
final class WindowsDeepSeekLeaseTests: XCTestCase {
    private typealias Rules = DeepSeekCopyLease<WindowsRecycleFiles.Stamp>
    private typealias Issue = DeepSeekCopyIssue
    private let fm = FileManager.default
    private let files = TransactionFiles()
    private var root = FileManager.default.temporaryDirectory.appendingPathComponent("l-\(UUID().uuidString.prefix(8))", isDirectory: true)
    private var temporary: URL { root.appendingPathComponent("t", isDirectory: true) }
    private var source: URL { root.appendingPathComponent("s", isDirectory: true) }
    private var key: String { DeepSeekHarness.copyKey(member: .claude, folder: source) }

    override func setUpWithError() throws {
        if let orders = Orders.current { root = orders.root; return }
        for folder in [root, temporary, source] { try files.createPrivateDirectory(folder) }
        for number in 1...3 { try Data("file \(number)".utf8).write(to: source.appendingPathComponent("\(number).txt")) }
    }

    override func tearDownWithError() throws {
        if Orders.current == nil { try WorkspaceCopies().remove(root) }
    }

    // MARK: Fixture

    /// Real file operations, with something happening before or after one of them.
    private struct Hooked: DeepSeekLeaseIO {
        enum Event: String { case pin, lease, look, names, examined, known, make, madeAside, place, placed, check, moveAside, movedAside, erase, erased }
        let on: @Sendable (Event, URL) throws -> Void

        func lease(_ file: URL) throws -> WindowsFileLease {
            try on(.lease, file)
            return try WindowsFileLease(file)
        }
        func look(at lease: URL, limit: Int) throws -> WindowsFileLease.Look {
            try on(.look, lease)
            return try WindowsFileLease.look(lease, limit: limit)
        }
        func names(in directory: URL, startingWith prefix: String) throws -> [String] {
            try on(.names, directory)
            return try TransactionFiles().names(in: directory, startingWith: prefix)
        }
        func makeDirectory(_ directory: URL) throws -> WindowsNewDirectory {
            try on(.make, directory)
            let folder = try WindowsNewDirectory(directory)
            try on(.madeAside, directory)
            return folder
        }
        func place(_ folder: WindowsNewDirectory, at slot: URL) throws {
            try on(.place, slot)
            try folder.move(to: slot)
            try on(.placed, slot)
        }
        func withDirectory<T>(_ directory: URL, under root: URL, _ body: (Stamp) throws -> T) throws -> T {
            try on(.pin, directory)
            return try WindowsRecycleFiles.withDirectory(directory, under: root, body)
        }
        func identity(of url: URL) throws -> Stamp {
            try on(.examined, url)
            let found = try WindowsRecycleFiles.identity(of: url)
            try on(.known, url)
            return found
        }
        func checkReaders(_ item: URL) throws {
            try on(.check, item)
            try WindowsRecycleFiles.checkReaders(item)
        }
        func move(_ item: URL, to target: URL, matching stamp: Stamp) throws {
            try on(.moveAside, target)
            try WindowsRecycleFiles.move(item, to: target, matching: stamp)
            try on(.movedAside, target)
        }
        func eraseUnread(_ item: URL, matching stamp: Stamp) throws {
            try on(.erase, item)
            try WindowsRecycleFiles.erase(item, matching: stamp, unread: true)
            try on(.erased, item)
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    private func copies(_ io: any DeepSeekLeaseIO = NativeDeepSeekLeaseIO(), clock: Clock = Clock()) -> WindowsDeepSeekCopies {
        WindowsDeepSeekCopies(temporary: temporary, clock: { clock.now }, recycling: io)
    }

    private func attempt(resume: Bool = false, in folder: URL? = nil) -> CLIAttempt {
        var options = CLIRunOptions()
        if resume { options.session = SessionPlan(resumeID: "s-1", fallbackPrompt: "all") }
        return CLIAttempt(member: .claude, binary: root, cwd: folder ?? source, prompt: "", language: .english, access: .readFiles,
                          options: options, cancellation: CLIRunCancellation(), delivered: {}, onUpdate: { _ in })
    }

    /// The name of a slot, as the runner gives it.
    private func name(_ slot: UInt32) -> String {
        CLICopy(temporary: temporary, deepSeekKey: key, alternate: slot).storage.lastPathComponent
    }
    private func place(_ name: String) -> URL { temporary.appendingPathComponent(name, isDirectory: true) }
    private func lease(_ name: String) -> URL { temporary.appendingPathComponent(DeepSeekCopyNames.lease(name)) }
    private func aside(_ name: String) -> URL { place(DeepSeekCopyNames.aside(name)) }
    private func names() throws -> [String] { try files.children(of: temporary).map(\.lastPathComponent).sorted() }
    private func leftovers() -> [String: Issue] {
        Dictionary(uniqueKeysWithValues: WindowsDeepSeekLeases(temporary: temporary).leftovers().map { ($0.location.lastPathComponent, $0.issue) })
    }

    /// One whole request. Returns the folder's name after everything ran as usual.
    @discardableResult
    private func ask(_ copies: WindowsDeepSeekCopies? = nil, resume: Bool = false, _ during: (CLICopy) throws -> Void = { _ in }) throws -> String {
        let request = attempt(resume: resume)
        let copy = try (copies ?? self.copies()).reserve(for: request)
        defer { copy.remove() }
        let work = try copy.prepare(source: source, cancellation: request.cancellation)
        XCTAssertEqual(try files.children(of: work).map(\.lastPathComponent).sorted(), ["1.txt", "2.txt", "3.txt"])
        try during(copy)
        return copy.storage.lastPathComponent
    }

    private func fill(_ folder: URL) throws {
        for half in ["baseline", "work"] {
            let part = folder.appendingPathComponent("D5/\(half)", isDirectory: true)
            try fm.createDirectory(at: part, withIntermediateDirectories: true)
            for number in 1...3 { try Data("file \(number)".utf8).write(to: part.appendingPathComponent("\(number).txt")) }
        }
    }

    private func sweep() { WindowsDeepSeekLeases(temporary: temporary).sweep(sparing: source) }

    /// The disk after a crash during a run, without the crash. The real ones are tested below.
    private func leave(_ name: String, aside moved: Bool = false) throws {
        let folder = moved ? aside(name) : place(name)
        try fill(folder)
        try Rules.encode(WindowsRecycleFiles.identity(of: folder), name: name).write(to: lease(name))
    }

    private struct Item: Equatable { let number, upper: UInt64, bytes: Data? }

    /// Everything below the folder by name, identity and content, without following a link.
    private func snapshot(_ folder: URL) throws -> [String: Item] {
        var found: [String: Item] = [:]
        func visit(_ folder: URL, _ prefix: String) throws {
            for child in try files.children(of: folder) {
                let name = prefix + child.lastPathComponent
                guard let entry = try files.entry(at: child) else { continue }
                found[name] = Item(number: entry.number, upper: entry.upperNumber, bytes: entry.kind == .regular ? try files.read(child) : nil)
                if entry.kind == .directory { try visit(child, name + "/") }
            }
        }
        try visit(folder, "")
        return found
    }

    private func size(_ folder: URL) throws -> [Int] {
        let content = try snapshot(folder).values.compactMap(\.bytes)
        return [content.count, content.reduce(0) { $0 + $1.count }]
    }

    // MARK: Other processes

    /// What a second process of this test program is to do.
    private struct Orders {
        private static let variable = "AIROOM_TEST_LEASE_CHILD"
        let task: String, number: Int, root: URL

        static var current: Orders? {
            guard let parts = ProcessInfo.processInfo.environment[variable]?.components(separatedBy: "|"), parts.count == 3 else { return nil }
            return Orders(task: parts[0], number: Int(parts[1]) ?? 0, root: URL(fileURLWithPath: parts[2], isDirectory: true))
        }

        func start() -> ChildProcess {
            var environment = ProcessInfo.processInfo.environment.filter { ["PATH", "SYSTEMROOT", "TMP", "TEMP"].contains($0.key.uppercased()) }
            environment[Self.variable] = "\(task)|\(number)|\(root.path)"
            let selector = "AIROOMCoreTests.WindowsDeepSeekLeaseTests/testEveryInterruptedStepOfARunIsFinishedByTheNextRequest"
            return ChildProcess(executable: URL(fileURLWithPath: CommandLine.arguments[0]), arguments: [selector], environment: environment)
        }
    }

    /// Without any cleaning up, as in a crash or when the owner ends the task.
    private static func die() -> Never {
        TerminateProcess(GetCurrentProcess(), 99)
        fatalError()
    }

    @discardableResult
    private func child(_ task: String, _ number: Int = 0, exits expected: Int32 = 99, line: UInt = #line) throws -> Bool {
        var output = Data()
        // Only against one that hangs. The deep folders take a busy computer most of a minute.
        let code = try Orders(task: task, number: number, root: root).start().runReadingOutput(timeout: 180) { output.append($0) }
        XCTAssertEqual(code, expected, "\(task): \(String(decoding: output.suffix(2000), as: UTF8.self))", line: line)
        return code == expected
    }

    private var ready: URL { root.appendingPathComponent("ready") }
    private var go: URL { root.appendingPathComponent("go") }

    private func wait(for file: URL, line: UInt = #line) throws {
        let end = Date.now + 30
        while !fm.fileExists(atPath: file.path) {
            guard Date.now < end else { XCTFail("\(file.lastPathComponent) never came", line: line); throw CancellationError() }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    private func pause() throws {
        try Data().write(to: ready)
        try wait(for: go)
    }

    private func perform(_ orders: Orders) throws {
        let task = orders.task
        if task == "race" { return try race(orders.number) }
        if task == "rights" { return try checkMissingRights() }
        if task == "reclaim" {
            // On a thread as small as the product's.
            nonisolated(unsafe) let test = self
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                do { try test.ask() } catch { XCTFail("\(error)") }
                done.signal()
            }
            return done.wait()
        }
        if task == "leased" || task == "wait leased" {
            var removals = 1
            let claim = try XCTUnwrap(WindowsDeepSeekLeases(temporary: temporary).claim(name(0), for: source, removals: &removals, insists: false))
            if task == "leased" { Self.die() }
            try pause()
            XCTAssertNotNil(claim.place())
            return try files.removeEmptyDirectory(place(name(0)))
        }
        let hooked = Hooked { event, url in
            guard event.rawValue == task else { return }
            if event == .erase {
                for part in ["baseline/1.txt", "work/2.txt", "work/3.txt"] {
                    try FileManager.default.removeItem(at: url.appendingPathComponent("D5/" + part))
                }
            }
            Self.die()
        }
        try ask(copies(hooked)) { copy in
            let work = copy.storage.appendingPathComponent("\(DeepSeekHarness.stableCopyID)/work", isDirectory: true)
            switch task {
            case "in use": Self.die()
            case "wait in use":
                try Data("kept".utf8).write(to: work.appendingPathComponent("mine"))
                try pause()
            case "half removed":
                try fm.removeItem(at: work.appendingPathComponent("1.txt"))
                Self.die()
            case "wait half removed":
                try fm.removeItem(at: work.appendingPathComponent("1.txt"))
                try pause()
            case "removed":
                try WorkspaceCopies().remove(copy.storage)
                Self.die()
            default: XCTFail("\(task) never happened")
            }
        }
    }

    // MARK: Interruptions

    func testEveryInterruptedStepOfARunIsFinishedByTheNextRequest() throws {
        if let orders = Orders.current { return try perform(orders) }
        let copy = name(0)
        // The folder that is left, whether it is recorded already, and the files and bytes in it.
        let steps: [(String, String?, Bool, [Int])] = [
            // A folder that is not recorded and in its place yet goes with the process.
            ("leased", nil, false, []), ("madeAside", nil, false, []), ("place", nil, true, []), ("placed", nil, true, []),
            ("in use", copy, true, [6, 36]), ("half removed", copy, true, [5, 30]), ("removed", nil, true, [])
        ]
        for (step, folder, recorded, content) in steps {
            try child(step)
            XCTAssertEqual(try names(), [lease(copy).lastPathComponent, folder].compactMap { $0 }.sorted(), step)
            XCTAssertEqual(try Data(contentsOf: lease(copy)).isEmpty, !recorded, step)
            if let folder { XCTAssertEqual(try size(place(folder)), content, step) }
            XCTAssertEqual(leftovers(), recorded ? folder.map { [$0: .interrupted] } ?? [:] : [:], step)
            XCTAssertEqual(try ask(), copy, step)
            XCTAssertEqual(try names(), [], step)
        }
        // If the power fails, Windows cannot take it along. The record is enough.
        for folder in [place(copy), aside(copy)] {
            try files.createPrivateDirectory(folder)
            try Rules.encode(WindowsRecycleFiles.identity(of: folder), name: copy).write(to: lease(copy))
            XCTAssertEqual(leftovers(), [folder.lastPathComponent: .interrupted])
            XCTAssertEqual(try ask(), copy)
            XCTAssertEqual(try names(), [])
        }
    }

    func testEveryInterruptedStepOfARemovalIsFinishedByTheNextRequest() throws {
        let copy = name(0)
        for (step, spot, content) in [("moveAside", copy, [6, 36]), ("movedAside", aside(copy).lastPathComponent, [6, 36]),
                                      ("erase", aside(copy).lastPathComponent, [3, 18]), ("erased", "", [0, 0])] {
            try leave(copy)
            try child(step)
            XCTAssertEqual(try names(), [spot, lease(copy).lastPathComponent].filter { !$0.isEmpty }.sorted(), step)
            if !spot.isEmpty { XCTAssertEqual(try size(place(spot)), content, step) }
            XCTAssertEqual(leftovers(), spot.isEmpty ? [:] : [spot: .interrupted], step)
            XCTAssertEqual(try ask(), copy, step)
            XCTAssertEqual(try names(), [], step)
        }
    }

    func testACopyInUseByAnotherProcessIsLeftAloneUntilThatProcessIsKilled() throws {
        let other = Orders(task: "wait in use", number: 0, root: root).start()
        try other.run()
        defer { other.endJob() }
        try wait(for: ready)
        let before = try snapshot(place(name(0)))
        XCTAssertEqual(before.values.filter { $0.bytes != nil }.count, 7)
        XCTAssertEqual(try ask { _ in
            XCTAssertEqual(leftovers(), [name(0): .inUse, name(1): .inUse])
        }, name(1))
        // This session has no other place. It starts over, as it always did.
        XCTAssertThrowsError(try ask(resume: true)) { XCTAssertTrue($0 is SessionUnavailable) }
        XCTAssertEqual(try snapshot(place(name(0))), before)
        other.endJob()
        other.waitUntilExit()
        XCTAssertEqual(leftovers(), [name(0): .interrupted])
        XCTAssertEqual(try ask(resume: true), name(0))
        XCTAssertEqual(try names(), [])
    }

    func testAnotherProcessBetweenTwoStepsIsNotDisturbedBySweeping() throws {
        for task in ["wait leased", "wait half removed"] {
            let other = Orders(task: task, number: 0, root: root).start()
            try other.run()
            defer { other.endJob() }
            try wait(for: ready)
            let folder = place(name(0)), before = fm.fileExists(atPath: folder.path) ? try snapshot(folder) : nil
            sweep()
            XCTAssertEqual(try ask(), name(1))
            XCTAssertEqual(leftovers(), [name(0): .inUse])
            XCTAssertEqual(fm.fileExists(atPath: folder.path) ? try snapshot(folder) : nil, before)
            try Data().write(to: go)
            other.waitUntilExit()
            XCTAssertEqual(other.terminationStatus, 0, task)
            XCTAssertEqual(try names(), [], task)
            for file in [ready, go] { try fm.removeItem(at: file) }
        }
    }

    /// Several AI Rooms want the same slots at once and some die on the way.
    private func race(_ number: Int) throws {
        for turn in 0..<30 {
            try ask { copy in
                let mark = copy.storage.appendingPathComponent("owner"), text = Data("\(number)/\(turn)".utf8)
                try text.write(to: mark, options: .withoutOverwriting)
                Thread.sleep(forTimeInterval: Double((turn * 7 + number) % 4) / 1000)
                XCTAssertEqual(try Data(contentsOf: mark), text)
                if number < 4, turn == number * 6 + 4 { Self.die() }
            }
        }
    }

    func testCompetingProcessesNeverMixCopiesAndLeaveNothingBehind() throws {
        let others = (0..<6).map { Orders(task: "race", number: $0, root: root).start() }
        for other in others { try other.run() }
        defer { for other in others { other.endJob() } }
        // The settings page may be open meanwhile. It must neither disturb
        // anybody nor call a copy foreign that only just comes or goes.
        var seen = Set<String>()
        while others.contains(where: \.isRunning) { for issue in leftovers().values { seen.insert("\(issue)") } }
        XCTAssertTrue(seen.isSubset(of: ["inUse", "interrupted"]), "\(seen)")
        for other in others { other.waitUntilExit() }
        XCTAssertEqual(others.map(\.terminationStatus), [99, 99, 99, 99, 0, 0])
        for _ in 0..<5 { try ask() }
        XCTAssertEqual(try names(), [])
    }

    // MARK: Very deep folders

    private func nested(_ folder: URL, _ levels: Int) -> URL {
        URL(fileURLWithPath: folder.path + String(repeating: "/d", count: levels), isDirectory: true)
    }

    /// In pieces from the inside out. Every step on a long path costs as much as the path has folders.
    private func nest(_ levels: Int, below folder: URL) throws {
        var inner: URL?
        for start in stride(from: 0, to: levels, by: 200) {
            let piece = root.appendingPathComponent("piece-\(UUID())", isDirectory: true), count = min(200, levels - start)
            try files.createPrivateDirectory(piece)
            for level in 0..<(count - 1) { try WindowsFileFixture.makeFolder(named: "d", in: nested(piece, level)) }
            if let inner { try WindowsFileFixture.moveFolder(inner, to: nested(piece, count)) }
            inner = piece
        }
        if let inner { try WindowsFileFixture.moveFolder(inner, to: nested(folder, 1)) }
    }

    /// Takes a deep tree apart, so that cleaning up after a failure needs no deep call stack either.
    private func flatten(_ levels: Int, below folder: URL) {
        for level in stride(from: levels / 200 * 200, to: 0, by: -200) {
            guard (try? files.entry(at: nested(folder, level))) ?? nil != nil else { continue }
            try? WindowsFileFixture.moveFolder(nested(folder, level), to: root.appendingPathComponent("cut-\(UUID())", isDirectory: true))
        }
    }

    /// The second process shows it if the call stack ends. It would take all other tests along here.
    func testFoldersDeeperThanACallStackAreReclaimedOrLeftAlone() throws {
        for (levels, moved) in [(1_200, false), (2_100, false), (2_100, true)] {
            // Two slots, since a refusal is remembered for a while.
            let copy = name(moved ? 1 : 0), other = name(moved ? 0 : 1)
            try leave(copy, aside: moved)
            let folder = moved ? aside(copy) : place(copy), work = folder.appendingPathComponent("D5/work", isDirectory: true)
            try nest(levels, below: work)
            defer { for folder in [place(copy), aside(copy)] { flatten(levels, below: folder.appendingPathComponent("D5/work", isDirectory: true)) } }
            // Go no further after a failure. The same would happen to this process, with all its other tests.
            guard try child("reclaim", exits: 0) else { return }
            let left = levels < 2_048 ? [] : [folder.lastPathComponent, lease(copy).lastPathComponent].sorted()
            guard try names() == left else { return XCTFail("\(levels) \(moved): \(try names())") }
            if left.isEmpty { continue }
            // Too deep to hold every folder on the way open. Nothing in it is touched, and the request runs.
            XCTAssertEqual(leftovers(), [folder.lastPathComponent: .interrupted])
            XCTAssertEqual(try ask(), other)
            XCTAssertEqual(leftovers(), [folder.lastPathComponent: .tooDeep])
            XCTAssertEqual(try names(), left)
            XCTAssertNotNil(try files.entry(at: nested(work, levels)))
            for file in ["baseline/1.txt", "work/3.txt"] { XCTAssertNotNil(try files.entry(at: folder.appendingPathComponent("D5/" + file))) }
            flatten(levels, below: work)
            try WorkspaceCopies().remove(temporary)
            try files.createPrivateDirectory(temporary)
        }
    }

    // MARK: Readers and rights

    func testAReaderKeepsTheWholeCopyUntilItLetsGo() throws {
        let copy = name(0)
        func attributesOnly(_ url: URL) throws -> () -> Void {
            let handle = PathRules.windows.native(url.path).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw CocoaError(.fileReadUnknown) }
            return { CloseHandle(handle) }
        }
        func workingDirectory(_ folder: URL) throws -> () -> Void {
            let process = ChildProcess(executable: URL(fileURLWithPath: "C:/Windows/System32/cmd.exe"), arguments: ["/d", "/k", "cd>\(PathRules.windows.native(ready.path))"],
                                       directory: folder)
            let input = process.input()
            try process.run()
            // A process enters its folder itself, some time after it was started.
            try wait(for: ready)
            return { process.endJob(); process.waitUntilExit(); try? input.close() }
        }
        let holders: [(String, (URL) throws -> () -> Void)] = [
            ("shares everything", { try WindowsFileFixture.sharingReader(of: $0.appendingPathComponent("1.txt")) }),
            ("shares no deletion", { try WindowsFileFixture.denyDeletion(of: $0.appendingPathComponent("1.txt")) }),
            ("attributes only", { try attributesOnly($0.appendingPathComponent("1.txt")) }),
            ("watcher", { try WindowsFileFixture.watchFolder($0) }), ("working directory", workingDirectory)
        ]
        // Also one that came while the copy was aside after an interruption.
        for (holder, moved) in holders.flatMap({ [($0, false), ($0, true)] }) {
            let clock = Clock(), reader = "\(holder.0), aside: \(moved)", folder = moved ? aside(copy) : place(copy)
            try leave(copy, aside: moved)
            let before = try snapshot(temporary)
            let release = try holder.1(folder.appendingPathComponent("D5/work", isDirectory: true))
            do {
                defer { release() }
                XCTAssertEqual(try ask(copies(clock: clock)), name(1), reader)
                XCTAssertEqual(try snapshot(temporary), before, reader)
                XCTAssertEqual(leftovers(), [folder.lastPathComponent: .busy], reader)
                // The next slot went first before. Tidying alone finds the same.
                clock.now += 600
                WindowsDeepSeekLeases(temporary: temporary, files: NativeDeepSeekLeaseIO(), clock: { clock.now }).sweep(sparing: source)
                XCTAssertEqual(try snapshot(temporary), before, reader)
            }
            if reader.hasPrefix("working directory") { try fm.removeItem(at: ready) }
            clock.now += 600
            XCTAssertEqual(try ask(copies(clock: clock)), copy, reader)
            XCTAssertEqual(try names(), [], reader)
        }
    }

    /// Between the last look and the removal. Not one file may be gone then.
    func testAReaderThatComesAtTheLastMomentKeepsEverything() throws {
        let clock = Clock(), copy = name(0)
        for part in ["baseline/1.txt", "work/3.txt"] {
            try leave(copy)
            let before = try snapshot(place(copy))
            nonisolated(unsafe) var release: (() -> Void)?
            let io = Hooked { event, url in
                if event == .erase { release = try WindowsFileFixture.sharingReader(of: url.appendingPathComponent("D5/" + part)) }
            }
            XCTAssertEqual(try ask(copies(io, clock: clock)), name(1), part)
            XCTAssertNotNil(release)
            XCTAssertEqual(try snapshot(aside(copy)), before, part)
            XCTAssertEqual(leftovers(), [aside(copy).lastPathComponent: .busy], part)
            release?()
            clock.now += 600
            XCTAssertEqual(try ask(copies(clock: clock)), copy, part)
            XCTAssertEqual(try names(), [], part)
        }
    }

    /// The first files are gone already when somebody begins to read the others. Those stay until they are let go.
    func testAFileThatIsBeingReadIsNotRemovedFromUnderItsReader() throws {
        let folder = temporary.appendingPathComponent("many", isDirectory: true)
        for turn in 1...10 {
            try files.createPrivateDirectory(folder)
            let all = (0..<400).map { folder.appendingPathComponent("\($0)") }
            for file in all { try Data("text".utf8).write(to: file) }
            let stamp = try WindowsRecycleFiles.identity(of: folder), ready = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var readers: [(URL, () -> Void)] = []
            DispatchQueue.global().async {
                ready.signal()
                let end = Date.now + 20
                // Gone for certain. A file that is only held for a moment cannot be opened either.
                func isThere(_ file: URL) -> Bool { do { return try TransactionFiles().entry(at: file) != nil } catch { return true } }
                while isThere(all[0]), isThere(all[399]), Date.now < end {}
                for file in all { if let release = try? WindowsFileFixture.sharingReader(of: file) { readers.append((file, release)) } }
                finished.signal()
            }
            ready.wait()
            let result = Result { try WindowsRecycleFiles.erase(folder, matching: stamp, unread: true) }
            finished.wait()
            defer { for (_, release) in readers { release() } }
            // It was faster than the reader: nothing was shown.
            if readers.isEmpty, turn < 10 { continue }
            XCTAssertThrowsError(try result.get()) { XCTAssertEqual(WindowsRecycleFiles.failure($0), .busy) }
            XCTAssertGreaterThan(readers.count, 0)
            XCTAssertLessThan(readers.count, 400)
            for (file, _) in readers { XCTAssertNotNil(try files.entry(at: file), file.lastPathComponent) }
            return
        }
    }

    func testAnIncompleteNormalRemovalIsFinishedLater() throws {
        let clock = Clock()
        var release: (() -> Void)?
        try ask(copies(clock: clock)) { copy in
            release = try WindowsFileFixture.denyDeletion(of: copy.storage.appendingPathComponent("\(DeepSeekHarness.stableCopyID)/work/2.txt"))
        }
        XCTAssertEqual(try names(), [lease(name(0)).lastPathComponent, name(0)])
        XCTAssertEqual(try ask(copies(clock: clock)), name(1))
        XCTAssertEqual(leftovers(), [name(0): .busy])
        release?()
        clock.now += 599
        XCTAssertEqual(try ask(copies(clock: clock)), name(1))
        clock.now += 1
        XCTAssertEqual(try ask(copies(clock: clock)), name(0))
        XCTAssertEqual(try names(), [])
    }

    func testMissingRightsKeepEverythingAndAreReported() throws { try child("rights", exits: 0) }

    /// A session over SSH has the backup privilege switched on, and every
    /// refusal passes unnoticed. Only a process of its own can switch it off.
    private func checkMissingRights() throws {
        var token: HANDLE?
        XCTAssertTrue(OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY), &token))
        for privilege in ["SeBackupPrivilege", "SeRestorePrivilege"] {
            var state = TOKEN_PRIVILEGES()
            state.PrivilegeCount = 1
            XCTAssertTrue(privilege.withCString(encodedAs: UTF16.self) { LookupPrivilegeValueW(nil, $0, &state.Privileges.Luid) })
            XCTAssertTrue(AdjustTokenPrivileges(token, false, &state, 0, nil, nil))
        }
        let copy = name(0), clock = Clock()
        for (closed, issue) in [(place(copy), Issue.denied), (place(copy).appendingPathComponent("D5/work"), .denied), (lease(copy), .denied)] {
            try leave(copy)
            let before = try snapshot(temporary), rules = try WindowsFileFixture.rules(of: closed)
            try WindowsFileFixture.setRules("D:P", on: closed)
            XCTAssertEqual(try ask(copies(clock: clock)), name(1), closed.path)
            // Nobody has tried the content yet when the lease itself is closed.
            XCTAssertEqual(leftovers(), [closed == lease(copy) ? closed.lastPathComponent : copy: issue], closed.path)
            try WindowsFileFixture.setRules(rules, on: closed)
            XCTAssertEqual(try snapshot(temporary), before, closed.path)
            clock.now += 600
            XCTAssertEqual(try ask(copies(clock: clock)), copy, closed.path)
            XCTAssertEqual(try names(), [], closed.path)
        }
    }

    // MARK: Not provably ours

    func testAnythingThatIsNotProvablyOursStaysAsItIs() throws {
        let copy = name(0), kept = root.appendingPathComponent("kept", isDirectory: true)
        let edit: (inout Data) -> Void = { $0[60] ^= 1 }
        func record(_ change: (inout Data) -> Void) throws {
            var bytes = try Data(contentsOf: lease(copy))
            change(&bytes)
            try bytes.write(to: lease(copy))
        }
        let cases: [(String, Issue, String, () throws -> Void)] = [
            ("no lease", .noRecord, copy, { try self.fm.removeItem(at: self.lease(copy)) }),
            ("empty folder without a lease", .noRecord, copy, {
                try WorkspaceCopies().remove(self.temporary); for folder in [self.temporary, self.place(copy)] { try self.files.createPrivateDirectory(folder) }
            }),
            ("replaced folder", .replaced, copy, { try self.fm.moveItem(at: self.place(copy), to: kept); try self.fill(self.place(copy)) }),
            ("file", .notAFolder, copy, { try self.fm.moveItem(at: self.place(copy), to: kept); try Data([1]).write(to: self.place(copy)) }),
            ("junction", .notAFolder, copy, {
                try self.fm.moveItem(at: self.place(copy), to: kept); try WindowsFileFixture.junction(at: self.place(copy), to: kept)
            }),
            ("damaged", .damagedRecord, copy, { try record(edit) }),
            ("truncated", .damagedRecord, copy, { try record { $0.removeLast(20) } }),
            ("oversized", .damagedRecord, copy, { try record { $0 += Data(repeating: 32, count: 4096) } }),
            ("damaged, nothing else", .damagedRecord, lease(copy).lastPathComponent, { try record(edit); try WorkspaceCopies().remove(self.place(copy)) }),
            ("record for another slot", .damagedRecord, copy, {
                try Rules.encode(WindowsRecycleFiles.identity(of: self.place(copy)), name: self.name(2)).write(to: self.lease(copy))
            }),
            ("folder as the lease", .damagedRecord, lease(copy).lastPathComponent, {
                try self.fm.removeItem(at: self.lease(copy)); try self.fill(self.lease(copy))
            }),
            ("junction as the lease", .damagedRecord, lease(copy).lastPathComponent, {
                try self.fm.removeItem(at: self.lease(copy)); try self.fill(kept); try WindowsFileFixture.junction(at: self.lease(copy), to: kept)
            }),
            ("link to a good record as the lease", .damagedRecord, lease(copy).lastPathComponent, {
                let record = kept.appendingPathComponent("record")
                try self.files.createPrivateDirectory(kept); try self.fm.moveItem(at: self.lease(copy), to: record)
                try RecycleLinkFixture.link(self.lease(copy), to: record.path, directory: false)
            }),
            ("second name of the lease", .damagedRecord, lease(copy).lastPathComponent, {
                try self.files.linkExclusive(from: self.lease(copy), to: self.root.appendingPathComponent("second"))
            }),
            ("something else aside", .replaced, aside(copy).lastPathComponent, { try self.fill(self.aside(copy)) }),
            ("empty folder aside", .replaced, aside(copy).lastPathComponent, { try self.files.createPrivateDirectory(self.aside(copy)) }),
            ("file aside", .notAFolder, aside(copy).lastPathComponent, { try Data([1]).write(to: self.aside(copy)) }),
            ("empty folder aside without a lease", .noRecord, aside(copy).lastPathComponent, {
                try WorkspaceCopies().remove(self.place(copy)); try self.fm.removeItem(at: self.lease(copy)); try self.files.createPrivateDirectory(self.aside(copy))
            }),
            ("empty folder aside with an empty lease", .noRecord, aside(copy).lastPathComponent, {
                try WorkspaceCopies().remove(self.place(copy)); try record { $0 = Data() }; try self.files.createPrivateDirectory(self.aside(copy))
            }),
            ("something else aside without a lease", .noRecord, aside(copy).lastPathComponent, {
                try WorkspaceCopies().remove(self.place(copy)); try self.fm.removeItem(at: self.lease(copy)); try self.fill(self.aside(copy))
            })
        ]
        for (label, issue, spot, arrange) in cases {
            try leave(copy)
            try arrange()
            var before = try snapshot(temporary)
            let target = fm.fileExists(atPath: kept.path) ? try snapshot(kept) : nil
            XCTAssertEqual(leftovers(), [spot: issue], label)
            for _ in 0..<2 {
                XCTAssertEqual(try ask(), name(1), label)
                sweep()
            }
            // The empty file said nothing, as below.
            if label.hasSuffix("an empty lease") { XCTAssertEqual(before.removeValue(forKey: lease(copy).lastPathComponent)?.bytes, Data()) }
            XCTAssertEqual(try snapshot(temporary), before, label)
            XCTAssertEqual(leftovers(), [spot: issue], label)
            if let target { XCTAssertEqual(try snapshot(kept), target, label) }
            try WorkspaceCopies().remove(temporary)
            try files.createPrivateDirectory(temporary)
            for item in [kept, root.appendingPathComponent("second")] where fm.fileExists(atPath: item.path) { try WorkspaceCopies().remove(item) }
        }
    }

    func testAFolderPutInPlaceAfterTheDecisionStaysAsItIs() throws {
        let copy = name(0), kept = root.appendingPathComponent("kept", isDirectory: true), clock = Clock()
        // Also right after the decision, when asking for the identity once more would accept the new folder.
        for (step, spot) in [(Hooked.Event.check, place(copy)), (.moveAside, place(copy)), (.known, aside(copy)), (.erase, aside(copy))] {
            try leave(copy)
            let before = try snapshot(place(copy)), theirs = spot.appendingPathComponent("theirs"), times = Counter()
            let io = Hooked { event, url in
                guard event == step, times.count == 0, step != .known || url.lastPathComponent == spot.lastPathComponent else { return }
                times.add()
                try FileManager.default.moveItem(at: spot, to: kept)
                try FileManager.default.createDirectory(at: spot, withIntermediateDirectories: false)
                try Data("theirs".utf8).write(to: theirs)
            }
            XCTAssertEqual(try ask(copies(io, clock: clock)), name(1), step.rawValue)
            clock.now += 600
            XCTAssertEqual(try ask(copies(clock: clock)), name(1), step.rawValue)
            clock.now += 600
            XCTAssertEqual(times.count, 1, step.rawValue)
            XCTAssertEqual(try? Data(contentsOf: theirs), Data("theirs".utf8), step.rawValue)
            XCTAssertEqual(try snapshot(kept), before, step.rawValue)
            for folder in [kept, temporary] { try WorkspaceCopies().remove(folder) }
            try files.createPrivateDirectory(temporary)
        }
    }

    /// Somebody tries to put another folder in the place of the new one, at every moment there is.
    func testOnlyTheFolderThatWasMadeIsEverUsedOrRemoved() throws {
        let kept = root.appendingPathComponent("kept", isDirectory: true)
        for step in [Hooked.Event.madeAside, .place, .placed] {
            nonisolated(unsafe) var made: TransactionFiles.Entry?
            let tries = Counter()
            let io = Hooked { [aside = aside(name(0))] event, url in
                if event == .madeAside { made = try TransactionFiles().entry(at: url) }
                guard event == step else { return }
                tries.add()
                let folder = step == .place ? aside : url
                XCTAssertThrowsError(try FileManager.default.moveItem(at: folder, to: kept), step.rawValue)
                XCTAssertThrowsError(try FileManager.default.removeItem(at: folder), step.rawValue)
            }
            XCTAssertEqual(try ask(copies(io)) { copy in
                XCTAssertNotNil(made)
                XCTAssertEqual(try files.entry(at: copy.storage), made, step.rawValue)
            }, name(0))
            XCTAssertEqual(tries.count, 1, step.rawValue)
            XCTAssertEqual(try names(), [], step.rawValue)
        }
        // While it is used it is not held. Whatever has its place at the end is not ours to remove.
        let theirs = place(name(0)).appendingPathComponent("theirs")
        try ask { copy in
            try fm.moveItem(at: copy.storage, to: kept)
            try fm.createDirectory(at: copy.storage, withIntermediateDirectories: false)
            try Data("theirs".utf8).write(to: theirs)
        }
        XCTAssertEqual(try Data(contentsOf: theirs), Data("theirs".utf8))
        XCTAssertEqual(try snapshot(kept).values.filter { $0.bytes != nil }.count, 6)
        XCTAssertEqual(leftovers(), [name(0): .noRecord])
    }

    func testANewFolderStaysOnlyOnceItIsKept() throws {
        let first = temporary.appendingPathComponent("first", isDirectory: true), second = temporary.appendingPathComponent("second", isDirectory: true)
        do {
            let folder = try WindowsNewDirectory(first)
            XCTAssertThrowsError(try WindowsNewDirectory(first)) { XCTAssertEqual(WindowsRecycleFiles.failure($0), .occupied) }
            try folder.move(to: second)
            XCTAssertTrue(folder.stamp.matches(try XCTUnwrap(files.entry(at: second))))
        }
        XCTAssertEqual(try names(), [], "Nobody kept it.")
        let folder = try WindowsNewDirectory(first)
        try files.createPrivateDirectory(second)
        XCTAssertThrowsError(try folder.move(to: second), "It never replaces a folder.")
        XCTAssertEqual(try WindowsFileFixture.rules(of: first), try WindowsFileFixture.rules(of: second), "The same rights as any other.")
        try folder.keep()
        folder.close()
        XCTAssertEqual(try names(), ["first", "second"])
        XCTAssertThrowsError(try folder.move(to: first))
        // A file in the way is not taken for a folder either.
        let file = temporary.appendingPathComponent("file", isDirectory: false)
        try Data([1]).write(to: file)
        XCTAssertThrowsError(try WindowsNewDirectory(file))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }

    /// The owner may work in a folder that is itself, or is in, what an interruption left.
    func testWhatTheRequestReadsIsNeverMovedOrRemoved() throws {
        let used = "ax-00000000000000aa", other = "ax-00000000000000bb", link = root.appendingPathComponent("link", isDirectory: true)
        for moved in [false, true] {
            let folder = moved ? aside(used) : place(used)
            try leave(used, aside: moved)
            try WindowsFileFixture.junction(at: link, to: folder)
            var sources = [folder, folder.appendingPathComponent("D5/work", isDirectory: true), link.appendingPathComponent("D5", isDirectory: true),
                           URL(fileURLWithPath: folder.path.uppercased(), isDirectory: true)]
            if let short = WindowsFileFixture.shortName(of: folder) { sources.append(place(short)) }
            let before = try snapshot(folder)
            for source in sources {
                let touched = Counter()
                let io = Hooked { event, url in
                    if [.check, .moveAside, .erase].contains(event), url.lastPathComponent.contains(used) { touched.add() }
                }
                try leave(other)
                try copies(io).reserve(for: attempt(in: source)).remove()
                XCTAssertEqual(touched.count, 0, source.path)
                XCTAssertEqual(try snapshot(folder), before, source.path)
                XCTAssertEqual(leftovers(), [folder.lastPathComponent: .interrupted], "Only the other one is gone.")
                // The slot of the request itself, and everything around the copy.
                for source in [source, temporary] {
                    var removals = 1
                    let leases = WindowsDeepSeekLeases(temporary: temporary, files: io, clock: Date.init)
                    XCTAssertNil(leases.claim(used, for: source, removals: &removals, insists: true), source.path)
                    leases.sweep(sparing: source)
                }
                XCTAssertEqual(touched.count, 0, source.path)
                XCTAssertEqual(try snapshot(folder), before, source.path)
            }
            try ask()
            XCTAssertEqual(try names(), [], "Not in the way of anybody else.")
            try fm.removeItem(at: link)
        }
    }

    func testARecordMarkedReadOnlyStillProvesTheCopy() throws {
        // Not while the copy is in use, by whatever rights the file is opened.
        try ask { copy in
            let name = copy.storage.lastPathComponent, before = try snapshot(copy.storage)
            try WindowsFileFixture.setAttributes(lease(name), readOnly: true, hidden: false)
            XCTAssertThrowsError(try WindowsFileLease(lease(name))) { XCTAssertEqual(WindowsRecycleFiles.failure($0), .busy, "\($0)") }
            XCTAssertEqual(leftovers(), [name: .inUse])
            sweep()
            XCTAssertThrowsError(try ask(resume: true)) { XCTAssertTrue($0 is SessionUnavailable) }
            XCTAssertEqual(try snapshot(copy.storage), before)
        }
        XCTAssertEqual(try names(), [])
        // In the slot the request wants, and in one that only tidying finds.
        for copy in [name(0), name(2)] {
            try leave(copy)
            try WindowsFileFixture.setAttributes(lease(copy), readOnly: true, hidden: false)
            XCTAssertEqual(leftovers(), [copy: .interrupted])
            // Whoever is clearing it has the file with fewer rights, and has it alone all the same.
            let before = try snapshot(place(copy)), holder = try WindowsFileLease(lease(copy))
            XCTAssertThrowsError(try WindowsFileLease(lease(copy))) { XCTAssertEqual(WindowsRecycleFiles.failure($0), .busy, "\($0)") }
            XCTAssertEqual(leftovers(), [copy: .inUse])
            XCTAssertEqual(try ask(), name(copy == name(0) ? 1 : 0))
            XCTAssertEqual(try snapshot(place(copy)), before)
            holder.close()
            XCTAssertEqual(try ask(), name(0))
            XCTAssertEqual(try names(), [])
        }
    }

    func testALeaseWithoutAFolderNeverClaimsWhatCameLater() throws {
        try Data().write(to: lease(name(0)))
        try fill(place(name(0)))
        let before = try snapshot(place(name(0)))
        XCTAssertEqual(leftovers(), [name(0): .noRecord])
        XCTAssertEqual(try ask(), name(1))
        XCTAssertEqual(try snapshot(place(name(0))), before)
        // The empty file said nothing. The folder is reported as before.
        XCTAssertEqual(try names(), [name(0)])
        XCTAssertEqual(leftovers(), [name(0): .noRecord])
    }

    func testNoLeaseIsMadeBesideAFolderThatNeverHadOne() throws {
        let foreign = name(0), examined = Counter()
        try fill(place(foreign))
        // Only the holder of a lease examines a folder, so this one never had a lease, not even for a moment.
        let io = Hooked { event, url in if event == .examined, url.lastPathComponent == foreign { examined.add() } }
        try ask(copies(io)) { _ in XCTAssertEqual(try names(), [lease(name(1)).lastPathComponent, name(1), foreign].sorted()) }
        XCTAssertEqual(examined.count, 0)
        XCTAssertEqual(try names(), [foreign])
    }

    func testHintPagesAndOtherTemporaryFilesAreNeverTouched() throws {
        let names = [".airoom-dsh-v2-7.json", "airoom-dsh-slot-0123456789abcdef", "airoom-dsh-\(UUID()).yml", "airoom-readonly-\(UUID())",
                     "ad-notes", "ax-0123456789abcdeZ", ".airoom-dsh-lease-notes.json", ".airoom-dsh-aside-notes"]
        for name in names { try Data(name.utf8).write(to: temporary.appendingPathComponent(name)) }
        try leave(name(0))
        let before = try snapshot(temporary).filter { names.contains($0.key) }
        XCTAssertEqual(before.count, names.count)
        XCTAssertEqual(leftovers(), [name(0): .interrupted])
        XCTAssertEqual(try ask(), name(0))
        XCTAssertEqual(try snapshot(temporary), before)
    }

    // MARK: The request comes first

    func testAFolderOfAnOlderVersionThatArrivesInBetweenSurvives() throws {
        let theirs = place(name(0)).appendingPathComponent("theirs")
        let io = Hooked { event, url in
            guard event == .place, url.lastPathComponent == theirs.deletingLastPathComponent().lastPathComponent else { return }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try Data("theirs".utf8).write(to: theirs)
        }
        XCTAssertEqual(try ask(copies(io)), name(1))
        XCTAssertEqual(try Data(contentsOf: theirs), Data("theirs".utf8))
        XCTAssertEqual(try names(), [name(0)])
        XCTAssertEqual(leftovers(), [name(0): .noRecord])
    }

    func testAMoveThatHappenedButReportsAFailureLosesNeitherTheRequestNorTheCopy() throws {
        let first = name(0)
        let io = Hooked { event, url in
            if event == .placed, url.lastPathComponent == first { throw CocoaError(.fileWriteUnknown) }
        }
        XCTAssertEqual(try ask(copies(io)) { _ in
            // The folder that was not handed over went by itself, so its slot is free for a new one without a lease.
            XCTAssertEqual(try names(), [first])
        }, first)
        XCTAssertEqual(try names(), [])
    }

    func testARequestStillRunsWithoutAnyLease() throws {
        struct Refused: Error {}
        XCTAssertEqual(try ask(copies(Hooked { event, _ in if event == .pin { throw Refused() } })) { _ in
            XCTAssertEqual(try names(), [name(0)])
        }, name(0))
        XCTAssertEqual(try names(), [])
        // Nothing can be recorded and no folder can be moved into its place.
        XCTAssertEqual(try ask(copies(Hooked { event, _ in if event == .place { throw Refused() } })), name(0))
        XCTAssertEqual(try names(), [])
        // A program holds the very file that would become the lease.
        try Data("theirs".utf8).write(to: lease(name(0)))
        let release = try WindowsFileFixture.denyDeletion(of: lease(name(0)))
        defer { release() }
        XCTAssertEqual(try ask(resume: true), name(0))
        XCTAssertEqual(try Data(contentsOf: lease(name(0))), Data("theirs".utf8))
    }

    func testEachFailureOfTheDiskLeavesTheRequestAndTheCopies() throws {
        struct Refused: Error {}
        let left = name(3), clock = Clock()
        try leave(left)
        var before = try snapshot(temporary)
        for step in [Hooked.Event.lease, .names, .examined, .check, .moveAside] {
            let times = Counter()
            let io = Hooked { event, _ in if event == step { times.add(); throw Refused() } }
            XCTAssertEqual(try ask(copies(io, clock: clock)), name(0), step.rawValue)
            XCTAssertGreaterThan(times.count, 0, step.rawValue)
            XCTAssertEqual(try snapshot(temporary), before, step.rawValue)
            clock.now += 600
        }
        // Only the folder of the request itself cannot be made with a lease. Tidying up goes on.
        XCTAssertEqual(try ask(copies(Hooked { event, _ in if event == .make { throw Refused() } }, clock: clock)) { _ in
            XCTAssertEqual(try names(), [name(0)])
        }, name(0))
        XCTAssertEqual(try names(), [])
        try leave(left)
        before = try snapshot(temporary)
        func reported(_ step: Hooked.Event, _ error: any Error) -> [String: Issue] {
            let leases = WindowsDeepSeekLeases(temporary: temporary, files: Hooked { event, _ in if event == step { throw error } }, clock: Date.init)
            return Dictionary(uniqueKeysWithValues: leases.leftovers().map { ($0.location.lastPathComponent, $0.issue) })
        }
        // Not knowing is not the same as having found nothing.
        for step in [Hooked.Event.names, .pin] { XCTAssertEqual(reported(step, Refused()), ["t": .unsearchable], step.rawValue) }
        XCTAssertEqual(reported(.look, Refused()), [lease(left).lastPathComponent: .unavailable])
        XCTAssertEqual(reported(.names, WindowsRecycleFiles.Failure.missing), [:])
        XCTAssertEqual(try snapshot(temporary), before)
    }

    func testAMomentaryLookDoesNotCostASession() throws {
        try Data().write(to: lease(name(0)))
        var release = try WindowsFileFixture.denyDeletion(of: lease(name(0)))
        var pauses = 0, removals = 1
        let leases = WindowsDeepSeekLeases(temporary: temporary, files: NativeDeepSeekLeaseIO(), clock: Date.init) {
            pauses += 1
            if pauses == 4 { release() }
        }
        XCTAssertNil(leases.claim(name(0), for: source, removals: &removals, insists: false))
        XCTAssertEqual(pauses, 0)
        let claim = try XCTUnwrap(leases.claim(name(0), for: source, removals: &removals, insists: true))
        XCTAssertEqual(pauses, 4)
        claim.end()
        XCTAssertEqual(try names(), [])
        // Somebody who stays is not waited for.
        try Data().write(to: lease(name(0)))
        release = try WindowsFileFixture.denyDeletion(of: lease(name(0)))
        defer { release() }
        XCTAssertNil(leases.claim(name(0), for: source, removals: &removals, insists: true))
        XCTAssertEqual(pauses, 8)
    }

    /// Between the removal of a file and the closing of its last handle every
    /// access is denied, also to a process that may do anything.
    func testARecordThatIsJustBeingRemovedIsNotReportedAsMissingRights() throws {
        try Data().write(to: lease(name(0)))
        let handle = PathRules.windows.native(lease(name(0)).path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        XCTAssertNotEqual(handle, INVALID_HANDLE_VALUE)
        var removal = FILE_DISPOSITION_INFO()
        removal.DeleteFileA = 1
        XCTAssertTrue(SetFileInformationByHandle(handle, FileDispositionInfo, &removal, DWORD(MemoryLayout<FILE_DISPOSITION_INFO>.size)))
        XCTAssertThrowsError(try WindowsFileLease.look(lease(name(0)), limit: 1)) {
            XCTAssertEqual(WindowsRecycleFiles.failure($0), .denied)
        }
        var pauses = 0
        let leases = WindowsDeepSeekLeases(temporary: temporary, files: NativeDeepSeekLeaseIO(), clock: Date.init) {
            pauses += 1
            if pauses == 2 { CloseHandle(handle) }
        }
        XCTAssertEqual(leases.leftovers().count, 0)
        XCTAssertEqual(pauses, 2)
        XCTAssertEqual(try names(), [])
    }

    // MARK: Bounded work

    func testOneRequestRemovesOneLeftoverWhereverItIs() throws {
        let extra = ["ax-00000000000000aa", "ax-00000000000000bb", name(5)].sorted()
        for name in extra { try leave(name) }
        for left in [2, 1, 0] {
            XCTAssertEqual(try ask(), name(0))
            XCTAssertEqual(leftovers().keys.sorted(), Array(extra.suffix(left)))
        }
        XCTAssertEqual(try names(), [])
        // The wanted slot comes first, and then the request has done its part.
        try leave(name(0))
        try leave(extra[0])
        XCTAssertEqual(try ask(), name(0))
        XCTAssertEqual(leftovers(), [extra[0]: .interrupted])
    }

    func testABlockedCopyIsExaminedOnceInTenMinutesAndDoesNotHideTheOthers() throws {
        let walks = Counter(), clock = Clock(), blocked = "ax-00000000000000aa", other = "ax-00000000000000bb"
        let copies = copies(Hooked { event, _ in if event == .check { walks.add() } }, clock: clock)
        try leave(blocked)
        let release = try WindowsFileFixture.sharingReader(of: place(blocked).appendingPathComponent("D5/work/1.txt"))
        for _ in 0..<3 { try ask(copies) }
        XCTAssertEqual(walks.count, 1)
        try leave(other)
        try ask(copies)
        XCTAssertEqual(leftovers(), [blocked: .busy])
        XCTAssertEqual(walks.count, 2)
        clock.now += 600
        try ask(copies)
        XCTAssertEqual(walks.count, 3)
        release()
        clock.now += 599
        try ask(copies)
        XCTAssertEqual(leftovers(), [blocked: .busy])
        clock.now += 1
        try ask(copies)
        XCTAssertEqual(walks.count, 4)
        XCTAssertEqual(try names(), [])
    }

    func testAResumeDoesNotWaitOutAnEarlierRefusal() throws {
        let walks = Counter(), clock = Clock()
        let copies = copies(Hooked { event, _ in if event == .check { walks.add() } }, clock: clock)
        try leave(name(0))
        let release = try WindowsFileFixture.sharingReader(of: place(name(0)).appendingPathComponent("D5/work/1.txt"))
        XCTAssertEqual(try ask(copies), name(1))
        XCTAssertThrowsError(try ask(copies, resume: true)) { XCTAssertTrue($0 is SessionUnavailable) }
        XCTAssertEqual(walks.count, 2)
        release()
        XCTAssertEqual(try ask(copies), name(1))
        XCTAssertEqual(try ask(copies, resume: true), name(0))
        XCTAssertEqual(walks.count, 3)
        XCTAssertEqual(try names(), [])
    }

    func testTwoMembersOfThisProcessNeverTidyTheSlotTheOtherOneNeeds() throws {
        try leave(name(0))
        let entered = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        let slow = copies(Hooked { event, _ in
            guard event == .check else { return }
            entered.signal()
            Thread.sleep(forTimeInterval: 0.3)
        })
        // Another member sweeps the slot that a session has to resume in.
        let source = source
        DispatchQueue.global().async {
            let request = CLIAttempt(member: .codex, binary: source, cwd: source, prompt: "", language: .english, access: .readFiles,
                                     options: CLIRunOptions(), cancellation: CLIRunCancellation(), delivered: {}, onUpdate: { _ in })
            (try? slow.reserve(for: request))?.remove()
            finished.signal()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(try ask(resume: true), name(0))
        XCTAssertEqual(finished.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(try names(), [])
    }

    // MARK: Places

    func testLongShortAndLinkedTemporaryFoldersWorkAsWell() throws {
        func check(_ folder: URL, line: UInt = #line) throws {
            let copies = WindowsDeepSeekCopies(temporary: folder), request = attempt()
            let slot = CLICopy(temporary: folder, deepSeekKey: key).storage.lastPathComponent
            let left = folder.appendingPathComponent(slot, isDirectory: true)
            try files.createPrivateDirectory(left)
            try files.writeNew(Data("old".utf8), to: left.appendingPathComponent("old"))
            try files.writeNew(Rules.encode(WindowsRecycleFiles.identity(of: left), name: slot), to: folder.appendingPathComponent(DeepSeekCopyNames.lease(slot)))
            XCTAssertEqual(WindowsDeepSeekLeases(temporary: folder).leftovers().map(\.issue), [.interrupted], folder.path, line: line)
            let copy = try copies.reserve(for: request)
            XCTAssertEqual(copy.storage.path, left.path, line: line)
            XCTAssertNil(try files.entry(at: left.appendingPathComponent("old")), line: line)
            XCTAssertEqual(try files.names(in: folder, startingWith: DeepSeekCopyNames.leasePrefix).count, 1, line: line)
            copy.remove()
            XCTAssertEqual(try files.children(of: folder).count, 0, folder.path, line: line)
        }
        let long = root.appendingPathComponent(String(repeating: "w", count: 224 - root.path.utf16.count - 1), isDirectory: true)
        try WindowsFileFixture.makeFolder(named: long.lastPathComponent, in: root)
        XCTAssertEqual(long.path.utf16.count, 224)
        try check(long)
        // Not every volume makes short names.
        if let short = WindowsFileFixture.shortName(of: long), short != long.lastPathComponent {
            try check(root.appendingPathComponent(short, isDirectory: true))
        }
        let link = root.appendingPathComponent("link", isDirectory: true)
        try WindowsFileFixture.junction(at: link, to: temporary)
        try check(link)
    }
}
#endif
