import Foundation
import XCTest
@testable import AIROOMCore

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
