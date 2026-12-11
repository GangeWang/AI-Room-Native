import Foundation
import XCTest
@testable import AIROOMCore

/// Adding, resetting, removing and switching members, and when that is refused.
@MainActor
final class MemberRosterActionsTests: XCTestCase {
    private var state: InMemoryState!
    private var activity: ActivityState!
    private var reports: [String] = []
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
        XCTAssertEqual(reports, [LocalizedUI.text("這位成員正在工作，請先停止。", language: state.archive.settings.language),
                                 LocalizedUI.text("這位成員正在工作，請先停止。", language: state.archive.settings.language)])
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
