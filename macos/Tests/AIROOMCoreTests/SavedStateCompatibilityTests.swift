import Foundation
import XCTest
import AIROOMCore

final class SavedStateCompatibilityTests: XCTestCase {
    func testVersion040RestoresWorkspaceAndCollaborationState() throws {
        let state = try JSONDecoder().decode(SavedState.self, from: try fixture("state-0.4.0.json"))
        let writer = try XCTUnwrap(state.members.first { $0.agent.rawValue == "m-0c4040" })
        XCTAssertEqual(writer.executor, .codex)
        XCTAssertEqual(writer.name, "Fixture Writer")
        XCTAssertEqual(writer.memories.first?.text, "Use synthetic examples.")
        XCTAssertEqual(writer.memories.first?.source, .imported)

        let topic = try XCTUnwrap(state.conversations.first)
        XCTAssertEqual(topic.agent, writer.agent)
        XCTAssertEqual(topic.workFolder, "/fixture/project")
        XCTAssertEqual(topic.sessionID, "fixture-desk-session")
        XCTAssertEqual(topic.sessionThrough, topic.messages.last?.id)
        XCTAssertEqual(topic.sessionProfile, "fixture-profile")
        XCTAssertEqual(topic.sessionNotes, ["Check the fixture copy."])
        XCTAssertTrue(topic.canContinueSession)
        XCTAssertEqual(topic.draft, "Pending fixture draft")
        XCTAssertEqual(topic.draftAttachments.first?.fileName, "draft.png")
        XCTAssertEqual(topic.draftAttachments.first?.kind, .image)
        let attachment = try XCTUnwrap(topic.messages.first?.attachments.first)
        XCTAssertEqual(attachment.fileName, "brief.txt")
        XCTAssertEqual(attachment.mediaType, "text/plain")
        XCTAssertEqual(attachment.byteCount, 42)

        let lounge = try XCTUnwrap(state.rooms.first(where: \.isLounge))
        XCTAssertEqual(lounge.entries.first?.body, "Fixture lounge reply.")
        XCTAssertEqual(lounge.sessions[writer.agent.rawValue]?.id, "fixture-room-session")
        XCTAssertEqual(lounge.summaryThroughEntryID, lounge.entries.first?.id)
        let schedule = try XCTUnwrap(state.schedules.first)
        XCTAssertEqual(schedule.roomID, lounge.id)
        XCTAssertEqual(schedule.kind, .interval)
        XCTAssertEqual(schedule.intervalMinutes, 90)
        XCTAssertFalse(schedule.enabled)
        XCTAssertTrue(state.schedulesPaused)
        XCTAssertEqual(state.scheduleRuns.first?.scheduleID, schedule.id)
        XCTAssertEqual(state.scheduleRuns.first?.outcome, .skipped)

        let roundtable = try XCTUnwrap(state.roundtableTopics.first)
        XCTAssertEqual(roundtable.status, .confirmed)
        XCTAssertEqual(roundtable.adopted, writer.agent)
        XCTAssertEqual(roundtable.conclusion, "Use the sample.")
        XCTAssertEqual(state.roundtables.first?.adopted, writer.agent)
        let project = try XCTUnwrap(state.projects.first)
        let workflow = try XCTUnwrap(state.teamWorkflows.first)
        XCTAssertEqual(workflow.id, project.id)
        XCTAssertEqual(workflow.step, .review)
        XCTAssertTrue(workflow.approved)
        let flow = try XCTUnwrap(state.projectFlows.first)
        XCTAssertEqual(roundtable.handoffProjectID, flow.id)
        XCTAssertEqual(flow.step, .acceptance)
        XCTAssertEqual(flow.plan?.tasks.first?.member, writer.agent)
        XCTAssertEqual(flow.plan?.tasks.first?.files, ["brief.txt"])

        let liveRoom = try XCTUnwrap(state.rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(state.liveShow.roomID, liveRoom.id)
        XCTAssertEqual(state.liveShow.topic, "Fixture live topic")
        XCTAssertEqual(state.liveShow.maxTurns, 12)
        XCTAssertTrue(state.liveStage.speechEnabled)
        XCTAssertEqual(state.liveStage.character(writer.agent).vtsPort, 8_099)
        XCTAssertEqual(state.liveStage.obs, OBSSettings(enabled: true, port: 4_460, output: .record, notes: false))
    }

    func testVersion040ReencodingPreservesStateAndJSONStructure() throws {
        try assertReencodingPreserves(try fixture("state-0.4.0.json"), version: "0.4.0", added: Self.fieldsAddedAfter040)
    }

    // 0.6.0 is the A segment's end (06b37de, docs/verification/ABaseline).
    // It adds command rooms and their quota waits to the 0.4.0 content.
    func testVersion060RestoresCommandRoomsAndQuotaWaits() throws {
        let state = try JSONDecoder().decode(SavedState.self, from: try fixture("state-0.6.0.json"))
        // A room that stops decoding is kept as raw JSON instead of failing the
        // load, so count both lists: a readable room must not become unreadable.
        XCTAssertEqual(state.commandRooms.rooms.count, 2)
        XCTAssertEqual(state.commandRooms.unreadable.count, 1)
        let claude = MemberID(rawValue: "Claude Code")
        let writer = MemberID(rawValue: "m-0c4040")

        let delivered = try XCTUnwrap(state.commandRooms.rooms.first { $0.status == .finished })
        XCTAssertEqual(delivered.commander, claude)
        XCTAssertEqual(delivered.members, [claude, writer])
        XCTAssertEqual(delivered.branch, "command-room/fixture-notes")
        XCTAssertEqual(delivered.budget, CommandBudget(limit: 12, used: 5))
        XCTAssertEqual(delivered.entries.map(\.kind), [.owner, .commander, .dispatch, .taskResult, .approval, .system])
        let result = try XCTUnwrap(delivered.entries.first { $0.kind == .taskResult })
        XCTAssertEqual(result.author, writer)
        XCTAssertEqual(result.taskID, delivered.tasks.first?.id)
        let task = try XCTUnwrap(delivered.tasks.first)
        XCTAssertEqual(task.status, .done)
        XCTAssertEqual(task.declaredFiles, ["notes.md"])
        XCTAssertEqual(task.commits, ["1111111111111111111111111111111111111111"])
        XCTAssertEqual(task.unclaimedChanges, ["scratch.txt"])
        XCTAssertNotNil(task.finishedAt)
        XCTAssertEqual(delivered.tasks.last?.status, .failed)
        let large = try XCTUnwrap(delivered.approvals.first)
        XCTAssertEqual(large.action, .commit(path: "notes.md", change: .modified, removedFraction: 0.75))
        XCTAssertEqual(large.reason, .largeRemoval)
        XCTAssertEqual(large.decision, .approved)
        XCTAssertEqual(large.message, "Keep the shorter notes.")
        // The snapshot's fields are internal; the re-encoding test compares them.
        XCTAssertNotNil(large.snapshot)
        XCTAssertNotNil(large.decidedAt)
        XCTAssertEqual(delivered.approvals.map(\.reason),
                       [.largeRemoval, .remote, .remote, .budgetExhausted, .outsideWorktree, .deletesFile, .sensitivePath])
        XCTAssertEqual(delivered.approvals.map(\.decision), [.approved, .approved, .rejected, .expired, nil, .rejected, .rejected])
        XCTAssertEqual(delivered.approvals.first { $0.reason == .budgetExhausted }?.action, .spend(calls: 3))
        XCTAssertEqual(delivered.approvals.first { $0.reason == .outsideWorktree }?.action, .touch(path: "../outside.txt"))
        XCTAssertEqual(delivered.head, "2222222222222222222222222222222222222222")
        let delivery = try XCTUnwrap(delivered.delivery)
        XCTAssertTrue(delivery.pushed)
        XCTAssertEqual(delivery.pushRequested, true)
        XCTAssertEqual(delivery.pullRequestRequested, false)
        XCTAssertEqual(delivery.pullRequestURL, "https://github.com/fixture/repo/pull/7")
        XCTAssertEqual(delivery.compareURL, "https://github.com/fixture/repo/compare/command-room/fixture-notes?expand=1")
        XCTAssertTrue(delivery.retired)
        XCTAssertEqual(delivery.problems, ["The pull request was opened by hand."])
        XCTAssertNil(delivered.project)

        let upgraded = try XCTUnwrap(state.commandRooms.rooms.first { $0.status == .stopped })
        XCTAssertEqual(upgraded.project, state.projectFlows.first?.id)
        XCTAssertNil(upgraded.delivery)
        XCTAssertTrue(upgraded.budget.isUnlimited)
        XCTAssertEqual(upgraded.tasks.map(\.status), [.waitingQuota, .interrupted, .cancelled, .queued])

        let waits = state.commandQuotaWaits
        XCTAssertEqual(waits.map(\.agent), [writer, claude])
        XCTAssertEqual(waits.first?.executor, .codex)
        XCTAssertEqual(waits.first?.ready, true)
        XCTAssertEqual(waits.first?.message, "Usage limit reached.")
        XCTAssertNotNil(waits.first?.resetAt)
        XCTAssertNil(waits.last?.executor)
        XCTAssertEqual(waits.last?.ready, false)
    }

    func testVersion060ReencodingPreservesStateAndJSONStructure() throws {
        try assertReencodingPreserves(try fixture("state-0.6.0.json"), version: "0.6.0", added: Self.fieldsAddedAfter060)
    }

    // 0.7.0 is the B segment's end (docs/verification/BBaseline). It keeps the 0.6.0
    // content and fills every field the earlier files left empty. Many of them decode
    // with a fallback, so a broken one would load as empty without any error.
    func testVersion070RestoresReplyEndingsAndUnknownPrograms() throws {
        let state = try JSONDecoder().decode(SavedState.self, from: try fixture("state-0.7.0.json"))
        XCTAssertEqual(state.conversations.first?.messages.map(\.delivery),
                       [nil, nil, .completed, .inProgress, .interrupted, .failed])
        let newcomer = try XCTUnwrap(state.members.last)
        XCTAssertEqual(newcomer.executor, .unavailable)
        XCTAssertEqual(newcomer.executorName, "Fixture Future CLI")
        XCTAssertFalse(newcomer.enabled)
        XCTAssertEqual(state.commandQuotaWaits.last?.executor, .unavailable)
    }

    func testVersion070RestoresMemberDetails() throws {
        let state = try JSONDecoder().decode(SavedState.self, from: try fixture("state-0.7.0.json"))
        let member = try XCTUnwrap(state.members.first)
        XCTAssertEqual(member.avatarCrop, PortraitFaceAnchor(x: 0.5, y: 0.25, zoom: 2))
        XCTAssertEqual(member.avatarImageCrop, PortraitFaceAnchor(x: 0.375, y: 0.5, zoom: 1.5))
        XCTAssertEqual(member.portrait?.fileName, "portrait.png")
        XCTAssertEqual(member.avatar?.fileName, "avatar.png")
        XCTAssertEqual(member.portraitScale, 1.25)
        XCTAssertEqual(member.portraitOffset, PortraitOffset(x: 0.125, y: -0.25))
        XCTAssertEqual(member.memories.map(\.off), [true])
        XCTAssertNotNil(member.memories.first?.updatedAt)
        XCTAssertEqual(member.memoryProposals.map(\.source), [.proposed])
        XCTAssertEqual(member.routine, ["morning": "Reads the plan.", "night": "Writes the log."])
        XCTAssertEqual(member.quirks, ["Counts twice."])
        XCTAssertEqual(member.relations.map(\.agent.rawValue), ["m-0c4040"])
        XCTAssertEqual(member.talkativeness, .chatty)
        XCTAssertTrue(member.cardHidden)
        XCTAssertEqual([member.userTitle, member.motto, member.color, member.defaultModel, member.defaultEffort],
                       ["Fixture owner", "Check, then ship.", "#3c66d9", "fixture-model", "high"])
        XCTAssertEqual(state.formerMembers, ["m-0c4041": "Fixture Alumnus"])
    }

    func testVersion070RestoresRoomsProjectsAndSchedules() throws {
        let state = try JSONDecoder().decode(SavedState.self, from: try fixture("state-0.7.0.json"))
        let claude = MemberID(rawValue: "Claude Code")
        let writer = MemberID(rawValue: "m-0c4040")
        let room = try XCTUnwrap(state.rooms.first)
        XCTAssertEqual(room.lounge.phase, .raising)
        XCTAssertEqual(room.lounge.priority, [writer])
        XCTAssertEqual(room.lounge.passed, [claude])
        XCTAssertEqual(room.lounge.questions.map(\.answered), [true, false])
        XCTAssertEqual(room.lounge.meetingPending, [claude])
        XCTAssertEqual(room.lounge.supplemented, [writer])
        XCTAssertEqual(room.lounge.hands[claude.rawValue]?.want, 2)
        XCTAssertEqual(room.lounge.proposalFrom, writer)
        XCTAssertEqual(room.entries.first?.images.first?.revisedPrompt, "A fixture drawing.")
        XCTAssertEqual(room.sessions[writer.rawValue]?.profile, "fixture-room-profile")
        let hidden = try XCTUnwrap(state.rooms.last)
        XCTAssertEqual(hidden.roundtableID, state.roundtableTopics.first?.id)
        XCTAssertEqual(state.roundtableTopics.first?.roomID, hidden.id)
        XCTAssertEqual(state.roundtables.first?.reviews.first?.vote, writer)

        let flow = try XCTUnwrap(state.projectFlows.first)
        XCTAssertEqual(flow.quotaWaits.map(\.ready), [true])
        XCTAssertEqual(flow.plan?.rounds.first?.changes.map(\.kind), [.added, .modified, .deleted])
        let task = try XCTUnwrap(flow.plan?.tasks.first)
        XCTAssertEqual(task.openFindings.map(\.id), ["F1"])
        XCTAssertEqual(task.disputes.first?.leadNote, "Check line 4.")
        XCTAssertEqual(task.rulings.map(\.verdict), [.author, .review])
        XCTAssertEqual(task.failedAt, .reviewing)
        XCTAssertEqual(task.reviewer, claude)

        XCTAssertEqual(state.schedules.map(\.kind), [.interval, .daily, .once])
        // A failed assertion does not stop the test: a subscript past the end would
        // take the whole test process down instead of reporting a missing schedule.
        let daily = try XCTUnwrap(state.schedules.dropFirst().first)
        let once = try XCTUnwrap(state.schedules.dropFirst(2).first)
        XCTAssertEqual(daily.weekdays, [2])
        XCTAssertNotNil(once.onceAt)
        XCTAssertEqual(state.settings.releasedFiles.map(\.path), ["secret.txt"])
        XCTAssertEqual(state.calls.days[writer.rawValue]?["2026-05-09"]?.delivered, 4)
        XCTAssertEqual(state.attentionDismissals, ["fixture-reminder": "version-1"])
        XCTAssertEqual(state.dailyOpening.lastAgent, writer)
        XCTAssertEqual(state.autoChat.firedDays, ["2026-05-09": 2])
    }

    func testVersion070ReencodingPreservesStateAndJSONStructure() throws {
        try assertReencodingPreserves(try fixture("state-0.7.0.json"), version: "0.7.0", added: Self.fieldsAddedAfter070)
    }

    /// Top-level `SavedState` fields added after 0.4.0, oldest first.
    private static let fieldsAddedAfter040 = ["commandRooms", "commandQuotaWaits"]
    /// Top-level `SavedState` fields added after 0.6.0, oldest first.
    private static let fieldsAddedAfter060: [String] = []
    /// Top-level `SavedState` fields added after 0.7.0, oldest first.
    private static let fieldsAddedAfter070: [String] = []

    private func assertReencodingPreserves(_ fixture: Data, version: String, added expected: [String],
                                           file: StaticString = #filePath, line: UInt = #line) throws {
        let decoder = JSONDecoder()
        let state = try decoder.decode(SavedState.self, from: fixture)
        let reencoded = try JSONEncoder().encode(state)
        XCTAssertEqual(try decoder.decode(SavedState.self, from: reencoded), state, file: file, line: line)

        // Compare JSON values so a renamed key or a dropped field fails even
        // when the current decoder could still read its own encoder's output.
        let originalJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var reencodedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        // Fields added since this version may appear, empty; everything else must match.
        let added = Set(reencodedJSON.keys).subtracting(originalJSON.keys)
        XCTAssertEqual(added, Set(expected), "List a new top-level field here once it is meant to be saved.",
                       file: file, line: line)
        for key in added {
            let value = reencodedJSON.removeValue(forKey: key)
            XCTAssertTrue((value as? [Any])?.isEmpty ?? (value as? [String: Any])?.isEmpty ?? false,
                          "\(key) must start empty for a \(version) state.", file: file, line: line)
        }
        XCTAssertEqual(reencodedJSON as NSDictionary, originalJSON as NSDictionary, file: file, line: line)
    }

    // Synthetic SavedState values encoded with the types of the version in the
    // file name. Keep these fixtures fixed so the assertions also exercise
    // reads by future versions.
    private func fixture(_ name: String) throws -> Data {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        return try Data(contentsOf: directory.appendingPathComponent("Fixtures").appendingPathComponent(name))
    }
}
