import Foundation
import XCTest
@testable import AIROOMCore

/// Holds a scripted run until the test lets it answer, so the test can change the
/// state while the member is still thinking.
private final class MemoryRunGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isWaiting: Bool { lock.withLock { waiting } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                waiting = true
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        all.forEach { $0.resume() }
    }
}

/// What may change while edits stay in memory only, what is refused until a state can be
/// edited at all, and that neither writes to the file on disk.
@MainActor
final class MemoryOnlyEditingTests: XCTestCase {
    private var root: URL!
    private var stateFile: URL!
    /// The file as it was while saving worked.
    private var saved: Data!
    private var state: ArchiveState!
    private var roster: MemberRoster!
    private var life: MemberLifeEngine!
    private var runner: ScriptedRunner!
    /// An added member, so removing one has something to refuse.
    private var added: MemberID!
    /// A topic with a reply, so a memory proposal has something to ask.
    private var topicID: UUID!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-memory-only-\(UUID())", isDirectory: true)
        stateFile = root.appendingPathComponent("state.aesgcm")
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        state = ArchiveState(persistence: store, runner: CLIProcessRunner())
        state.acceptLoadedState(SavedState(members: MemberCard.defaults))
        let activity = ActivityState()
        roster = MemberRoster(state: state, activity: activity, report: { _ in })
        added = try XCTUnwrap(roster.addMember(template: nil, executor: .codex, name: "暫時"))
        let topic = Conversation(agent: .claude, title: "Fixture topic", messages: [ChatMessage(role: .assistant, body: "We talked.")])
        state.archive.conversations.append(topic)
        topicID = topic.id
        runner = ScriptedRunner()
        runner.script = { _ in #"{"memories":["Likes short replies"]}"# }
        life = MemberLifeEngine(state: state, services: MemberLifeServices(runner: runner, workspace: root, activity: activity))
        state.persist()
        saved = try Data(contentsOf: stateFile)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func assertFileUnchanged(line: UInt = #line) throws {
        XCTAssertEqual(try Data(contentsOf: stateFile), saved, line: line)
    }

    func testTheStatusFollowsTheTwoFlags() {
        XCTAssertEqual(state.storage, .saved)
        state.storageAvailable = false
        XCTAssertEqual(state.storage, .unavailable)
        state.memoryOnly = true
        XCTAssertEqual(state.storage, .memoryOnly)
        // Saving coming back ends memory-only editing, as it always has.
        state.storageAvailable = true
        XCTAssertEqual(state.storage, .saved)
        XCTAssertFalse(state.memoryOnly)
    }

    func testEveryMemoryOnlyChangeWorksAndTheFileStaysAsItWas() async throws {
        state.storageAvailable = false
        state.memoryOnly = true
        XCTAssertEqual(state.storage, .memoryOnly)

        XCTAssertNotNil(roster.addMember(template: nil, executor: .codex, name: "新成員"))
        XCTAssertTrue(roster.removeMember(added))
        roster.setExecutor(.codex, for: .claude)
        var card = try XCTUnwrap(state.card(.claude))
        card.name = "Renamed"
        roster.updateMember(card)
        roster.resetMember(.claude)
        life.importMemories(.claude, [MemoryCandidate(text: "Imported", origin: "Fixture")])
        life.proposeMemories(topicID: topicID)
        for _ in 0..<500 where !life.proposingMemory.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(life.proposingMemory.isEmpty, "Timed out waiting.")

        XCTAssertFalse(state.archive.members.contains { $0.agent == added })
        XCTAssertEqual(state.archive.members.count, MemberCard.defaults.count + 1)
        let claude = try XCTUnwrap(state.card(.claude))
        XCTAssertEqual(claude.executor, .codex, "the program stays through a reset")
        XCTAssertNotEqual(claude.name, "Renamed", "the reset restored the name")
        XCTAssertEqual(claude.memories.map(\.text), ["Imported"])
        XCTAssertEqual(claude.memoryProposals.map(\.text), ["Likes short replies"])
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(state.storage, .memoryOnly)
        XCTAssertThrowsError(try state.saveArchive())
        try assertFileUnchanged()
    }

    func testAProposalIsNotWrittenWhenSavingIsSuspendedWhileTheMemberAnswers() async throws {
        let gate = MemoryRunGate()
        runner.script = { _ in
            await gate.wait()
            return #"{"memories":["Likes short replies"]}"#
        }
        var reports: [String] = []
        let life = MemberLifeEngine(state: state, services: MemberLifeServices(
            runner: runner, workspace: root, activity: ActivityState(),
            report: { [unowned self] in reports.append($0) }))

        life.proposeMemories(topicID: topicID)
        for _ in 0..<500 where !gate.isWaiting { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(gate.isWaiting, "Timed out waiting for the run to start.")

        // The owner suspends saving while the member is still answering.
        state.storageAvailable = false
        XCTAssertEqual(state.storage, .unavailable)
        gate.open()
        for _ in 0..<500 where !life.proposingMemory.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(life.proposingMemory.isEmpty, "Timed out waiting.")

        XCTAssertEqual(runner.requests.count, 1)
        let claude = try XCTUnwrap(state.card(.claude))
        XCTAssertTrue(claude.memoryProposals.isEmpty, "the proposal is not written")
        XCTAssertEqual(reports, [LocalizedUI.text("記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。",
                                                 language: state.archive.settings.language)])
        try assertFileUnchanged()
    }

    func testNothingChangesWhileNoStateCanBeEdited() async throws {
        state.storageAvailable = false
        XCTAssertEqual(state.storage, .unavailable)
        let before = state.archive

        XCTAssertNil(roster.addMember(template: nil, executor: .codex, name: "新成員"))
        XCTAssertFalse(roster.removeMember(added))
        roster.setExecutor(.codex, for: .claude)
        roster.resetMember(.claude)
        var card = try XCTUnwrap(state.card(.claude))
        card.name = "Renamed"
        roster.updateMember(card)
        life.updateLife(.claude) { $0.routine[RoutinePeriod.morning.rawValue] = "Fixture cue" }
        life.importMemories(.claude, [MemoryCandidate(text: "Imported", origin: "Fixture")])
        life.proposeMemories(topicID: topicID)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(state.archive, before)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(state.storage, .unavailable)
        XCTAssertThrowsError(try state.saveArchive())
        try assertFileUnchanged()
    }
}
