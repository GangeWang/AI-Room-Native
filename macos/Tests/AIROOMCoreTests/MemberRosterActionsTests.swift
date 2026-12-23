import Foundation
import XCTest
@testable import AIROOMCore

/// Adding, resetting, removing and switching members, and when that is refused.
@MainActor
final class MemberRosterActionsTests: XCTestCase {
    private var state: InMemoryState!
    private var activity: ActivityState!
    private var reports: [MemberReport] = []
    private var roster: MemberRoster!

    override func setUp() async throws {
        state = InMemoryState()
        activity = ActivityState()
        reports = []
        roster = MemberRoster(state: state, activity: activity, report: { [unowned self] in reports.append($0) })
    }

    func testAnAddedMemberGetsTheTrimmedNameAndIsSaved() throws {
        let agent = try XCTUnwrap(roster.addMember(template: nil, executor: .codex, name: "  小橘  "))
        let card = try XCTUnwrap(state.archive.members.first { $0.agent == agent })
        XCTAssertEqual(card.name, "小橘")
        XCTAssertEqual(card.executor, .codex)
        XCTAssertEqual(state.saves, 1)
    }

    func testATemplateIntroducesItselfInTheInterfaceLanguage() throws {
        let gemini = try XCTUnwrap(MemberTemplate.named("gemini"))
        for language in [InterfaceLanguage.zhTW, .english] {
            state.archive.settings.language = language
            let agent = try XCTUnwrap(roster.addMember(template: gemini, executor: .codex, name: "Gem"))
            func card() throws -> MemberCard { try XCTUnwrap(state.archive.members.first { $0.agent == agent }) }
            XCTAssertEqual(try card().motto, gemini.motto(in: language))
            XCTAssertEqual(try card().persona, gemini.suggestedPersona(in: language))
            let index = try XCTUnwrap(state.archive.members.firstIndex { $0.agent == agent })
            state.archive.members[index].motto = "edited"
            state.archive.members[index].persona = "edited"
            roster.resetMember(agent)
            XCTAssertEqual(try card().motto, gemini.motto(in: language))
            XCTAssertEqual(try card().persona, gemini.suggestedPersona(in: language))
        }
    }

    func testAMemberWithoutATemplateIsNamedInTheInterfaceLanguageAfterAReset() throws {
        for (language, name) in [(InterfaceLanguage.zhTW, "新成員"), (.english, "New member")] {
            state.archive.settings.language = language
            let agent = try XCTUnwrap(roster.addMember(template: nil, executor: .codex, name: "Tea"))
            XCTAssertEqual(state.archive.members.first { $0.agent == agent }?.name, "Tea")
            roster.resetMember(agent)
            XCTAssertEqual(state.archive.members.first { $0.agent == agent }?.name, name)
        }
    }

    func testNothingChangesWhileTheStateCannotBeSaved() {
        state.storageAvailable = false
        let before = state.archive.members
        XCTAssertNil(roster.addMember(template: nil, executor: .claude, name: "x"))
        XCTAssertFalse(roster.removeMember(.claude))
        roster.setExecutor(.codex, for: .claude)
        XCTAssertEqual(state.archive.members, before)
        XCTAssertEqual(state.saves, 0)
    }

    func testAWorkingMemberIsNeitherRemovedNorSwitched() throws {
        let agent = try XCTUnwrap(roster.addMember(template: nil, executor: .claude, name: "忙碌"))
        activity.busyAgents = [agent]
        XCTAssertFalse(roster.removeMember(agent))
        roster.setExecutor(.codex, for: agent)
        XCTAssertEqual(state.archive.executor(of: agent), .claude)
        XCTAssertTrue(state.archive.members.contains { $0.agent == agent })
        XCTAssertEqual(reports.count, 2)
        for report in reports {
            guard case .busy(let id) = report else { return XCTFail("Expected a busy member") }
            XCTAssertEqual(id, agent)
        }
    }

    func testRemovingAMemberSavesAndARefusalIsReported() throws {
        let agent = try XCTUnwrap(roster.addMember(template: nil, executor: .claude, name: "暫時"))
        XCTAssertTrue(roster.removeMember(agent))
        XCTAssertFalse(state.archive.members.contains { $0.agent == agent })
        XCTAssertEqual(state.saves, 2, "one save for adding, one for removing")
        XCTAssertFalse(roster.removeMember(.claude), "built-in members stay")
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(state.saves, 2)
    }

    func testResettingKeepsTheProgramAndTheSwitch() throws {
        var card = try XCTUnwrap(state.archive.members.first { $0.agent == .claude })
        card.name = "改過的名字"
        card.enabled = false
        roster.updateMember(card)
        roster.setExecutor(.codex, for: .claude)
        roster.resetMember(.claude)
        let reset = try XCTUnwrap(state.archive.members.first { $0.agent == .claude })
        XCTAssertNotEqual(reset.name, "改過的名字")
        XCTAssertEqual(reset.executor, .codex)
        XCTAssertFalse(reset.enabled)
        XCTAssertEqual(reset.id, card.id)
    }
}
