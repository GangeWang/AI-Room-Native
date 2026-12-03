import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

final class RoundtableStoreTests: XCTestCase {
    @MainActor
    func testReviewKeepsFourPreparationsIndependentAndCompilesPeerFindings() async throws {
        let deepSeek = MemberID(rawValue: "fixture-deepseek")
        let gemini = MemberID(rawValue: "fixture-gemini")
        let participants: [MemberID] = [.claude, .codex, deepSeek, gemini]
        let markers = Dictionary(uniqueKeysWithValues: participants.enumerated().map {
            ($0.element, "RT-REVIEW-MARKER-\($0.offset)")
        })
        let runner = FakeCLIRunner(markers.mapValues { .init(result: .success(CLIRunResult(text: $0))) })
        let cards = MemberCard.defaults + [
            MemberCard(agent: deepSeek, executor: .deepseek), MemberCard(agent: gemini, executor: .antigravity),
        ]
        let (model, persistence) = try await makeModel(state: SavedState(members: cards), runner: runner)
        let table = model.roundtable
        let material = "Synthetic material for independent review."
        table.openRoundtable(title: "Fixture review", kind: .review, material: material, attachments: [],
                             members: participants, lead: .claude, peerReview: true)
        try await waitFor { !table.roundtableRunning }
        let prepared = try XCTUnwrap(table.topics.first)
        XCTAssertEqual(prepared.status, .prepared)
        XCTAssertEqual(table.selectedRoundtableID, prepared.id)
        XCTAssertEqual(Set(prepared.submissions.map(\.agent)), Set(participants))
        XCTAssertEqual(runner.requests.count, 4)
        for request in runner.requests {
            XCTAssertTrue(request.prompt.contains(material))
            XCTAssertTrue(request.prompt.contains("請獨立檢查"))
            XCTAssertEqual(request.access, .readOnly)
            XCTAssertFalse(markers.values.contains(where: request.prompt.contains))
        }

        table.revealRoundtable(prepared.id)
        try await waitFor { !table.roundtableRunning && !table.roomRunning }
        let peerRequests = runner.requests.filter { $0.prompt.contains("=== 其他成員的版本 ===") }
        XCTAssertEqual(peerRequests.count, 4)
        for request in peerRequests {
            for (agent, marker) in markers {
                XCTAssertEqual(request.prompt.contains(marker), request.agent != agent)
            }
        }
        let compiler = try XCTUnwrap(runner.requests.first { $0.prompt.contains("去重的問題清單") })
        XCTAssertEqual(compiler.agent, .claude)
        XCTAssertEqual(compiler.access, .readOnly)
        XCTAssertTrue(markers.values.allSatisfy(compiler.prompt.contains))
        let discussed = try XCTUnwrap(table.topics.first)
        XCTAssertEqual(discussed.status, .discussing)
        XCTAssertEqual(discussed.peerReviews.count, 4)
        XCTAssertEqual(discussed.findings, markers[.claude])
        XCTAssertEqual(table.room(for: discussed)?.roundtableID, discussed.id)
        XCTAssertFalse(table.lounge.loungeRooms.contains { $0.id == discussed.roomID })
        table.adoptCandidate(prepared.id, agent: .claude)
        XCTAssertNil(table.topics.first?.adopted)
        XCTAssertEqual(try persistence.load().roundtableTopics.first, table.topics.first)
    }

    @MainActor
    func testCandidateIsAdoptedAndConfirmedMinutesAreHandedOffOnce() async throws {
        let first = "RT-CANDIDATE-ALPHA", second = "RT-CANDIDATE-BETA"
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: first))),
            .codex: .init(result: .success(CLIRunResult(text: second))),
        ])
        let project = ProjectFlow(title: "Fixture receiving project", folder: "", members: [.claude, .codex])
        let (model, persistence) = try await makeModel(state: SavedState(projectFlows: [project]), runner: runner)
        let table = model.roundtable
        let folder = persistence.root.appendingPathComponent("candidate-input", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("source.txt")
        let source = Data("Synthetic source contents".utf8)
        try source.write(to: file)
        let attachments = table.storeRoundtableAttachments([file])
        XCTAssertEqual(attachments.count, 1)

        table.openRoundtable(title: "Fixture candidates", kind: .candidates, material: "Write a fixture candidate.",
                             attachments: attachments, folder: folder.path, members: [.claude, .codex],
                             lead: .claude, peerReview: false)
        try await waitFor { !table.roundtableRunning }
        let topic = try XCTUnwrap(table.topics.first)
        XCTAssertEqual(topic.status, .prepared)
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(runner.requests.allSatisfy {
            $0.prompt.contains("請獨立完成") && $0.prompt.contains("Synthetic source contents") && $0.access == .scratch
        })
        table.revealRoundtable(topic.id)
        try await waitFor { !table.roundtableRunning && !table.roomRunning }
        XCTAssertEqual(table.topics.first?.status, .discussing)

        table.adoptCandidate(topic.id, agent: .codex)
        XCTAssertEqual(table.topics.first?.adopted, .codex)
        table.handoffTopicToFlow(topic.id, flowID: project.id)
        XCTAssertEqual(model.archive.projectFlows.first?.materials, [])
        table.concludeRoundtable(topic.id, by: .claude)
        try await waitFor { !table.roomRunning }
        let concluded = try XCTUnwrap(table.topics.first)
        XCTAssertEqual(concluded.status, .conclusion)
        XCTAssertEqual(concluded.conclusion, first)
        XCTAssertEqual(table.room(for: concluded)?.entries.last(where: \.isMinutes)?.delivery, .completed)

        table.confirmConclusion(topic.id)
        table.handoffTopicToFlow(topic.id, flowID: project.id)
        table.handoffTopicToFlow(topic.id, flowID: project.id)
        let saved = try persistence.load()
        XCTAssertEqual(saved.roundtableTopics.first?.status, .confirmed)
        XCTAssertEqual(saved.roundtableTopics.first?.handoffProjectID, project.id)
        let materials = try XCTUnwrap(saved.projectFlows.first?.materials)
        XCTAssertEqual(materials.count, 1)
        XCTAssertTrue(materials.first?.contains(first) == true)
        XCTAssertTrue(materials.first?.contains(second) == true)
        XCTAssertEqual(try Data(contentsOf: file), source)
    }

    @MainActor
    func testProposalComparisonCanSkipReviewsAndAdoptOnlySuccessfulAlternatives() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "RT-PROPOSAL-ALPHA"))),
            .codex: .init(result: .failure(FixtureFailure())),
        ])
        let (model, _) = try await makeModel(runner: runner)
        let table = model.roundtable
        table.openRoundtable(title: "Fixture proposals", kind: .proposals, material: "Compare two synthetic plans.",
                             attachments: [], members: [.claude, .codex], lead: .claude, peerReview: true)
        try await waitFor { !table.roundtableRunning }
        let topic = try XCTUnwrap(table.topics.first)
        XCTAssertEqual(topic.status, .prepared)
        XCTAssertEqual(topic.completed, 1)
        XCTAssertTrue(runner.requests.allSatisfy { $0.prompt.contains("請獨立提出一個方案") })
        table.revealRoundtable(topic.id, skipPendingReviews: true)
        try await waitFor { !table.roundtableRunning && !table.roomRunning }
        XCTAssertEqual(table.topics.first?.status, .discussing)
        XCTAssertEqual(table.topics.first?.peerReviews, [])
        XCTAssertTrue(table.topics.first?.findings.contains("RT-PROPOSAL-ALPHA") == true)

        table.adoptCandidate(topic.id, agent: .codex)
        XCTAssertNil(table.topics.first?.adopted)
        table.adoptCandidate(topic.id, agent: .claude)
        XCTAssertEqual(table.topics.first?.adopted, .claude)
    }

    @MainActor
    func testStopAllCancelsEachIndependentPreparation() async throws {
        let held = FakeCLIRunner.Stub(result: .success(CLIRunResult(text: "Unconfirmed preparation")), waitsForRelease: true)
        let runner = FakeCLIRunner([.claude: held, .codex: held])
        let (model, persistence) = try await makeModel(runner: runner)
        defer { runner.requests.forEach { runner.release($0.id) } }
        model.roundtable.openRoundtable(title: "Fixture cancellation", kind: .review, material: "Stop fixture preparation.",
                                        attachments: [], members: [.claude, .codex], lead: .claude, peerReview: false)
        try await waitFor { runner.requests.count == 2 }
        XCTAssertTrue(model.anythingRunning)
        XCTAssertFalse(model.canRestore)
        model.stopAll()
        try await waitFor { !model.roundtable.roundtableRunning }
        XCTAssertEqual(Set(runner.cancellations), Set(runner.requests.map(\.id)))
        XCTAssertEqual(runner.requests.count, 2)
        let saved = try XCTUnwrap(try persistence.load().roundtableTopics.first)
        XCTAssertEqual(saved.status, .preparing)
        XCTAssertEqual(saved.completed, 0)
        XCTAssertEqual(saved.submissions.count, 2)
        XCTAssertTrue(model.canRestore)
    }

    private struct FixtureFailure: LocalizedError {
        var errorDescription: String? { "Synthetic unavailable response" }
    }

    @MainActor
    private func makeModel(state: SavedState = SavedState(), runner: FakeCLIRunner)
        async throws -> (WorkbenchModel, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-roundtable-\(UUID())", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let persistence = try LocalStateStore(root: root, protector: TestStateProtector())
        try persistence.save(state)
        let model = WorkbenchModel(store: persistence, startsBackgroundWork: false, runner: runner)
        try await waitFor { model.stateLoaded }
        XCTAssertTrue(model.storageAvailable)
        return (model, persistence)
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The roundtable did not reach the expected state.")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
