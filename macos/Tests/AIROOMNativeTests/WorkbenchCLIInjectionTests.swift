import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

struct FakeQuotaReader: AccountQuotaReading {
    let result: AccountQuota
    func query(agent: Executor, settings: NativeSettings, timeout: TimeInterval) async -> AccountQuota { result }
}

final class WorkbenchCLIInjectionTests: XCTestCase {
    private struct FixtureError: LocalizedError {
        var errorDescription: String? { "Synthetic CLI failure" }
    }

    @MainActor
    func testDeskPersistsReplyAndClearsBusyState() async throws {
        let reply = CLIRunResult(text: "Fixture desk reply.", model: "fixture-model", sessionID: "fixture-session")
        let runner = FakeCLIRunner([.claude: .init(result: .success(reply), waitsForRelease: true)])
        var state = SavedState()
        let member = try XCTUnwrap(state.members.firstIndex { $0.agent == .claude })
        state.members[member].defaultModel = "fixture-default"
        let (model, store) = try await makeModel(state: state, runner: runner)
        defer { runner.requests.forEach { runner.release($0.id) } }
        XCTAssertEqual(runner.modelChoice(for: .claude).model, "fixture-default")

        let prompt = "Review the fixture."
        model.desk.chatDrafts[.claude] = prompt
        model.desk.submit(to: .claude)
        XCTAssertTrue(model.activity.busyAgents.contains(.claude))
        XCTAssertFalse(model.lifecycle.host.canRestore)

        try await waitFor { runner.requests.count == 1 }
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(request.agent, .claude)
        XCTAssertTrue(request.prompt.contains(prompt))
        XCTAssertEqual(request.access, .stagedWrite)
        runner.release(request.id)

        try await waitFor { !model.activity.busyAgents.contains(.claude) }
        XCTAssertTrue(model.lifecycle.host.canRestore)
        let topic = try XCTUnwrap(model.desk.activeTopic(for: .claude))
        XCTAssertEqual(topic.messages.map(\.body), [prompt, reply.text])
        XCTAssertEqual(topic.messages.last?.modelUsed, reply.model)
        XCTAssertEqual(topic.sessionID, reply.sessionID)
        XCTAssertTrue(topic.canContinueSession)
        XCTAssertEqual(try store.load().conversations.first(where: { $0.id == topic.id }), topic)
    }

    @MainActor
    func testStoppingDeskCancelsTheActiveRequestAndReplacesThePartialReply() async throws {
        let partial = "Unconfirmed fixture fragment."
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "Unused final reply")),
                                                  waitsForRelease: true, partial: partial)])
        let (model, _) = try await makeModel(runner: runner)
        defer { runner.requests.forEach { runner.release($0.id) } }

        model.desk.chatDrafts[.claude] = "Wait for cancellation."
        model.desk.submit(to: .claude)
        try await waitFor { model.desk.messages(for: .claude).last?.body == partial }
        let request = try XCTUnwrap(runner.requests.first)
        model.desk.stop(agent: .claude)
        XCTAssertEqual(runner.cancellations, [request.id])
        XCTAssertFalse((model.status.message ?? "").isEmpty)

        try await waitFor { !model.activity.busyAgents.contains(.claude) }
        let messages = model.desk.messages(for: .claude)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        let reply = try XCTUnwrap(messages.last)
        XCTAssertFalse(reply.body.contains(partial))
        XCTAssertTrue(reply.body.contains(CancellationError().localizedDescription))
        XCTAssertNil(model.desk.activeTopic(for: .claude)?.sessionID)
    }

    @MainActor
    func testDeskFailurePreservesHistoryAndClearsThePreviousSession() async throws {
        let previousReply = ChatMessage(role: .assistant, body: "Earlier fixture reply.")
        var previousTopic = Conversation(agent: .claude, messages: [previousReply])
        previousTopic.sessionID = "previous-session"
        previousTopic.sessionThrough = previousReply.id
        let runner = FakeCLIRunner([.claude: .init(result: .failure(FixtureError()))])
        let (model, _) = try await makeModel(state: SavedState(conversations: [previousTopic]), runner: runner)
        let prompt = "Return the fixture error."
        model.desk.chatDrafts[.claude] = prompt
        model.desk.submit(to: .claude)

        try await waitFor { !model.activity.busyAgents.contains(.claude) }
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(request.options.session?.resumeID, "previous-session")
        let topic = try XCTUnwrap(model.desk.activeTopic(for: .claude))
        XCTAssertEqual(topic.messages.count, 3)
        XCTAssertEqual(topic.messages.first, previousReply)
        XCTAssertEqual(topic.messages.dropFirst().first?.body, prompt)
        XCTAssertTrue(topic.messages.last?.body.contains(FixtureError().localizedDescription) == true)
        XCTAssertNil(topic.sessionID)
        XCTAssertNil(topic.sessionThrough)
    }

    @MainActor
    func testLoungeCompletesAReadOnlyTurnUsingTheInjectedRunner() async throws {
        let text = "Fixture lounge reply."
        let reply = CLIRunResult(text: #"{"action":"speak","body":"Fixture lounge reply."}"#, sessionID: "fixture-lounge")
        let runner = FakeCLIRunner([.claude: .init(result: .success(reply))])
        var lounge = LoungeState(style: .meeting)
        lounge.handRaise = false
        let room = TeamRoom(participants: [.claude], lounge: lounge)
        let (model, _) = try await makeModel(state: SavedState(rooms: [room]), runner: runner)

        let prompt = "Discuss the fixture."
        model.lounge.roomDraft = prompt
        model.lounge.sendToRoom()
        XCTAssertTrue(model.activity.roomRunning)
        try await waitFor { !model.activity.roomRunning }

        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(request.prompt.contains(prompt))
        XCTAssertEqual(request.access, .readOnly)
        let updated = try XCTUnwrap(model.lounge.activeRoom)
        XCTAssertEqual(updated.entries.map(\.body), [prompt, text])
        XCTAssertEqual(updated.entries.last?.delivery, .completed)
        XCTAssertEqual(updated.lounge.phase, .waitingUser)
        XCTAssertEqual(updated.sessions[MemberID.claude.rawValue]?.id, reply.sessionID)
    }

    @MainActor
    func testRoundtableStoresBothIndependentPreparations() async throws {
        let first = "Fixture option A.", second = "Fixture option B."
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: first))),
            .codex: .init(result: .success(CLIRunResult(text: second))),
        ])
        let (model, store) = try await makeModel(runner: runner)
        let material = "Compare the fixture alternatives."
        model.roundtable.openRoundtable(title: "Fixture roundtable", kind: .proposals, material: material, attachments: [],
                             members: [.claude, .codex], lead: .claude, peerReview: false)
        XCTAssertTrue(model.activity.roundtableRunning)
        try await waitFor { !model.activity.roundtableRunning }

        XCTAssertEqual(runner.requests.count, 2)
        for request in runner.requests {
            XCTAssertTrue(request.prompt.contains(material))
            XCTAssertEqual(request.access, .readOnly)
            XCTAssertFalse(request.prompt.contains(first))
            XCTAssertFalse(request.prompt.contains(second))
        }
        let topic = try XCTUnwrap(model.archiveStore.archive.roundtableTopics.first)
        XCTAssertEqual(topic.status, .prepared)
        XCTAssertEqual(topic.calls, 2)
        XCTAssertEqual(topic.submissions.first(where: { $0.agent == .claude })?.text, first)
        XCTAssertEqual(topic.submissions.first(where: { $0.agent == .codex })?.text, second)
        XCTAssertEqual(try store.load().roundtableTopics.first, topic)
    }

    @MainActor
    func testQuotaRefreshUsesTheInjectedReader() async throws {
        let result = AccountQuota(agent: .codex, checkedAt: Date(timeIntervalSince1970: 1_800_000_000), windows: [])
        let runner = FakeCLIRunner([:])
        let (model, _) = try await makeModel(runner: runner, quotaReader: FakeQuotaReader(result: result))
        model.quotas.refresh(for: .codex)
        XCTAssertTrue(model.quotas.refreshing.contains(.codex))
        try await waitFor { !model.quotas.refreshing.contains(.codex) }
        XCTAssertEqual(model.quotas.samples[.codex], result)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    @MainActor
    private func makeModel(state: SavedState = SavedState(), runner: FakeCLIRunner,
                           quotaReader: any AccountQuotaReading = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        async throws -> (WorkbenchModel, LocalStateStore) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-cli-fixture-\(UUID())", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let store = try LocalStateStore(root: folder, protector: TestStateProtector())
        try store.save(state)
        let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: runner, quotaReader: quotaReader)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (model, store)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the workbench.")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
