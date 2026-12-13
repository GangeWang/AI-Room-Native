import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

final class RoundtableStoreTests: XCTestCase {
    @MainActor
    func testPickerCancellationLeavesNoSealedAttachment() async throws {
        let (model, store) = try await makeModel(runner: FakeCLIRunner([:]))
        let file = store.root.appendingPathComponent("fixture.txt")
        try Data("Only in the picker".utf8).write(to: file)
        let state = store.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: state)
        let contents = try FileManager.default.contentsOfDirectory(atPath: store.root.path).sorted()
        // Dismissing the sheet discards the returned values without calling openRoundtable.
        XCTAssertEqual(model.roundtable.pickMaterial([file]).files.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path).sorted(), contents)
        XCTAssertTrue(model.roundtable.topics.isEmpty)
        XCTAssertEqual(try Data(contentsOf: state), before)
    }

    @MainActor
    func testPickerCannotImportWhileSavingIsSuspended() async throws {
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(runner: runner)
        let table = model.roundtable
        let good = try store.backup()
        let state = store.root.appendingPathComponent("state.aesgcm")
        let broken = Data("unreadable".utf8)
        try broken.write(to: state)
        let file = store.root.appendingPathComponent("fixture.txt")
        try Data("Only in the picker".utf8).write(to: file)
        let selection = table.pickMaterial([file])
        XCTAssertEqual(selection.files.count, 1)
        func checkBlocked() throws {
            XCTAssertFalse(table.canOpenTopic)
            let blocked = table.pickMaterial([file])
            XCTAssertTrue(blocked.files.isEmpty)
            XCTAssertEqual(blocked.problems, ["現在不能附加檔案：存檔無法使用或圓桌正在進行，這次選的檔案沒有加入。"])
            XCTAssertTrue(table.pickMaterial([]).problems.isEmpty)
            XCTAssertFalse(table.openRoundtable(title: "Blocked", kind: .review, material: "", attachments: [],
                members: [.claude, .codex], lead: .claude, peerReview: false, pickedFiles: selection.files))
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("attachments").path))
            XCTAssertTrue(table.topics.isEmpty)
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertEqual(try Data(contentsOf: state), broken)
        }
        model.restore(from: good)
        XCTAssertEqual(model.storage, .unavailable)
        try checkBlocked()
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.storage, .memoryOnly)
        try checkBlocked()
        model.restore(from: good)
        model.confirmUnverifiedRestore()
        XCTAssertTrue(table.canOpenTopic)
    }

    @MainActor
    func testAPickShowsEveryProblemIncludingTooMany() async throws {
        let (model, store) = try await makeModel(runner: FakeCLIRunner([:]))
        let blob = store.root.appendingPathComponent("blob.bin")
        try Data([0, 1, 2]).write(to: blob)
        let notes = try (0..<AttachmentPolicy.maxPerMessage).map { index -> URL in
            let url = store.root.appendingPathComponent("n\(index).txt")
            try Data("x".utf8).write(to: url)
            return url
        }
        let selection = model.roundtable.pickMaterial([blob] + notes)
        let unreadable = AttachmentError.unsupported("blob.bin").localizedDescription
        let tooMany = AttachmentError.tooMany.localizedDescription
        XCTAssertEqual(selection.problems, [unreadable, tooMany])
        XCTAssertEqual(NewRoundtableSheet.pickProblem(selection.problems), unreadable + "\n" + tooMany)
        XCTAssertEqual(NewRoundtableSheet.pickProblem([tooMany]), tooMany)
        XCTAssertNil(NewRoundtableSheet.pickProblem([]))
        let worst = (0..<AttachmentPolicy.maxPerMessage).map { AttachmentError.unsupported("b\($0).bin").localizedDescription }
            + [tooMany]
        let lines = try XCTUnwrap(NewRoundtableSheet.pickProblem(worst)).split(separator: "\n")
        XCTAssertEqual(lines.count, NewRoundtableSheet.problemLineLimit, "the worst pick still fits")
    }

    @MainActor
    func testInvalidTopicDoesNotImportSelectedFilesOrCallMembers() async throws {
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(runner: runner)
        let table = model.roundtable
        let file = store.root.appendingPathComponent("fixture.txt")
        try Data("Synthetic source".utf8).write(to: file)
        let picked = table.pickMaterial([file]).files
        let state = store.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: state)
        XCTAssertEqual(picked.count, 1)
        XCTAssertFalse(table.openRoundtable(title: "Invalid", kind: .review, material: "", attachments: [],
            members: [.claude], lead: .claude, peerReview: false, pickedFiles: picked))
        XCTAssertFalse(table.openRoundtable(title: "Invalid", kind: .review, material: "Text", attachments: [],
            folder: file.path, members: [.claude, .codex], lead: .claude, peerReview: false, pickedFiles: picked))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("attachments").path))
        XCTAssertEqual(try Data(contentsOf: state), before)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    @MainActor
    func testFailedTopicSaveDoesNotPublishOrStart() async throws {
        let stub = FakeCLIRunner.Stub(result: .success(CLIRunResult(text: "Synthetic result")))
        let runner = FakeCLIRunner([.claude: stub, .codex: stub])
        let (model, store) = try await makeModel(runner: runner)
        let table = model.roundtable
        let fm = FileManager.default
        let existing = UUID()
        let old = Data("Existing attachment".utf8)
        try store.storeAttachment(old, id: existing)
        let directory = store.root.appendingPathComponent("attachments")
        let before = try fm.contentsOfDirectory(atPath: directory.path)
        let file = store.root.appendingPathComponent("fixture.txt")
        let source = Data("Original selected source".utf8)
        try source.write(to: file)
        let picked = table.pickMaterial([file]).files
        let attachment = try XCTUnwrap(picked.first?.attachment)
        try Data("Changed after selection".utf8).write(to: file)
        let state = store.root.appendingPathComponent("state.aesgcm")
        let original = store.root.appendingPathComponent("original")
        try fm.moveItem(at: state, to: original)
        try fm.createDirectory(at: state, withIntermediateDirectories: false)
        func submit() -> Bool {
            table.openRoundtable(title: "Retry", kind: .review, material: "", attachments: [],
                members: [.claude, .codex], lead: .claude, peerReview: false, pickedFiles: picked)
        }
        XCTAssertFalse(submit())
        XCTAssertNotNil(table.statusMessage)
        XCTAssertNil(table.selectedRoundtableID)
        XCTAssertTrue(table.topics.isEmpty)
        XCTAssertFalse(table.roundtableRunning)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), before)
        XCTAssertEqual(try store.loadAttachment(id: existing), old)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: store.root.path).contains { $0.hasPrefix(".material-") })

        try fm.removeItem(at: state)
        try fm.moveItem(at: original, to: state)
        XCTAssertTrue(submit())
        XCTAssertFalse(table.canOpenTopic)
        XCTAssertFalse(submit())
        XCTAssertTrue(table.pickMaterial([file]).files.isEmpty)
        let saved = try store.load()
        XCTAssertEqual(saved.roundtableTopics.count, 1)
        XCTAssertEqual(saved.roundtableTopics.first?.attachments, [attachment])
        XCTAssertEqual(try store.loadAttachment(id: attachment.id), source)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 2)
        let sealed = directory.appendingPathComponent("\(attachment.id.uuidString).aesgcm")
        XCTAssertNil(try Data(contentsOf: sealed).range(of: source))
        for file in [state, sealed] {
            let permissions = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(permissions?.intValue, 0o600)
        }
        try await waitFor { !table.roundtableRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(runner.requests.allSatisfy {
            $0.prompt.contains("Original selected source") && !$0.prompt.contains("Changed after selection")
        })
    }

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

        let leadIndex = try XCTUnwrap(model.archive.members.firstIndex { $0.agent == .claude })
        model.archive.members[leadIndex].persona = "Fixture review persona"
        model.archive.members[leadIndex].userTitle = "Fixture owner title"
        table.revealRoundtable(prepared.id)
        try await waitFor { !table.roundtableRunning && !table.roomRunning }
        let peerRequests = runner.requests.filter { $0.prompt.contains("=== 其他成員的版本 ===") }
        XCTAssertEqual(peerRequests.count, 4)
        for request in peerRequests {
            XCTAssertEqual(request.prompt.contains("Fixture review persona"), request.agent == .claude)
            XCTAssertEqual(request.prompt.contains("Fixture owner title"), request.agent == .claude)
            for (agent, marker) in markers {
                XCTAssertEqual(request.prompt.contains(marker), request.agent != agent)
            }
        }
        let compiler = try XCTUnwrap(runner.requests.first { $0.prompt.contains("去重的問題清單") })
        XCTAssertEqual(compiler.agent, .claude)
        XCTAssertEqual(compiler.access, .readOnly)
        XCTAssertTrue(compiler.prompt.contains("Fixture review persona"))
        XCTAssertTrue(compiler.prompt.contains("Fixture owner title"))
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
        let picked = table.pickMaterial([file]).files
        XCTAssertEqual(picked.count, 1)

        table.openRoundtable(title: "Fixture candidates", kind: .candidates, material: "Write a fixture candidate.",
                             attachments: [], folder: folder.path, members: [.claude, .codex],
                             lead: .claude, peerReview: false, pickedFiles: picked)
        try await waitFor { !table.roundtableRunning }
        let topic = try XCTUnwrap(table.topics.first)
        let attachment = try XCTUnwrap(topic.attachments.first)
        XCTAssertEqual(try persistence.loadAttachment(id: attachment.id), source)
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
        let source = Data("Fixture source to inline.".utf8)
        let text = ChatAttachment(fileName: "source.txt", kind: .text, mediaType: "text/plain", byteCount: source.count)
        let document = Data("%PDF-1.4\n%%EOF".utf8)
        let pdf = ChatAttachment(fileName: "source.pdf", kind: .pdf, mediaType: "application/pdf", byteCount: document.count)
        try persistence.storeAttachment(source, id: text.id)
        try persistence.storeAttachment(document, id: pdf.id)

        model.roundtable.openRoundtable(title: "Fixture cancellation", kind: .review, material: "Stop fixture preparation.",
                                        attachments: [text, pdf], members: [.claude, .codex], lead: .claude, peerReview: false)
        try await waitFor { runner.requests.count == 2 }
        XCTAssertTrue(runner.requests.allSatisfy { $0.prompt.contains("Fixture source to inline.") })
        let claude = try XCTUnwrap(runner.requests.first { $0.agent == .claude })
        let codex = try XCTUnwrap(runner.requests.first { $0.agent == .codex })
        let staged = try XCTUnwrap(claude.options.attachments.first)
        XCTAssertEqual(staged.attachment, pdf)
        XCTAssertEqual(try Data(contentsOf: staged.file), document)
        let scratch = staged.file.deletingLastPathComponent()
        let permissions = try FileManager.default.attributesOfItem(atPath: scratch.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o700)
        XCTAssertEqual(codex.options.attachments.map(\.attachment), [pdf])
        XCTAssertEqual(codex.options.attachments.first?.file, staged.file)
        XCTAssertTrue(model.anythingRunning)
        XCTAssertFalse(model.canRestore)
        let late = persistence.root.appendingPathComponent("late.txt")
        try Data("Picked while preparing".utf8).write(to: late)
        let blocked = model.roundtable.pickMaterial([late])
        XCTAssertTrue(blocked.files.isEmpty)
        XCTAssertEqual(blocked.problems, [RoundtableStore.pickBlocked(.zhTW)])
        XCTAssertEqual(RoundtableStore.pickBlocked(.english),
                       "Files can't be attached right now: saving is unavailable or a roundtable is running. The files you picked were not added.")
        model.stopAll()
        try await waitFor { !model.roundtable.roundtableRunning }
        XCTAssertEqual(Set(runner.cancellations), Set(runner.requests.map(\.id)))
        XCTAssertEqual(runner.requests.count, 2)
        let saved = try XCTUnwrap(try persistence.load().roundtableTopics.first)
        XCTAssertEqual(saved.status, .preparing)
        XCTAssertEqual(saved.completed, 0)
        XCTAssertEqual(saved.submissions.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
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
        XCTAssertEqual(model.storage, .saved)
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
