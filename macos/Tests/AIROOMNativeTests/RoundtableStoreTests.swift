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
    func testStoredTopicRequiresPersistenceEvenWhenStorageIsAvailable() {
        let runner = FakeCLIRunner([:])
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: nil, runner: runner, status: status)
        let activity = AgentActivity()
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lounge = LoungeStore(archiveStore: archive, activity: activity, status: status,
                                 runner: runner, workspace: workspace)
        let table = RoundtableStore(archiveStore: archive, activity: activity, status: status,
                                    session: lounge.session)

        // Keep the other gates open. A text-only request can run in Core without a file store.
        archive.acceptLoadedState(SavedState())
        XCTAssertTrue(archive.storageAvailable)
        XCTAssertNil(archive.persistence)
        XCTAssertFalse(table.roundtableRunning)
        XCTAssertFalse(table.canOpenTopic)
        XCTAssertFalse(table.openRoundtable(title: "Fixture", kind: .review, material: "Text", attachments: [],
            members: [.claude, .codex], lead: .claude, peerReview: false))
        XCTAssertNil(table.selectedRoundtableID)
        XCTAssertTrue(table.topics.isEmpty)
        XCTAssertFalse(table.roundtableRunning)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    @MainActor
    func testPickingAndOpeningRecheckActivityWithoutWritingOrStartingWork() async throws {
        let runner = FakeCLIRunner([:])
        let (fixture, store) = try await makeFixture(runner: runner)
        let model = fixture.model
        let table = model.roundtable
        let file = store.root.appendingPathComponent("fixture.txt")
        try Data("Only in the picker".utf8).write(to: file)
        let primary = store.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: primary)
        let pick = table.pickMaterial([file])
        XCTAssertEqual(pick.files.count, 1)
        fixture.activity.roundtableRunning = true
        XCTAssertFalse(table.canOpenTopic)
        XCTAssertTrue(table.pickMaterial([file]).files.isEmpty)
        XCTAssertFalse(table.openRoundtable(title: "Busy", kind: .review, material: "", attachments: [],
            members: [.claude, .codex], lead: .claude, peerReview: false, pickedFiles: pick.files))
        fixture.activity.roundtableRunning = false
        XCTAssertTrue(table.canOpenTopic)
        XCTAssertFalse(table.openRoundtable(title: "Too few members", kind: .review, material: "", attachments: [],
            members: [.claude], lead: .claude, peerReview: false, pickedFiles: pick.files))
        XCTAssertTrue(table.topics.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(try Data(contentsOf: primary), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("attachments").path))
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
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        try checkBlocked()
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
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
        let (fixture, persistence) = try await makeFixture(state: SavedState(members: cards), runner: runner)
        let model = fixture.model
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

        let leadIndex = try XCTUnwrap(model.archiveStore.archive.members.firstIndex { $0.agent == .claude })
        fixture.state.archive.members[leadIndex].persona = "Fixture review persona"
        fixture.state.archive.members[leadIndex].userTitle = "Fixture owner title"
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
        XCTAssertFalse(model.lounge.loungeRooms.contains { $0.id == discussed.roomID })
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
        XCTAssertEqual(model.archiveStore.archive.projectFlows.first?.materials, [])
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
        XCTAssertTrue(model.activity.anythingRunning)
        XCTAssertFalse(model.lifecycle.host.canRestore)
        let late = persistence.root.appendingPathComponent("late.txt")
        try Data("Picked while preparing".utf8).write(to: late)
        let blocked = model.roundtable.pickMaterial([late])
        XCTAssertTrue(blocked.files.isEmpty)
        XCTAssertEqual(blocked.problems, [RoundtableStore.pickBlocked(.zhTW)])
        XCTAssertEqual(RoundtableStore.pickBlocked(.english),
                       "Files can't be attached right now: saving is unavailable or a roundtable is running. The files you picked were not added.")
        model.stopAll()
        let expected = Set(runner.requests.map(\.id))
        XCTAssertEqual(Set(runner.cancellations), expected)
        guard Set(runner.cancellations) == expected else { return }
        try await waitFor { !model.roundtable.roundtableRunning }
        XCTAssertEqual(runner.cancellations.count, expected.count)
        XCTAssertEqual(runner.requests.count, 2)
        let saved = try XCTUnwrap(try persistence.load().roundtableTopics.first)
        XCTAssertEqual(saved.status, .preparing)
        XCTAssertEqual(saved.completed, 0)
        XCTAssertEqual(saved.submissions.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
        XCTAssertTrue(model.lifecycle.host.canRestore)
    }

    @MainActor
    func testMissingTextBlocksEveryoneAndRetryReadsRepairedFile() async throws {
        let missing = try AttachmentPolicy.classify(fileName: "missing-notes.txt", data: Data("ok".utf8))
        let topic = RoundtableTopic(title: "Retry", kind: .review, material: "Check", attachments: [missing],
                                    members: [.claude, .codex], lead: .claude)
        var saved = SavedState()
        saved.roundtableTopics = [topic]
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(state: saved, runner: runner)
        let table = model.roundtable
        XCTAssertFalse(table.openRoundtable(title: "Missing", kind: .review, material: "Check", attachments: [missing],
            members: [.claude, .codex], lead: .claude, peerReview: false))
        try await waitFor { !table.roundtableRunning }
        XCTAssertEqual(try store.load().roundtableTopics.count, 1)
        table.prepareRoundtable(topic.id)
        try await waitFor { !table.roundtableRunning }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(table.statusMessage?.contains(missing.fileName) == true)
        XCTAssertEqual(try store.load().roundtableTopics.first?.calls, 0)

        try store.storeAttachment(Data("REPAIRED-NOTES".utf8), id: missing.id)
        table.prepareRoundtable(topic.id)
        try await waitFor { !table.roundtableRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(runner.requests.allSatisfy { $0.prompt.contains("REPAIRED-NOTES") })
    }

    @MainActor
    func testTextRemainderRejectsMissingFileButSendsExactFitAndSmallFiles() async throws {
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(runner: runner)
        let first = store.root.appendingPathComponent("first.txt")
        let second = store.root.appendingPathComponent("last.txt")
        let table = model.roundtable
        func submit(_ remaining: Int, _ count: Int) throws -> Bool {
            try String(repeating: "甲", count: 20_000 - remaining).write(to: first, atomically: true, encoding: .utf8)
            try (String(repeating: "乙", count: count - 4) + "TAIL").write(to: second, atomically: true, encoding: .utf8)
            let files = table.pickMaterial([first, second]).files
            XCTAssertEqual(files.count, 2)
            return table.openRoundtable(title: "Budget", kind: .candidates, material: "Check", attachments: [],
                members: [.claude, .codex], lead: .claude, peerReview: false, pickedFiles: files)
        }
        for (remaining, count) in [(200, 201), (0, 4)] {
            XCTAssertFalse(try submit(remaining, count))
            try await waitFor { !table.roundtableRunning }
            XCTAssertTrue(table.statusMessage?.contains("last.txt") == true)
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertTrue(try store.load().roundtableTopics.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("attachments").path))
        }
        for (remaining, count) in [(200, 200), (150, 50)] {
            XCTAssertTrue(try submit(remaining, count))
            try await waitFor { !table.roundtableRunning }
        }
        XCTAssertEqual(runner.requests.count, 4)
        XCTAssertTrue(runner.requests.allSatisfy { $0.prompt.contains("last.txt") && $0.prompt.contains("TAIL") })
    }

    @MainActor
    func testCombinedMaterialCannotSilentlyTruncateTheFinalPrompt() async throws {
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(runner: runner)
        let file = store.root.appendingPathComponent("long.txt")
        try (String(repeating: "乙", count: 16_000) + "END-OF-FILE").write(to: file, atomically: true, encoding: .utf8)
        let table = model.roundtable
        let files = table.pickMaterial([file]).files
        func submit(_ count: Int) -> Bool {
            table.openRoundtable(title: "Material", kind: .proposals, material: String(repeating: "甲", count: count),
                attachments: [], members: [.claude, .codex], lead: .claude, peerReview: false, pickedFiles: files)
        }
        XCTAssertFalse(submit(20_000))
        try await waitFor { !table.roundtableRunning }
        XCTAssertEqual(runner.requests.filter { !$0.prompt.contains("END-OF-FILE") }.map { $0.prompt.count }, [])
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(try store.load().roundtableTopics.isEmpty)
        XCTAssertTrue(table.statusMessage?.contains("30,000") == true)
        XCTAssertTrue(submit(2_000))
        try await waitFor { !table.roundtableRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(runner.requests.allSatisfy { $0.prompt.contains("END-OF-FILE") && $0.prompt.count <= 30_000 })
    }

    @MainActor
    func testFailureOnSecondBinaryLeavesNoDecryptedFirstFile() async throws {
        let (_, store) = try await makeModel(runner: FakeCLIRunner([:]))
        let bytes = Data("synthetic fixture".utf8)
        let first = try AttachmentPolicy.classify(fileName: "first.png", data: bytes)
        let second = try AttachmentPolicy.classify(fileName: "missing.pdf", data: bytes)
        try store.storeAttachment(bytes, id: first.id)
        let fm = FileManager.default
        XCTAssertThrowsError(try AttachmentPreparation.prepare([first, second], from: store))
        let directories = try fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)
        let leftovers = directories.filter {
            $0.lastPathComponent.hasPrefix("airoom-attachments-") &&
                fm.fileExists(atPath: $0.appendingPathComponent(first.id.uuidString + ".png").path)
        }
        defer { for url in leftovers { try? fm.removeItem(at: url) } }
        XCTAssertTrue(leftovers.isEmpty)
        XCTAssertEqual(try store.loadAttachment(id: first.id), bytes)
    }

    @MainActor
    func testOneLongPersonaBlocksTheWholeGroupAndExactLimitKeepsLastMarker() async throws {
        var saved = SavedState()
        let i = try XCTUnwrap(saved.members.firstIndex { $0.agent == .claude })
        let j = try XCTUnwrap(saved.members.firstIndex { $0.agent == .codex })
        saved.members[i].persona = ""
        saved.members[j].persona = String(repeating: "乙", count: 1_200)
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(state: saved, runner: runner)
        let table = model.roundtable
        let file = store.root.appendingPathComponent("edge.txt")
        let body = String(repeating: "甲", count: 18_000) + "FINAL-MARKER"
        try body.write(to: file, atomically: true, encoding: .utf8)
        let files = table.pickMaterial([file]).files
        let attachment = try XCTUnwrap(files.first?.attachment)
        let inline = AttachmentPolicy.inline([(attachment, Data(body.utf8))])
        let members = model.archiveStore.archive.members
        let team: [MemberID] = [.claude, .codex]
        var topic = RoundtableTopic(title: "Edge", kind: .review, material: "", members: team, lead: .claude)
        topic.material = "\n\n" + inline
        let overhead = members.filter { team.contains($0.agent) }.map {
            RoundtableFlow.preparePrompt(topic, member: $0, ownerName: model.archiveStore.archive.settings.ownerName, team: members).count
        }
        XCTAssertEqual(Set(overhead).count, 2)
        let limit = 30_000 - (try XCTUnwrap(overhead.max()))
        func submit(_ size: Int) -> Bool {
            table.openRoundtable(title: "Edge", kind: .review, material: String(repeating: "字", count: size), attachments: [],
                                 members: team, lead: .claude, peerReview: true, pickedFiles: files)
        }
        XCTAssertTrue((1..<20_000).contains(limit))
        XCTAssertFalse(submit(limit + 1))
        XCTAssertTrue(table.topics.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(submit(limit))
        try await waitFor { !table.roundtableRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertEqual(runner.requests.map(\.prompt.count).max(), 30_000)
        XCTAssertTrue(runner.requests.allSatisfy { $0.prompt.contains("FINAL-MARKER") && $0.prompt.contains("=== 附件結束 ===") })
    }

    @MainActor
    func testFolderNoticeIsCountedBeforeStartingAnyMember() async throws {
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(runner: runner)
        let folder = store.root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // File names cause a long notice without requiring sensitive test content.
        for i in 0..<40 {
            let name = ".env." + String(repeating: "w", count: 210) + String(i)
            try Data("fixture".utf8).write(to: folder.appendingPathComponent(name))
        }
        let file = store.root.appendingPathComponent("context.txt")
        try String(repeating: "文", count: 10_000).write(to: file, atomically: true, encoding: .utf8)
        let table = model.roundtable
        XCTAssertTrue(table.openRoundtable(title: "Folder", kind: .review, material: String(repeating: "字", count: 13_000),
            attachments: [], folder: folder.path, members: [.claude, .codex], lead: .claude, peerReview: false,
            pickedFiles: table.pickMaterial([file]).files))
        try await waitFor { !table.roundtableRunning }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(table.topics.first?.calls, 0)
        XCTAssertTrue(table.statusMessage?.contains("30,000") == true)
        // Retrying the same saved topic recalculates the notice instead of reusing the failure.
        let id = try XCTUnwrap(table.topics.first?.id)
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).dropFirst() {
            try FileManager.default.removeItem(at: url)
        }
        table.prepareRoundtable(id)
        try await waitFor { !table.roundtableRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(runner.requests.allSatisfy {
            $0.prompt.contains("=== 附件結束 ===") && $0.prompt.components(separatedBy: ".env.").count == 2
        })
    }

    @MainActor
    func testPeerReviewReadsBackTheTextAttachmentAndNamesIt() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "REVIEW-FROM-CLAUDE"))),
            .codex: .init(result: .success(CLIRunResult(text: "REVIEW-FROM-CODEX"))),
        ])
        let (model, persistence) = try await makeModel(runner: runner)
        let table = model.roundtable
        let file = persistence.root.appendingPathComponent("notes.txt")
        try Data("FIXTURE_ATTACHMENT_TEXT".utf8).write(to: file)
        let picked = table.pickMaterial([file]).files
        XCTAssertEqual(picked.count, 1)
        XCTAssertTrue(table.openRoundtable(title: "Fixture review", kind: .review, material: "Read the notes.",
                                           attachments: [], members: [.claude, .codex], lead: .codex,
                                           peerReview: true, pickedFiles: picked))
        try await waitFor { !table.roundtableRunning }
        let id = try XCTUnwrap(table.topics.first?.id)
        table.revealRoundtable(id)
        try await waitFor { !table.roundtableRunning && !table.roomRunning }
        let reviews = runner.requests.filter { $0.prompt.contains("=== 其他成員的版本 ===") }
        XCTAssertEqual(reviews.count, 2)
        for request in reviews {
            XCTAssertTrue(request.prompt.contains("FIXTURE_ATTACHMENT_TEXT"))
            XCTAssertTrue(request.prompt.contains("「notes.txt」"))
            XCTAssertTrue(request.prompt.contains("無法核實（附件未提供）"))
        }
        let compiler = try XCTUnwrap(runner.requests.first { $0.prompt.contains("去重的問題清單") })
        XCTAssertTrue(compiler.prompt.contains("「notes.txt」"))
    }

    @MainActor
    func testFolderNoticeIsReservedForEveryPeerReview() async throws {
        let agents: [MemberID] = [.claude, .codex] + (0..<3).map { MemberID(rawValue: "fixture-\($0)") }
        let cards = MemberCard.defaults + agents.filter { !$0.isBuiltIn }
            .map { MemberCard(agent: $0, executor: .claude) }
        let runner = FakeCLIRunner(Dictionary(uniqueKeysWithValues: agents.map { agent in
            (agent, FakeCLIRunner.Stub(result: .success(
                CLIRunResult(text: String(repeating: "R", count: 4_900) + "TAIL-\(agent.rawValue)"))))
        }))
        let (model, store) = try await makeModel(state: SavedState(members: cards), runner: runner)
        let folder = store.root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<40 {
            let name = ".env." + String(repeating: "w", count: 210) + String(index)
            try Data("fixture".utf8).write(to: folder.appendingPathComponent(name))
        }
        let file = store.root.appendingPathComponent("notes.txt")
        try String(repeating: "N", count: 6_000).write(to: file, atomically: true, encoding: .utf8)
        let table = model.roundtable
        let picked = table.pickMaterial([file]).files
        XCTAssertTrue(table.openRoundtable(title: "Folder", kind: .review, material: "短材料",
                                           attachments: [], folder: folder.path, members: agents,
                                           lead: agents[0], peerReview: true, pickedFiles: picked))
        try await waitFor { !table.roundtableRunning }
        let id = try XCTUnwrap(table.topics.first?.id)
        table.revealRoundtable(id)
        try await waitFor { !table.roundtableRunning && !table.roomRunning }
        let reviews = runner.requests.filter { $0.prompt.contains("=== 其他成員的版本 ===") }
        XCTAssertEqual(reviews.count, agents.count)
        let lastExclusion = ".env." + String(repeating: "w", count: 210) + "39"
        for request in reviews {
            XCTAssertLessThanOrEqual(request.prompt.count, 30_000)
            XCTAssertTrue(request.prompt.contains(lastExclusion), "the whole exclusion list is kept")
            XCTAssertEqual(request.prompt.components(separatedBy: "下列檔案存在於原資料夾").count - 1, 1)
            XCTAssertTrue(request.prompt.contains("=== 附件：notes.txt"))
            for agent in agents where agent != request.agent {
                XCTAssertTrue(request.prompt.contains("【\(agent.rawValue) 的版本】"))
            }
            XCTAssertTrue(request.prompt.contains(String(repeating: "R", count: 100)))
        }
    }

    @MainActor
    func testPeerReviewOverflowStaysReviewingUntilTheOwnerSkips() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "FIXTURE-REPLY"))),
            .codex: .init(result: .success(CLIRunResult(text: "FIXTURE-REPLY"))),
        ])
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("airoom-overflow-\(UUID())", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        var nested = folder
        for component in [String(repeating: "a", count: 200), String(repeating: "b", count: 200),
                          String(repeating: "c", count: 200)] {
            nested.appendPathComponent(component, isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        }
        for index in 0..<40 {
            let name = ".env." + String(repeating: "w", count: 210) + String(index)
            try Data("fixture".utf8).write(to: nested.appendingPathComponent(name))
        }
        var topic = RoundtableTopic(title: "Overflow", kind: .review, material: "",
                                    folder: folder.path, members: [.claude, .codex], lead: .claude)
        topic.submissions = [RoundtableSubmission(agent: .claude, text: "CLAUDE-DRAFT"),
                             RoundtableSubmission(agent: .codex, text: "CODEX-DRAFT")]
        topic.status = .prepared
        let (model, _) = try await makeModel(state: SavedState(roundtableTopics: [topic]), runner: runner)
        let table = model.roundtable
        let id = try XCTUnwrap(table.topics.first?.id)
        table.revealRoundtable(id)
        try await waitFor { !table.roundtableRunning }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(table.topics.first?.status, .reviewing)
        XCTAssertNil(table.topics.first?.roomID)
        XCTAssertTrue(table.topics.first?.findings.isEmpty == true)
        XCTAssertTrue(table.statusMessage?.contains("30,000") == true)

        table.revealRoundtable(id, skipPendingReviews: true)
        try await waitFor { !table.roundtableRunning && !table.roomRunning }
        XCTAssertEqual(table.topics.first?.status, .discussing)
        XCTAssertNotNil(table.topics.first?.roomID)
        XCTAssertFalse(runner.requests.isEmpty)
    }
    private struct FixtureFailure: LocalizedError {
        var errorDescription: String? { "Synthetic unavailable response" }
    }

    @MainActor
    func testMissingDeliberationNeverWritesMinutesInTheSelectedLounge() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "wrong room")))])
        let active = TeamRoom(title: "Other room", participants: [.claude, .codex])
        var state = SavedState(rooms: [active])
        var topic = RoundtableTopic(title: "Missing room", kind: .review, material: "Review",
                                    members: [.claude, .codex], lead: .claude)
        topic.roomID = UUID()
        topic.status = .discussing
        state.roundtableTopics = [topic]
        let (model, store) = try await makeModel(state: state, runner: runner)
        XCTAssertEqual(model.lounge.activeRoom?.id, active.id)
        XCTAssertEqual(model.roundtable.topics.first?.roomID, topic.roomID)
        XCTAssertNil(model.roundtable.room(for: topic))
        let file = store.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: file)

        model.roundtable.concludeRoundtable(topic.id, by: .claude)
        try await waitFor { !model.roundtable.roomRunning }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(model.lounge.roomEntries().isEmpty)
        XCTAssertTrue(try XCTUnwrap(store.load().rooms.first { $0.id == active.id }).entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    @MainActor
    func testMissingRoomDoesNotResumeOrDecideForTheActiveMeeting() async throws {
        let runner = FakeCLIRunner([:])
        var meeting = LoungeState(style: .meeting)
        meeting.phase = .paused
        let active = TeamRoom(title: "Active", lounge: meeting)
        let other = TeamRoom(title: "Other", lounge: meeting)
        let (fixture, store) = try await makeFixture(state: SavedState(rooms: [active, other]), runner: runner)
        let model = fixture.model
        let lounge = model.lounge
        let missing = UUID()
        XCTAssertEqual(lounge.activeRoom?.id, active.id)
        XCTAssertEqual(lounge.activeRoom?.lounge.phase, .paused)
        lounge.continueLounge(in: missing)
        XCTAssertEqual(lounge.activeRoom?.lounge.phase, .paused)
        XCTAssertEqual(try store.load().rooms.first?.lounge.phase, .paused)
        lounge.continueLounge(in: other.id)
        XCTAssertEqual(lounge.activeRoom?.lounge.phase, .paused)
        XCTAssertEqual(try store.load().rooms.last?.lounge.phase, .waitingUser)
        lounge.continueLounge()
        XCTAssertEqual(lounge.activeRoom?.lounge.phase, .waitingUser)

        fixture.state.archive.rooms[0].lounge.phase = .awaitingHost
        fixture.state.archive.rooms[1].lounge.phase = .awaitingHost
        lounge.pickHand(nil, in: missing)
        XCTAssertEqual(lounge.activeRoom?.lounge.phase, .awaitingHost)
        lounge.pickHand(nil, in: other.id)
        XCTAssertEqual(lounge.activeRoom?.lounge.phase, .awaitingHost)
        XCTAssertEqual(try store.load().rooms.last?.lounge.phase, .waitingUser)
        lounge.pickHand(nil)
        XCTAssertEqual(lounge.activeRoom?.lounge.phase, .waitingUser)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    @MainActor
    func testMinutesHonorAnExplicitRoomAndDefaultOnlyWhenOmitted() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "minutes")))])
        let active = TeamRoom(title: "Active", participants: [.claude])
        let other = TeamRoom(title: "Other", participants: [.claude])
        let (model, store) = try await makeModel(state: SavedState(rooms: [active, other]), runner: runner)
        let lounge = model.lounge
        XCTAssertEqual(lounge.activeRoom?.id, active.id)
        lounge.writeMinutes(by: .claude, in: other.id)
        try await waitFor { !lounge.roomRunning }
        XCTAssertTrue(lounge.roomEntries().isEmpty)
        XCTAssertEqual(try store.load().rooms.last?.entries.filter(\.isMinutes).count, 1)
        lounge.writeMinutes(by: .claude)
        try await waitFor { !lounge.roomRunning }
        XCTAssertEqual(try store.load().rooms.map { $0.entries.filter(\.isMinutes).count }, [1, 1])
        XCTAssertEqual(runner.requests.count, 2)
    }


    @MainActor
    private func makeModel(state: SavedState = SavedState(), runner: FakeCLIRunner)
        async throws -> (WorkbenchModel, LocalStateStore) {
        let (fixture, store) = try await makeFixture(state: state, runner: runner)
        return (fixture.model, store)
    }

    @MainActor
    private func makeFixture(state: SavedState = SavedState(), runner: FakeCLIRunner)
        async throws -> (WorkbenchFixture, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-roundtable-\(UUID())", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let persistence = try LocalStateStore(root: root, protector: TestStateProtector())
        try persistence.save(state)
        let fixture = WorkbenchFixture(store: persistence, runner: runner)
        let model = fixture.model
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (fixture, persistence)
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
