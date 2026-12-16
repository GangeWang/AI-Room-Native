import Foundation
import XCTest
@testable import AIROOMCore

/// Memories, schedules, lounge pictures and the older project flow, each on its own.
@MainActor
final class SmallEngineTests: XCTestCase {
    private var reports: [LegacyProjectReport] = []
    private var memberReports: [MemberReport] = []
    private var notices: [MemoryProposalNotice] = []
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-small-engines-\(UUID())", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeState(_ saved: SavedState = SavedState()) throws -> SealedState {
        try SealedState(saved, root: root.appendingPathComponent("state", isDirectory: true))
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    // MARK: Memories

    func testAMemberProposesOnlyNewMemoriesAndTheOwnerKeepsOne() async throws {
        var saved = SavedState()
        let agent = try XCTUnwrap(saved.members.first?.agent)
        saved.conversations = [Conversation(agent: agent, title: "Fixture topic",
                                            messages: [ChatMessage(role: .assistant, body: "We talked.")])]
        let state = try makeState(saved)
        let runner = ScriptedRunner()
        runner.script = { _ in #"{"memories":["Likes short replies","Already known"]}"# }
        let life = MemberLifeEngine(state: state, services: MemberLifeServices(
            runner: runner, workspace: root, activity: ActivityState(),
            report: { [unowned self] in memberReports.append($0) }, notify: { [unowned self] in notices.append($0) }))
        var watched: [Set<UUID>] = []
        life.onProposingChange = { watched.append($0) }
        XCTAssertTrue(life.addMemory(agent, text: "  Already known "))
        XCTAssertFalse(life.addMemory(agent, text: "   "))

        let topicID = try XCTUnwrap(state.archive.conversations.first?.id)
        life.proposeMemories(topicID: topicID)
        XCTAssertEqual(life.proposingMemory, [topicID])
        try await waitUntil { life.proposingMemory.isEmpty }
        XCTAssertEqual(watched, [[topicID], []])
        XCTAssertEqual(runner.requests.first?.access, .readOnly)
        let proposals = try XCTUnwrap(state.archive.members.first { $0.agent == agent }?.memoryProposals)
        XCTAssertEqual(proposals.map(\.text), ["Likes short replies"])
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.entries, ["Likes short replies"])
        XCTAssertEqual(notices.first?.member, state.archive.memberName(agent))
        guard case .proposed(let name, count: 1)? = memberReports.last else { return XCTFail("Missing proposal") }
        XCTAssertEqual(name, state.archive.memberName(agent))

        life.resolveProposal(agent, id: try XCTUnwrap(proposals.first?.id), keep: true)
        let member = try XCTUnwrap(state.archive.members.first { $0.agent == agent })
        XCTAssertEqual(member.memories.map(\.text), ["Already known", "Likes short replies"])
        XCTAssertTrue(member.memoryProposals.isEmpty)
    }

    func testAProposalStaysUntouchedWhileNothingCanBeEdited() throws {
        var saved = SavedState()
        let agent = try XCTUnwrap(saved.members.first?.agent)
        let proposal = MemoryEntry(text: "Likes short replies", source: .proposed)
        saved.members[0].memoryProposals = [proposal]
        let state = try makeState(saved)
        let life = MemberLifeEngine(state: state, services: MemberLifeServices(
            runner: ScriptedRunner(), workspace: root, activity: ActivityState(),
            report: { [unowned self] in memberReports.append($0) }))
        state.storageAvailable = false

        life.resolveProposal(agent, id: proposal.id, keep: false)
        life.resolveProposal(agent, id: proposal.id, keep: true)
        var member = try XCTUnwrap(state.archive.members.first { $0.agent == agent })
        XCTAssertEqual(member.memoryProposals.map(\.id), [proposal.id])
        XCTAssertTrue(member.memories.isEmpty)
        XCTAssertEqual(state.saves, 0)

        state.storageAvailable = true
        life.resolveProposal(agent, id: proposal.id, keep: false)
        member = try XCTUnwrap(state.archive.members.first { $0.agent == agent })
        XCTAssertTrue(member.memoryProposals.isEmpty)
        XCTAssertTrue(member.memories.isEmpty)
        XCTAssertEqual(state.saves, 1)
    }

    // MARK: Schedules

    func testTimerStartsOnceAndReleasesItsCallbackWithTheEngine() async throws {
        final class Counter { var ticks = 0 }
        let state = InMemoryState()
        let services = AutomationServices(activeRoomID: { nil }, activity: ActivityState(),
            post: { _, _, _, _ in false }, enqueueLive: { _, _ in false },
            memberChat: { _ in }, quotaExhausted: { _, _ in false })
        weak var owner: AutomationEngine?
        weak var captured: Counter?
        var extra = 0
        do {
            let engine = AutomationEngine(state: state, services: services)
            let counter = Counter()
            owner = engine
            captured = counter
            engine.start { [counter] _ in counter.ticks += 1 }
            engine.start { _ in extra += 1 }
            for _ in 0..<100 where counter.ticks == 0 { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(counter.ticks, 1)
            XCTAssertEqual(extra, 0)
            withExtendedLifetime(engine) {}
        }
        XCTAssertNil(owner)
        for _ in 0..<100 where captured != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(captured)
    }

    func testDueSchedulesPostRemindOrSkipAndNeverMakeUpMissedOnes() throws {
        var saved = SavedState()
        let room = TeamRoom(title: "Fixture lounge", participants: [])
        saved.rooms = [room]
        let state = try makeState(saved)
        var posts: [(UUID, String)] = []
        let activity = ActivityState()
        var queuedForLive: [String] = []
        var feedback: [RoomReport] = []
        var reminders: [(RoomNotice, String)] = []
        let automation = AutomationEngine(state: state, services: AutomationServices(
            activeRoomID: { room.id }, activity: activity,
            post: { roomID, text, _, _ in posts.append((roomID, text)); return true },
            enqueueLive: { _, text in queuedForLive.append(text); return true },
            memberChat: { _ in }, quotaExhausted: { _, _ in false },
            report: { feedback.append($0) }, notify: { title, text in reminders.append((title, text)) }))
        let calendar = Calendar.current
        let now = Date()
        let soon = try XCTUnwrap(calendar.date(byAdding: .minute, value: 1, to: now))
        automation.saveSchedule(name: "Post", text: "Hello room", kind: .once, hour: 0, minute: 0, onceAt: soon,
                                action: .roomMessage, target: nil)
        automation.saveSchedule(name: "Remind", text: "Stretch", kind: .once, hour: 0, minute: 0, onceAt: soon,
                                action: .reminder, target: nil)
        automation.saveSchedule(name: "", text: "Nameless", hour: 9, minute: 0, action: .reminder, target: nil)
        XCTAssertEqual(state.archive.schedules.count, 2)
        XCTAssertEqual(state.archive.schedules.first?.roomID, room.id)

        automation.tick(now: soon.addingTimeInterval(5))
        XCTAssertEqual(posts.map(\.1), ["Hello room"])
        XCTAssertEqual(reminders.map(\.0), [.reminder(name: "Remind")])
        XCTAssertEqual(reminders.map(\.1), ["Stretch"])
        XCTAssertEqual(feedback.count, 2)
        guard case .rejected(.invalidSchedule)? = feedback.first,
              case .reminder(name: "Remind", text: "Stretch")? = feedback.last else {
            return XCTFail("Expected the invalid schedule and then the reminder")
        }
        XCTAssertEqual(state.archive.scheduleRuns.map(\.outcome), [.done, .done])

        activity.liveActive = true
        automation.saveSchedule(name: "Live", text: "On air", kind: .once, hour: 0, minute: 0, onceAt: soon,
                                action: .roomMessage, target: nil)
        automation.tick(now: soon.addingTimeInterval(5))
        XCTAssertEqual(queuedForLive, ["On air"])
        XCTAssertEqual(posts.count, 1)

        automation.saveSchedule(name: "Late", text: "Too late", kind: .once, hour: 0, minute: 0, onceAt: soon,
                                action: .reminder, target: nil)
        automation.tick(now: soon.addingTimeInterval(6 * 3_600))
        XCTAssertEqual(state.archive.scheduleRuns.last?.outcome, .skipped)
        XCTAssertEqual(reminders.count, 1)
    }

    func testATurnedAwayScheduledMessageWaitsAndIsSentOnceWithinTheGracePeriod() throws {
        var saved = SavedState()
        let room = TeamRoom(title: "Fixture lounge", participants: [])
        saved.rooms = [room]
        let state = try makeState(saved)
        var accepts = false
        var posts: [String] = []
        let automation = AutomationEngine(state: state, services: AutomationServices(
            activeRoomID: { room.id }, activity: ActivityState(),
            post: { _, text, _, _ in
                guard accepts else { return false }
                posts.append(text); return true
            },
            enqueueLive: { _, _ in true }, memberChat: { _ in }, quotaExhausted: { _, _ in false }))
        let soon = Date().addingTimeInterval(60)
        automation.saveSchedule(name: "Post", text: "Hello room", kind: .once, hour: 0, minute: 0, onceAt: soon,
                                action: .roomMessage, target: nil)
        automation.saveSchedule(name: "Second", text: "Also waits", kind: .once, hour: 0, minute: 0,
                                onceAt: soon.addingTimeInterval(1), action: .roomMessage, target: nil)

        // Turned away: nothing is recorded and both stay switched on.
        automation.tick(now: soon.addingTimeInterval(5))
        XCTAssertTrue(posts.isEmpty)
        XCTAssertTrue(state.archive.scheduleRuns.isEmpty)
        XCTAssertEqual(state.archive.schedules.map(\.enabled), [true, true])

        // The room takes messages again within the grace period: each goes out once.
        accepts = true
        automation.tick(now: soon.addingTimeInterval(30))
        automation.tick(now: soon.addingTimeInterval(31))
        XCTAssertEqual(posts, ["Hello room", "Also waits"])
        XCTAssertEqual(state.archive.scheduleRuns.map(\.outcome), [.done, .done])

        // One turned away past the grace period is skipped, not reported as sent.
        accepts = false
        automation.saveSchedule(name: "Missed", text: "Turned away", kind: .once, hour: 0, minute: 0,
                                onceAt: soon.addingTimeInterval(2), action: .roomMessage, target: nil)
        automation.tick(now: soon.addingTimeInterval(30))
        automation.tick(now: soon.addingTimeInterval(2 + LocalAutomation.grace + 1))
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(state.archive.scheduleRuns.map(\.outcome), [.done, .done, .skipped])
    }

    // MARK: Pictures

    func testReferencePicturesAreCheckedAndAFailedPictureIsNotResent() async throws {
        var saved = SavedState()
        let codex = try XCTUnwrap(saved.members.first { $0.executor == .codex })
        saved.rooms = [TeamRoom(title: "Fixture lounge", participants: [codex.agent])]
        let state = try makeState(saved)
        let runner = ScriptedRunner()
        runner.script = { _ in throw NativeCLIError.processFailed("Fixture failure") }
        let activity = ActivityState()
        var feedback: [RoomReport] = []
        let images = ImageGenerationEngine(state: state, services: ImageGenerationServices(
            runner: runner, workspace: root, activity: activity,
            report: { feedback.append($0) }))

        XCTAssertNil(images.storeReference(nil, fileName: "missing.png"))
        XCTAssertNil(images.storeReference(Data("not a picture".utf8), fileName: "note.txt"))
        XCTAssertEqual(feedback.count, 2)
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII="))
        let reference = try XCTUnwrap(images.storeReference(png, fileName: "ref.png"))
        XCTAssertEqual(images.imageData(reference), png)

        let room = try XCTUnwrap(state.archive.rooms.first)
        XCTAssertEqual(images.availableMember(in: room)?.agent, codex.agent)
        var started = false
        images.generateImage(request: "A small cat", references: [reference], in: room) { started = true }
        XCTAssertTrue(started)
        XCTAssertTrue(activity.roomRunning)
        try await waitUntil { !activity.roomRunning }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(runner.requests.first?.options.imageGeneration == true)
        XCTAssertEqual(state.archive.rooms.first?.entries.last?.delivery, .failed)
    }

    // MARK: Older projects

    func testAnOlderProjectIsAddedDiscussedAndRecoveredWithoutReplay() async throws {
        let state = try makeState()
        let folder = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let runner = ScriptedRunner()
        runner.script = { "Advice from \($0.agent.rawValue)" }
        let activity = ActivityState()
        let projects = LegacyProjectEngine(state: state, services: LegacyProjectServices(
            runner: runner, activity: activity, report: { [unowned self] in reports.append($0) }))

        XCTAssertFalse(projects.addProject(title: "  ", folder: folder.path, task: "Task"))
        XCTAssertTrue(projects.addProject(title: "Fixture", folder: folder.path, task: "Do the task"))
        let id = try XCTUnwrap(state.archive.projects.first?.id)
        XCTAssertFalse(projects.discussProject(id: id, request: "   "))
        XCTAssertTrue(projects.discussProject(id: id, request: "How should we start?"))
        XCTAssertTrue(activity.projectBusy)
        try await waitUntil { !activity.projectBusy }
        let discussion = try XCTUnwrap(projects.workflow(for: id)?.discussion)
        XCTAssertEqual(discussion.first?.body, "How should we start?")
        XCTAssertEqual(discussion.count, 1 + runner.requests.count)
        XCTAssertTrue(runner.requests.allSatisfy { $0.access == .readOnly })

        var archive = state.archive
        archive.projects[0].phase = .executing
        LegacyProjectEngine.recoverInterruptedRuns(in: &archive, reason: "Fixture restart")
        XCTAssertEqual(archive.projects[0].phase, .failed)
        XCTAssertTrue(archive.projects[0].report.hasPrefix("Fixture restart"))
    }
}
