import Combine
import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class MemberLifeStoreTests: XCTestCase {
    @MainActor
    func testManualAndImportedMemoryEditsRetainLimitsAndProvenance() async throws {
        let (model, persistence) = try await makeModel()
        let store = model.memberLife

        XCTAssertTrue(store.addMemory(.claude, text: "  Fixture preference  \n"))
        let first = try XCTUnwrap(store.card(.claude)?.memories.first)
        XCTAssertEqual(first.text, "Fixture preference")
        XCTAssertEqual(first.source, .manual)
        XCTAssertFalse(store.updateMemory(.claude, id: first.id, text: String(repeating: "x", count: MemberLife.entryLimit + 1)))
        XCTAssertEqual(store.card(.claude)?.memories.first, first)

        XCTAssertTrue(store.updateMemory(.claude, id: first.id, text: String(repeating: "a", count: 1_800)))
        for ch in ["b", "c", "e"] {
            XCTAssertTrue(store.addMemory(.claude, text: String(repeating: ch, count: 1_800)))
        }
        store.importMemories(.claude, [
            MemoryCandidate(text: String(repeating: "d", count: 1_700), origin: "Fixture import"),
        ])
        let imported = try XCTUnwrap(store.card(.claude)?.memories.last)
        XCTAssertTrue(imported.off)
        XCTAssertEqual(imported.source, .imported)
        XCTAssertEqual(imported.origin, "Fixture import")

        XCTAssertTrue(store.editMemories(.claude) { entries in
            entries[0].off = true
            entries[4].off = false
        })
        XCTAssertTrue(store.editMemories(.claude) { $0.removeAll { $0.id == first.id } })
        let saved = try XCTUnwrap(try persistence.load().members.first { $0.agent == .claude })
        XCTAssertEqual(saved.memories.count, 4)
        XCTAssertEqual(saved.memories, store.card(.claude)?.memories)
        XCTAssertEqual(saved.memories.last?.off, false)
    }

    @MainActor
    func testProposalDeduplicatesWaitsForApprovalAndBlocksRestoreWhileRunning() async throws {
        let topic = Conversation(agent: .claude, title: "Fixture preferences", messages: [
            ChatMessage(role: .user, body: "Fixture owner asks for short updates."),
            ChatMessage(role: .assistant, body: "Fixture reply acknowledges the request."),
        ])
        var state = SavedState(conversations: [topic])
        let index = try XCTUnwrap(state.members.firstIndex { $0.agent == .claude })
        state.members[index].memories = [MemoryEntry(text: "Already saved")]
        state.members[index].memoryProposals = [MemoryEntry(text: "Already waiting", source: .proposed)]
        let result = #"{"memories":["Already saved","Already waiting","Keep updates short","Use compact examples"]}"#
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: result)), waitsForRelease: true),
        ])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let (model, persistence) = try await makeModel(state: state, runner: runner)
        let store = model.memberLife
        var restoreStates: [Bool] = []
        let subscription = model.lifecycle.objectWillChange.sink { restoreStates.append(model.lifecycle.host.canRestore) }

        store.proposeMemories(topicID: topic.id)
        store.proposeMemories(topicID: topic.id)
        XCTAssertEqual(store.proposingMemory, [topic.id])
        XCTAssertFalse(model.lifecycle.host.canRestore)
        try await waitFor { !runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(request.access, .readOnly)
        XCTAssertTrue(request.prompt.contains("Fixture reply acknowledges the request."))
        runner.release(request.id)
        try await waitFor { store.proposingMemory.isEmpty }
        XCTAssertTrue(model.lifecycle.host.canRestore)
        XCTAssertEqual(restoreStates.first, true)
        XCTAssertEqual(restoreStates.last, false)
        withExtendedLifetime(subscription) {}

        let card = try XCTUnwrap(try persistence.load().members.first { $0.agent == .claude })
        XCTAssertEqual(card.memories.map(\.text), ["Already saved"])
        XCTAssertEqual(card.memoryProposals.map(\.text), ["Already waiting", "Keep updates short", "Use compact examples"])
        XCTAssertEqual(card.memoryProposals[1].origin, "\(card.name) · 話題「Fixture preferences」")
        store.resolveProposal(.claude, id: card.memoryProposals[1].id, keep: true)
        store.resolveProposal(.claude, id: card.memoryProposals[2].id, keep: false)
        let resolved = try XCTUnwrap(try persistence.load().members.first { $0.agent == .claude })
        XCTAssertEqual(resolved.memories.map(\.text), ["Already saved", "Keep updates short"])
        XCTAssertEqual(resolved.memories.last?.source, .proposed)
        XCTAssertEqual(resolved.memoryProposals.map(\.text), ["Already waiting"])
    }

    @MainActor
    func testDailySettingsAreNormalizedSavedAndAvailableForTheMemberPrompt() async throws {
        let (model, persistence) = try await makeModel()
        let store = model.memberLife
        store.updateLife(.claude) { card in
            card.routine = [RoutinePeriod.morning.rawValue: "Fixture coffee\nread notes ", "unknown": "Ignored slot"]
            card.quirks = ["  Fixture habit  ", "Fixture habit", "   "]
            card.relations = [
                MemberRelation(agent: .codex, text: "Fixture\nteammate "),
                MemberRelation(agent: .codex, text: "Duplicate relation"),
                MemberRelation(agent: .claude, text: "Self relation"),
            ]
            card.talkativeness = .chatty
        }

        let saved = try XCTUnwrap(try persistence.load().members.first { $0.agent == .claude })
        XCTAssertEqual(store.card(.claude), saved)
        XCTAssertEqual(saved.routine, [RoutinePeriod.morning.rawValue: "Fixture coffee read notes "])
        XCTAssertEqual(saved.quirks, ["Fixture habit"])
        XCTAssertEqual(saved.relations, [MemberRelation(agent: .codex, text: "Fixture teammate ")])
        XCTAssertEqual(saved.talkativeness, .chatty)
        let profile = MemberPersona.profile(for: .claude, in: model.archiveStore.archive)
        XCTAssertTrue(profile.contains("Fixture coffee read notes"))
        XCTAssertTrue(profile.contains("Fixture habit"))
        XCTAssertTrue(profile.contains("Fixture teammate"))
        XCTAssertFalse(profile.contains("Duplicate relation"))
    }

    @MainActor
    func testLoungeDailyOpeningUsesUpdatedLifeSettingsAndRunsOncePerDay() async throws {
        let room = TeamRoom(title: "Fixture lounge", participants: [.claude, .codex])
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "First fixture greeting"))),
            .codex: .init(result: .success(CLIRunResult(text: "Second fixture greeting"))),
        ])
        let (model, persistence) = try await makeModel(
            state: SavedState(rooms: [room], dailyOpening: DailyOpeningSettings(enabled: true, roomID: room.id)),
            runner: runner)
        let today = Date()
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: today))
        let period = RoutinePeriod.at(today)
        model.memberLife.updateLife(.claude) { $0.routine[period.rawValue] = "Fixture daily cue" }

        model.lounge.handleWindowOpened(now: today)
        model.lounge.handleWindowOpened(now: today)
        try await waitFor { runner.requests.count == 1 && !model.activity.roomRunning }
        XCTAssertEqual(runner.requests.first?.agent, .claude)
        XCTAssertTrue(runner.requests.first?.prompt.contains("Fixture daily cue") == true)
        XCTAssertTrue(model.lounge.roomEntries().contains { $0.body == "First fixture greeting" })

        model.lounge.handleWindowOpened(now: tomorrow)
        try await waitFor { runner.requests.count == 2 && !model.activity.roomRunning }
        let saved = try persistence.load()
        XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex])
        XCTAssertEqual(saved.dailyOpening.lastDay, LocalAutomation.dayKey(tomorrow))
        XCTAssertEqual(saved.dailyOpening.lastAgent, .codex)
    }

    @MainActor
    private func makeModel(state: SavedState = SavedState(), runner: FakeCLIRunner = FakeCLIRunner([:]))
        async throws -> (WorkbenchModel, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-member-life-\(UUID())", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let persistence = try LocalStateStore(root: root, protector: TestStateProtector())
        try persistence.save(state)
        let model = WorkbenchModel(store: persistence, startsBackgroundWork: false, runner: runner)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (model, persistence)
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The member life fixture did not reach its expected state.")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    func testTheMemberPageSaysWhereAChangeGoesForEachStorageStatus() {
        XCTAssertEqual(MembersView.saveHint(.saved, .zhTW), "修改會直接儲存，下一次呼叫生效。")
        XCTAssertEqual(MembersView.saveHint(.memoryOnly, .zhTW),
                       "目前只在記憶體：修改下一次呼叫就生效，但不會寫進存檔，結束 App 後會遺失。")
        XCTAssertEqual(MembersView.saveHint(.unavailable, .zhTW), "存檔目前無法使用，暫時不能修改。")
        XCTAssertEqual(MembersView.saveHint(.saved, .english), "Changes save as you type and apply from the next call.")
        XCTAssertEqual(Set([StorageStatus.saved, .memoryOnly, .unavailable].map { MembersView.saveHint($0, .english) }).count, 3)
    }
}
