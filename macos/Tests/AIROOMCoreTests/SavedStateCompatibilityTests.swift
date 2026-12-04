import Foundation
import XCTest
import AIROOMCore

final class SavedStateCompatibilityTests: XCTestCase {
    func testVersion040RestoresWorkspaceAndCollaborationState() throws {
        let state = try JSONDecoder().decode(SavedState.self, from: version040Fixture())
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
        let fixture = try version040Fixture()
        let decoder = JSONDecoder()
        let state = try decoder.decode(SavedState.self, from: fixture)
        let reencoded = try JSONEncoder().encode(state)
        XCTAssertEqual(try decoder.decode(SavedState.self, from: reencoded), state)

        // Compare JSON values so a renamed key or a dropped field fails even
        // when the current decoder could still read its own encoder's output.
        let originalJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var reencodedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        // Fields added since 0.4.0 may appear, empty; everything else must match.
        let added = Set(reencodedJSON.keys).subtracting(originalJSON.keys)
        XCTAssertEqual(added, Self.fieldsAddedAfter040, "List a new top-level field here once it is meant to be saved.")
        for key in added {
            let value = reencodedJSON.removeValue(forKey: key)
            XCTAssertTrue((value as? [Any])?.isEmpty ?? (value as? [String: Any])?.isEmpty ?? false,
                          "\(key) must start empty for a 0.4.0 state.")
        }
        XCTAssertEqual(reencodedJSON as NSDictionary, originalJSON as NSDictionary)
    }

    /// Top-level `SavedState` fields added after 0.4.0, in the order they were added.
    private static let fieldsAddedAfter040: Set<String> = ["commandRooms"]

    // Synthetic SavedState encoded with the 0.4.0 types. Keep this fixture
    // fixed so these assertions also exercise reads by future versions.
    private func version040Fixture() throws -> Data {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        return try Data(contentsOf: directory.appendingPathComponent("Fixtures/state-0.4.0.json"))
    }
}
