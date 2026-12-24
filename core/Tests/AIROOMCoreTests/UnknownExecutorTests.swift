import Foundation
import XCTest
@testable import AIROOMCore

final class UnknownExecutorTests: XCTestCase {
    private let future = "Unknown CLI 7 / 測試"
    private func decode(_ agent: MemberID, name: String?) throws -> MemberCard {
        let data = try JSONEncoder().encode(MemberCard(agent: agent))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["executor"] = name
        return try JSONDecoder().decode(MemberCard.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func savedName(_ card: MemberCard) throws -> String? {
        let data = try JSONEncoder().encode(card)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["executor"] as? String
    }

    func testUnknownProgramSurvivesSavingAndReopeningWithoutBeingEnabled() throws {
        for agent in [MemberID.claude, .codex, .make()] {
            var card = try decode(agent, name: future)
            XCTAssertFalse(card.enabled)
            card.enabled = true
            XCTAssertFalse(card.enabled)
            var state = SavedState()
            state.members = [card.normalized()]
            let reopened = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state))
            let saved = try XCTUnwrap(reopened.members.first)
            XCTAssertEqual(try savedName(saved), future)
            XCTAssertFalse(saved.enabled)
            XCTAssertFalse(Executor.allCases.contains(saved.executor))
        }
    }

    func testMissingFieldStillUsesLegacyDefaultAndKnownNamesKeepTheirSelection() throws {
        XCTAssertEqual(try decode(.codex, name: nil).executor, .codex)
        XCTAssertEqual(try decode(.make(), name: nil).executor, .claude)
        for program in Executor.allCases {
            let card = try decode(.codex, name: program.rawValue)
            XCTAssertEqual(card.executor, program)
            XCTAssertTrue(card.enabled)
            XCTAssertEqual(try savedName(card), program.rawValue)
        }
    }

    @MainActor
    func testResetPreservesUnknownNameAndExplicitReassignmentStartsFresh() async throws {
        let state = InMemoryState()
        let roster = MemberRoster(state: state, activity: ActivityState(), report: { _ in XCTFail() })
        for agent in [MemberID.codex, .make()] {
            state.archive.members = [try decode(agent, name: future)]
            roster.resetMember(agent)
            var card = try XCTUnwrap(state.archive.members.first)
            XCTAssertEqual(try savedName(card), future)
            card.defaultModel = "future-model"
            roster.updateMember(card)
            roster.setExecutor(.claude, for: agent)
            let replaced = try XCTUnwrap(state.archive.members.first)
            XCTAssertEqual(try savedName(replaced), "Claude Code")
            XCTAssertEqual(replaced.defaultModel, "")
            XCTAssertFalse(replaced.enabled)
        }
    }

    @MainActor
    func testUnknownProgramCannotConsumeADeskDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        var state = SavedState(conversations: [Conversation(agent: .codex, draft: "keep me")])
        state.members = [try decode(.codex, name: future)]
        try store.save(state)
        let runner = CatalogRunner()
        let host = HeadlessDeskHost(store: store, runner: runner)
        for _ in 0..<500 where !host.isLoaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(host.isLoaded)
        XCTAssertEqual(host.draft(for: .codex), "keep me")
        host.submit(to: .codex)
        XCTAssertFalse(host.isBusy(.codex))
        XCTAssertEqual(host.draft(for: .codex), "keep me")
        XCTAssertEqual(try savedName(XCTUnwrap(store.load().members.first)), future)
    }

    func testUnknownSelectionCannotResolveOrWriteALoginCommand() throws {
        let program = try decode(.claude, name: future).executor
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try CommandPlan.resolveExecutable(agent: program, settings: NativeSettings()))
        XCTAssertThrowsError(try LoginScript.write(agent: program, executable: root, in: root))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertFalse(CommandRoomCapabilities(executor: program).canCommand)
        XCTAssertFalse(CommandRoomCapabilities(executor: program).loadsWorkerTools)
        XCTAssertNil(PersonaFile.read(for: program, home: root))
    }
}
