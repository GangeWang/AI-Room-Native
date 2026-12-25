import Foundation
import XCTest
@testable import AIROOMCore

/// A single malformed project must never make its neighbours disappear on the next save.
@MainActor
final class ProjectFlowProtectionTests: ProjectFlowBenchCase {
    private typealias Object = [String: Any]

    private func document() throws -> Object {
        var one = ProjectFlow(title: "First", folder: root.path, members: [.claude, .codex])
        one.lead = .claude
        one.roomID = UUID()
        one.step = .plan
        one.plan = try ProjectFlowEngine.parsePlan(plan, members: one.members)
        one.plan?.tasks[0].reviewer = .claude
        one.plan?.tasks[0].error = "Earlier message"
        one.plan?.tasks[0].addSupplement("Keep me")
        let two = ProjectFlow(title: "Healthy", folder: root.path, members: one.members)
        let data = try JSONEncoder().encode(SavedState(projectFlows: [one, two]))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
    }

    private func changed(_ field: String, to value: Any?, in document: Object) throws -> Data {
        var result = document
        var projects = try XCTUnwrap(document["projectFlows"] as? [Object])
        if field == "reviewer" || field == "error" {
            var plan = try XCTUnwrap(projects[0]["plan"] as? Object)
            var tasks = try XCTUnwrap(plan["tasks"] as? [Object])
            tasks[0][field] = value
            plan["tasks"] = tasks
            projects[0]["plan"] = plan
        } else {
            projects[0][field] = value
        }
        result["projectFlows"] = projects
        return try JSONSerialization.data(withJSONObject: result)
    }

    private func fixture(_ data: Data, legacy: Bool) throws -> (LocalStateStore, URL) {
        let protector = BackupTestProtector()
        let store = try LocalStateStore(root: root.appendingPathComponent(UUID().uuidString), protector: protector)
        let file = store.root.appendingPathComponent(legacy ? "state.json" : "state.aesgcm")
        let files = SealedFiles(protector: protector, publish: { _, _ in XCTFail("Unexpected publication") },
                                setPermissions: { _ in })
        try (legacy ? data : files.seal(data)).write(to: file)
        return (store, file)
    }

    func testBadTaskMetadataDoesNotEraseAnyProject() throws {
        let doc = try document()
        for field in ["reviewer", "error"] {
            let data = try changed(field, to: 27.5, in: doc)
            for legacy in [false, true] {
                let (store, _) = try fixture(data, legacy: legacy)
                let loaded = try store.load()
                let task = try XCTUnwrap(loaded.projectFlows.first?.plan?.tasks.first)
                XCTAssertEqual(task.reviewer, field == "reviewer" ? nil : .claude)
                XCTAssertEqual(task.error, field == "error" ? nil : "Earlier message")
                XCTAssertEqual(task.supplements, ["Keep me"])
                try store.save(loaded)
                let reopened = try store.load()
                XCTAssertEqual(reopened.projectFlows.map(\.title), ["First", "Healthy"])
                XCTAssertEqual(reopened.projectFlows, loaded.projectFlows)
            }
        }
    }

    func testMissingAndNullOptionalFieldsRemainReadable() throws {
        let doc = try document()
        for field in ["lead", "roomID", "plan", "reviewer", "error"] {
            for value: Any? in [nil, NSNull()] {
                let data = try changed(field, to: value, in: doc)
                let loaded = try JSONDecoder().decode(SavedState.self, from: data)
                XCTAssertEqual(loaded.projectFlows.map(\.title), ["First", "Healthy"])
            }
        }
        let old = try JSONDecoder().decode(SavedState.self, from: Data("{}".utf8))
        XCTAssertTrue(old.projectFlows.isEmpty)
    }

    func testMalformedPlanOrLinkProtectsBothArchiveFormats() throws {
        let doc = try document()
        for field in ["lead", "roomID", "plan"] {
            let data = try changed(field, to: 27.5, in: doc)
            for legacy in [false, true] {
                let (store, file) = try fixture(data, legacy: legacy)
                let before = try Data(contentsOf: file)
                XCTAssertThrowsError(try store.load(), field) { XCTAssertTrue($0 is DecodingError) }
                XCTAssertEqual(try Data(contentsOf: file), before)
                if legacy {
                    XCTAssertFalse(exists(store.root.appendingPathComponent("state.aesgcm")))
                }
            }
        }
    }

    func testHostCannotSaveNewWorkOverUnreadableProjects() async throws {
        let doc = try document(), source = try makeSource()
        for damaged in [false, true] {
            let data = damaged ? try changed("plan", to: "invalid", in: doc) : try JSONSerialization.data(withJSONObject: doc)
            let (store, file) = try fixture(data, legacy: false)
            let before = try Data(contentsOf: file)
            var services = WorkstationServices(quotaReader: CountingQuotaReader(), stage: { SilentStage() },
                                               broadcast: RecordingBroadcast(), home: root, environment: [:])
            services.accountProbe = { _, _ in .notLoggedIn }
            let host = WorkstationHost(store: store, runner: FakeCLIRunner([:]), services: services, startsBackgroundWork: false,
                                       outlets: WorkstationOutlets(report: { _ in }, notify: { _ in }))
            try await waitUntil { host.isLoaded }
            let created = host.projectFlow.create(title: "Third", folder: source.path, members: [.claude, .codex], reviewLevel: .standard)
            if damaged {
                XCTAssertNotNil(host.initialLoadError)
                XCTAssertNil(created)
                XCTAssertEqual(try Data(contentsOf: file), before)
            } else {
                XCTAssertNil(host.initialLoadError)
                XCTAssertNotNil(created)
                XCTAssertEqual(try store.load().projectFlows.map(\.title), ["Third", "First", "Healthy"])
            }
        }
    }

    /// The first request to fix the review already fits after abridging open findings.
    /// After the owner rules, the reviewer sees the same findings through the rulings instead.
    func testLongRulingsReachReviewWithoutChangingTheArchive() async throws {
        let content = String(repeating: "意見", count: 600)
        let items = (1...30).map { #"{"severity":"should-fix","location":"test.txt","request":"F\#($0) \#(content)"}"# }
        let objections = (1...30).map { #"{"finding":"f\#($0)","reason":"Not requested."}"# }
        let reviews = Counter(), edits = Counter()
        let bench = try await reviewed { request in
            if request.access == .readFiles {
                return reviews.next() == 1 ? #"{"verdict":"changes","summary":"Long","findings":[\#(items.joined(separator: ","))]}"# : Self.passed
            }
            if edits.next() == 2 {
                return "Disputed.\nAIROOM_DISPUTES: {\"disputes\":[" + objections.joined(separator: ",") + "]}"
            }
            return "Updated."
        }
        try await waitUntil { !running }
        let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
        XCTAssertEqual(task.disputes.count, 30)
        let extra = "OWNER-" + String(repeating: "字", count: 1_900) + "-END"
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: extra))
        let start = bench.runner.requests.count
        let votes = Dictionary(uniqueKeysWithValues: task.disputes.map { ($0.findingID, FlowVerdict.author) })
        bench.flows.ruleDisputes(bench.id, taskID: task.id, verdicts: votes)
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.step, .acceptance)
        let review = try XCTUnwrap(bench.runner.requests.dropFirst(start).first { $0.access == .readFiles && $0.prompt.contains("請複核") })
        XCTAssertLessThanOrEqual(review.prompt.count, CLIRunOptions.promptLimit)
        XCTAssertTrue(review.prompt.contains(extra) && review.prompt.contains("才判 changes"))
        for n in 1...30 { XCTAssertTrue(review.prompt.contains("F\(n) ")) }
        let disk = try XCTUnwrap(bench.state.persistence)
        try disk.save(bench.state.archive)
        let restored = try XCTUnwrap(disk.load().projectFlows.first?.plan?.tasks.first)
        XCTAssertEqual(restored.rulings.map(\.finding), task.openFindings)
        XCTAssertEqual(restored.supplements, [extra])
        try await acceptAll(bench)
    }

    /// Exercise the adjacent temporary name at and beyond the traditional Windows boundary.
    func testMergeKeepsChangesWhenTheTemporaryNameNeedsALongPath() throws {
        let source = try makeSource()
        for length in [259, 260, 262] {
            let workspace = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: UUID())
            let round = UUID(), task = UUID()
            let folder = try workspace.roundFolder(round, original: source.path)
            let work = try workspace.taskFolder(task, round: round)
            let units = length - folder.appendingPathComponent(".airoom-\(UUID())").path.utf16.count - 1
            let path = String(repeating: "d", count: max(1, units)) + "/x.txt"
            try write("edited", to: work.appendingPathComponent(path))
            try workspace.mergeTask(task, round: round)
            XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8), "edited")
            XCTAssertEqual(try workspace.merged(task, round: round), 0)
            XCTAssertFalse(exists(source.appendingPathComponent(path)))
        }
    }
}
