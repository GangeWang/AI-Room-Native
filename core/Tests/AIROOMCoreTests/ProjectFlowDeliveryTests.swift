import Foundation
import XCTest

@testable import AIROOMCore

/// Check the requests that actually leave the coordinator, the saved copy and the final project file.
@MainActor
final class ProjectFlowDeliveryTests: ProjectFlowBenchCase {
    private func requirement(_ index: Int, length: Int = 2_000) -> String {
        let first = "<start-\(index)>"
        let last = "<end-\(index)>"
        return first + String(repeating: "字", count: length - first.count - last.count) + last
    }

    private func heldWrite() async throws -> (Bench, AsyncStream<Void>.Continuation) {
        let bench = try await atAcceptance(edit: appending(Counter()))
        let gate = hold(bench.runner) { $0.access == .stagedWrite }
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "REVISE"))
        try await waitUntil { self.writes(bench, "REVISE") == 1 }
        return (bench, gate)
    }

    /// Even with the note about withheld files, no requirement may end in the middle of a prompt.
    private func sendMany(to member: MemberID) async throws {
        let (bench, gate) = try await heldWrite()
        defer { gate.finish() }
        try Data("fixture".utf8).write(to: bench.source.appendingPathComponent(".env"))
        if member == .claude {
            XCTAssertTrue(bench.flows.addTask(bench.id, member: member, goal: "WAITING"))
        }
        let requirements = (0..<16).map { requirement($0) }
        for text in requirements {
            XCTAssertTrue(bench.flows.supplementTask(bench.id, member: member, text: text))
        }
        let start = bench.runner.requests.count
        gate.finish()
        try await waitUntil { !running }
        let calls = bench.runner.requests.dropFirst(start).filter { $0.access == .stagedWrite }
        XCTAssertGreaterThan(calls.count, 1)
        XCTAssertTrue(
            calls.allSatisfy { $0.agent == member && $0.prompt.count <= CLIRunOptions.promptLimit && $0.prompt.contains(".env") })
        XCTAssertEqual(Set(calls.map(\.settings.workspacePath)).count, 1)
        for text in requirements {
            XCTAssertEqual(calls.filter { $0.prompt.contains(text) }.count, 1)
        }
        XCTAssertEqual(bench.flow.plan?.tasks.last?.supplementsSent, requirements.count)
        try await acceptAll(bench)
    }

    func testSupplementBatchesDuringAWrite() async throws { try await sendMany(to: .codex) }
    func testSupplementBatchesBeforeDispatch() async throws { try await sendMany(to: .claude) }

    /// Only the successful prefix is saved. A retry uses the same copy and sends the failed tail.
    func testSecondBatchFailsThenResumes() async throws {
        let (bench, gate) = try await heldWrite()
        defer { gate.finish() }
        let requirements = (0..<16).map { requirement($0) }
        let normal = bench.runner.script
        let last = try XCTUnwrap(requirements.last)
        let fails = Counter()
        bench.runner.script = { request in
            if request.access == .stagedWrite, request.prompt.contains(last), fails.next() == 1 {
                throw CocoaError(.fileReadUnknown)
            }
            return try await normal(request)
        }
        for text in requirements {
            XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: text))
        }
        gate.finish()
        try await waitUntil { !running }
        let saved = try XCTUnwrap(bench.flow.plan?.tasks.last)
        XCTAssertEqual(saved.failedAt, .fixing)
        let sent = try XCTUnwrap(saved.supplementsSent)
        XCTAssertTrue((1..<requirements.count).contains(sent))
        XCTAssertEqual(saved.unsentSupplements, Array(requirements.dropFirst(sent)))
        let disk = try XCTUnwrap(bench.state.persistence)
        try disk.save(bench.state.archive)
        bench.state.archive = try disk.load()
        let fresh = coordinator(bench.state, bench.runner)
        fresh.resume(bench.id)
        try await waitUntil { !running }
        XCTAssertEqual(writes(bench, requirements[0]), 1)
        XCTAssertEqual(writes(bench, last), 2)
        XCTAssertEqual(bench.flow.plan?.tasks.last?.unsentSupplements, [])
        try await acceptAll(bench, fresh)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2|3|4")
    }

    /// A second review can veto the first batch's pass. Retry reviews the whole copy without rerunning the author.
    func testAllBatchesMustBeReviewedBeforeMerge() async throws { try await reviewBatches(atLimit: false) }

    func testReturnLimitStillChecksTheLastBatch() async throws { try await reviewBatches(atLimit: true) }

    private func reviewBatches(atLimit: Bool) async throws {
        let source = try makeSource()
        let runner = ScriptedRunner()
        let reads = Counter()
        let refusals = Counter()
        let requirements = (0..<16).map { requirement($0) }
        let state = try FailingState(root: root.appendingPathComponent("state"))
        runner.script = { [plan] request in
            if request.access == .stagedWrite { return "Updated" }
            if request.prompt.contains("請複核") {
                if atLimit {
                    let change = request.prompt.contains(requirements[15]) ? "Last" : "First"
                    return #"{"verdict":"changes","summary":"Edit","findings":[{"severity":"blocking","request":"\#(change)"},{"severity":"blocking","request":"Both"}]}"#
                }
                if request.prompt.contains(requirements[15]), refusals.next() == 1 { return "undecided" }
                return #"{"verdict":"pass","summary":"Fine"}"#
            }
            return reads.next() == 1 ? plan : "REPORT"
        }
        let flows = coordinator(state, runner)
        let id = try XCTUnwrap(
            flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex], reviewLevel: .deep))
        let bench = Bench(id: id, state: state, runner: runner, flows: flows, source: source)
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        for text in requirements { XCTAssertTrue(flows.supplementTask(id, member: .codex, text: text)) }
        flows.confirmPlan(id, reviewLevel: .deep)
        try await waitUntil { !running }
        if atLimit {
            let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
            XCTAssertEqual(task.returns, ProjectFlowEngine.maxReturns)
            XCTAssertEqual(task.openFindings.map(\.request), ["First", "Both", "Last"])
            XCTAssertEqual(task.openFindings.map(\.id), ["f1", "f2", "f3"])
            try await acceptAll(bench)
            return
        }
        XCTAssertEqual(bench.flow.plan?.tasks.first?.failedAt, .reviewing)
        XCTAssertEqual(bench.flow.step, .executing)
        let count = runner.requests.filter { $0.access == .stagedWrite }.count
        flows.resume(id)
        try await waitUntil { !running }
        let reviews = runner.requests.filter { $0.access == .readFiles && $0.prompt.contains("請複核") }
        for text in requirements { XCTAssertEqual(reviews.filter { $0.prompt.contains(text) }.count, 2) }
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, count)
        try await acceptAll(bench)
    }

    func testAnOversizedSingleRequirementIsNotAcknowledged() throws {
        var task = FlowTask(key: "t", roundKey: "r", title: "T", member: .codex, goal: "G")
        task.addSupplement(requirement(0))
        XCTAssertThrowsError(try FlowPromptBatch.next(task, from: 0, limit: 1_999) { task, _ in task.supplements.joined() })
        let exact = try FlowPromptBatch.next(task, from: 0, limit: 2_000) { task, _ in task.supplements.joined() }
        XCTAssertEqual(exact.text, requirement(0))
        XCTAssertEqual(exact.end, 1)
    }

    func testFollowUpKeepsTheTextAndSurvivesAnotherInterruptedSave() async throws {
        let bench = try await atAcceptance(edit: appending(Counter()))
        let saved = try XCTUnwrap(bench.state.saves.last { $0.projectFlows.first?.plan?.tasks.first?.status == .running })
        bench.state.archive = saved
        let texts = (0..<3).map { requirement($0) }
        for text in texts { XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: text)) }
        let store = try XCTUnwrap(bench.state.persistence)
        try store.save(bench.state.archive)
        for _ in 0..<2 {
            bench.state.archive = try store.load()
            coordinator(bench.state, bench.runner).resume(bench.id)
            try await waitUntil { !running }
            XCTAssertEqual(bench.flow.step, .acceptance)
        }
        for text in texts { XCTAssertEqual(writes(bench, text), 1) }
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
    }

    func testMergedPrefixUsesIdentityAndKeepsTheDependency() throws {
        var task = FlowTask(key: "first", roundKey: "r", title: "First", member: .codex, goal: "G")
        task.addSupplement("repeat")
        var stale = task
        task.addSupplement("repeat")
        stale.addSupplement("repeat")
        let data = try FlowMergeReceipt(task: task).encoded()
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("repeat"))
        let receipt = try XCTUnwrap(FlowMergeReceipt(data: data))
        XCTAssertEqual(receipt.covered(in: task), 2)
        XCTAssertEqual(receipt.covered(in: stale), 1)
        let second = FlowTask(
            key: "second", roundKey: "r", title: "Dependent", member: .claude,
            goal: "Later", dependencies: [stale.key], files: ["other.txt"])
        let round = FlowRound(key: "r", title: "Round", goal: "G")
        var plan = FlowPlan(objective: "", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [stale, second])
        receipt.apply(to: &plan, at: 0)
        XCTAssertEqual(plan.tasks.count, 3)
        let follow = try XCTUnwrap(plan.tasks.first { $0.goal == "repeat" })
        XCTAssertTrue(plan.tasks.last?.dependencies.contains(follow.key) == true)
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: round, plan: plan, active: [], maxParallel: 2).map(\.id), [follow.id])
    }

    func testOlderMergeAndSaveCannotConsumeNewInput() throws {
        var older = FlowTask(key: "first", roundKey: "r", title: "First", member: .codex, goal: "G")
        older.supplements = ["before"]
        let receipt = try XCTUnwrap(FlowMergeReceipt(data: Data("2".utf8)))
        older.addSupplement("after")
        XCTAssertEqual(receipt.covered(in: older), 1)
        XCTAssertNil(FlowMergeReceipt(data: Data("-1".utf8)))
        for count in [-1, 3] {
            older.supplementsSent = count
            let restored = try JSONDecoder().decode(FlowTask.self, from: JSONEncoder().encode(older))
            XCTAssertEqual(restored.unsentSupplements, older.supplements)
        }
    }

    /// Fail saves just before or just after the first supplement, let the copy merge,
    /// and then submit a new requirement against the last archive actually on disk.
    private func reopen(failEarly: Bool) async throws {
        let gate = FailingDeliveryProtector()
        let source = try makeSource()
        let store = try LocalStateStore(root: root.appendingPathComponent("gate"), protector: gate)
        func owner(_ saved: SavedState) -> ArchiveState {
            let state = ArchiveState(persistence: store, runner: FakeCLIRunner([:]))
            state.acceptLoadedState(saved)
            return state
        }
        let first = owner(SavedState())
        let runner = ScriptedRunner()
        let plans = Counter()
        runner.script = { [plan] req in
            if req.access == .stagedWrite {
                let path = URL(fileURLWithPath: req.settings.workspacePath).appendingPathComponent("sample.txt")
                let token = req.prompt.contains("NEW440") ? "|NEW" : req.prompt.contains("OLD440") ? "|OLD" : "|BASE"
                let previous = try String(contentsOf: path, encoding: .utf8)
                try Data((previous + token).utf8).write(to: path)
                return "UPDATED"
            }
            return plans.next() == 1 ? plan : "REPORT"
        }
        let gateWrite = hold(runner) { $0.access == .stagedWrite }
        defer { gateWrite.finish() }
        let old = coordinator(first, runner)
        let id = try XCTUnwrap(
            old.create(title: "Fixture project", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))
        old.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        old.confirmPlan(id, reviewLevel: .standard)
        try await waitUntil { runner.requests.last?.access == .stagedWrite }
        gate.block = failEarly
        XCTAssertTrue(old.supplementTask(id, member: .codex, text: "OLD440"))
        gate.block = true
        gateWrite.finish()
        try await waitUntil { !running }
        XCTAssertTrue(first.lastSaveFailed)
        XCTAssertEqual(first.archive.projectFlows[0].step, .acceptance)
        let disk = try store.load()
        let t = try XCTUnwrap(disk.projectFlows[0].plan?.tasks.first)
        XCTAssertEqual(t.status, .running)
        XCTAssertEqual(t.supplements.count, failEarly ? 0 : 1)
        let round = try XCTUnwrap(disk.projectFlows[0].activeRound)
        let ws = try ProjectWorkspace(root: store.root, flowID: id)
        XCTAssertEqual(try ws.merged(t.id, round: round.id), 1)
        gate.block = false
        let next = owner(disk)
        let restarted = coordinator(next, runner)
        XCTAssertTrue(restarted.supplementTask(id, member: .codex, text: "NEW440"))
        XCTAssertFalse(next.lastSaveFailed)
        XCTAssertEqual(try store.load().projectFlows[0].plan?.tasks.first?.supplements.last, "NEW440")
        restarted.resume(id)
        try await waitUntil { !running }
        XCTAssertEqual(next.archive.projectFlows[0].step, .acceptance)
        restarted.acceptRound(id)
        try await waitUntil { !running }
        let output = try String(contentsOf: source.appendingPathComponent("sample.txt"), encoding: .utf8)
        let sent = runner.requests.filter { $0.access == .stagedWrite && $0.prompt.contains("NEW440") }.count
        XCTAssertEqual(sent, 1, "Newly saved requirement vanished when an older one had the same index")
        XCTAssertEqual(output, "Original fixture|BASE|OLD|NEW")
    }
    func testNewSupplementAfterASaveFailureIsDelivered() async throws { try await reopen(failEarly: true) }
    func testAStoredSupplementIsNotAppliedTwice() async throws { try await reopen(failEarly: false) }
    func testStopAllCancelsQueuedWorkUntilExplicitResume() async throws {
        let bench = try await atAcceptance()
        let store = try XCTUnwrap(bench.state.persistence)
        try store.save(bench.state.archive)
        let runner = FakeCLIRunner([
            .codex: .init(result: .failure(CancellationError()), waitsForRelease: true),
            .claude: .init(result: .success(CLIRunResult(text: "REPORT440"))),
        ])
        defer { runner.requests.forEach { runner.release($0.id) } }
        var svc = WorkstationServices(
            quotaReader: CountingQuotaReader(), stage: { SilentStage() }, broadcast: RecordingBroadcast(),
            home: root.appendingPathComponent("home", isDirectory: true), environment: [:])
        svc.accountProbe = { _, _ in .notLoggedIn }
        let host = WorkstationHost(
            store: store, runner: runner, services: svc, startsBackgroundWork: false,
            outlets: WorkstationOutlets(report: { _ in }, notify: { _ in }))
        try await waitUntil { host.isLoaded }
        let flows = host.projectFlow
        let id = bench.id
        flows.ask(id, member: .codex, question: "HOLD") { _ in XCTFail("Question was cancelled") }
        try await waitUntil { runner.requests.count == 1 }
        let question = try XCTUnwrap(runner.requests.first)
        XCTAssertTrue(flows.addTask(id, member: .claude, goal: "HOST-QUEUED"))
        XCTAssertEqual(runner.requests.count, 1)
        host.stopAll()
        try await waitUntil { !flows.isRunning }
        XCTAssertEqual(runner.cancellations, [question.id])
        let flow = try XCTUnwrap(host.archive.projectFlows.first)
        XCTAssertEqual(runner.requests.count, 1, "Stop All must not start a queued task or a new report")
        XCTAssertTrue(flow.canContinue)
        if flow.canContinue {
            flows.resume(id)
            try await waitUntil { !flows.isRunning }
            XCTAssertEqual(runner.requests.filter { $0.prompt.contains("HOST-QUEUED") && $0.access == .stagedWrite }.count, 1)
            XCTAssertEqual(host.archive.projectFlows.first?.step, .acceptance)
        }
    }

    // MARK: Long texts from members

    /// A review with many long findings does not fit in one request. It is cut to fit: stopping would stop for good, as
    /// there is nothing the owner could shorten.
    func testALongReviewCanStillBeFixed() async throws {
        let findings = (1...30).map { #"{"severity":"should-fix","location":"sample.txt","request":"F\#($0) \#(String(repeating: "意見", count: 700))"}"# }
        let reviews = Counter(), edit = appending(Counter())
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") {
                return reviews.next() == 1 ? #"{"verdict":"changes","summary":"Long","findings":[\#(findings.joined(separator: ","))]}"# : Self.passed
            }
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ASKED-FOR " + String(repeating: "求", count: 1_900) + " TO-THE-END"))
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.step, .acceptance, "\(said)")
        let fix = try XCTUnwrap(bench.runner.requests.first { $0.access == .stagedWrite && $0.prompt.contains("F30 ") })
        for n in 1...30 { XCTAssertTrue(fix.prompt.contains("[f\(n)]") && fix.prompt.contains("F\(n) ")) }
        XCTAssertTrue(fix.prompt.contains("First goal") && fix.prompt.contains(ProjectFlowEngine.disputeMarker))
        let asked = bench.runner.requests.map(\.prompt).filter { $0.contains("ASKED-FOR ") }
        XCTAssertFalse(asked.isEmpty)
        XCTAssertTrue(asked.allSatisfy { $0.contains(" TO-THE-END") }, "What the owner asked for is never cut.")
        XCTAssertEqual(bench.flow.plan?.tasks[0].returns, 1)
        try await acceptAll(bench)
    }

    /// The names of hundreds of files must not push out how to answer.
    func testATaskWithHundredsOfFilesCanBeReviewed() async throws {
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") { return request.prompt.contains("才判 changes") ? Self.passed : "Looks good to me." }
            let folder = URL(fileURLWithPath: request.settings.workspacePath)
            for n in 0..<600 { try self.write("\(n)", to: folder.appendingPathComponent("assets/generated/components/component-number-\(n).txt")) }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("sample.txt"))
            return "Updated the fixture."
        }
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.step, .acceptance, "\(said)")
        let review = try XCTUnwrap(bench.runner.requests.first { $0.prompt.contains("請複核") }).prompt
        XCTAssertTrue(review.contains("deleted sample.txt") && review.contains("個沒有列出"))
        let changes = (0..<3).map { FileChange(path: "\($0).txt", kind: .added) }
        XCTAssertEqual(ProjectFlowEngine.changeList(changes), "added 0.txt、added 1.txt、added 2.txt")
        XCTAssertEqual(ProjectFlowEngine.changeList(changes, limit: 25), "added 0.txt、added 1.txt，另外還有 1 個沒有列出，請直接查看資料夾")
    }

    /// One damaged field that can be left out must not take the projects with it.
    func testADamagedOptionalFieldKeepsTheProjects() async throws {
        let bench = try await atAcceptance()
        bench.state.archive.projectFlows[0].plan?.tasks[0].addSupplement("KEPT")
        var text = try XCTUnwrap(String(data: JSONEncoder().encode(bench.state.archive), encoding: .utf8))
        let id = try XCTUnwrap(bench.flow.plan?.tasks[0].supplementIDs?[0]?.uuidString)
        text = text.replacingOccurrences(of: id, with: "damaged")
        let restored = try JSONDecoder().decode(SavedState.self, from: Data(text.utf8))
        XCTAssertEqual(restored.projectFlows.first?.plan?.tasks[0].supplements, ["KEPT"])
        XCTAssertNil(restored.projectFlows.first?.plan?.tasks[0].supplementIDs)
    }

    // MARK: Rulings of several reviews

    /// Reviews the first task until every return is used up. Each review has its own findings, and the author disputes them all.
    private func disputed(_ count: Int, location: String = "sample.txt", request text: String = "",
                          finding: ((_ review: Int, _ number: Int) -> (location: String, request: String))? = nil) async throws -> Bench {
        let reviews = Counter()
        let objections = (1...count).map { #"{"finding":"f\#($0)","reason":"Not requested."}"# }.joined(separator: ",")
        return try await reviewed { request in
            if request.access == .readFiles {
                guard request.prompt.contains("FIRST") else { return Self.passed }
                let n = reviews.next()
                let items = (1...count).map { i in
                    let (place, request) = finding?(n, i) ?? (location, "R\(n)F\(i) \(text)")
                    return #"{"severity":"should-fix","location":"\#(place)","request":"\#(request)"}"#
                }
                return #"{"verdict":"changes","summary":"Again","findings":[\#(items.joined(separator: ","))]}"#
            }
            return request.prompt.contains("AIROOM_DISPUTES") ? "Left it.\nAIROOM_DISPUTES: {\"disputes\":[" + objections + "]}" : "Updated."
        }
    }

    private func rule(_ bench: Bench, _ verdict: FlowVerdict) throws {
        let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
        bench.flows.ruleDisputes(bench.id, taskID: task.id,
                                 verdicts: Dictionary(uniqueKeysWithValues: task.disputes.map { ($0.findingID, verdict) }))
    }

    /// The number f1 comes back in every review. Each time it is another finding, and the owner has not ruled on it yet.
    func testEveryReviewCanBeDisputedAgain() async throws {
        let bench = try await disputed(1)
        // Two returns, and two given back after rulings for the author.
        let verdicts: [FlowVerdict] = [.author, .review, .author, .author]
        for (n, verdict) in verdicts.enumerated() {
            try await waitUntil { !running }
            let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
            XCTAssertEqual(task.status, .disputed, "review \(n + 1)")
            XCTAssertEqual(task.openFindings.map(\.request), ["R\(n + 1)F1 "])
            try rule(bench, verdict)
        }
        try await waitUntil { !running }
        let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
        XCTAssertEqual(task.rulings.map(\.finding.request), ["R1F1 ", "R2F1 ", "R3F1 ", "R4F1 "])
        XCTAssertEqual(task.rulings.map(\.verdict), verdicts)
        // Only the finding that was upheld is sent back as settled.
        let settled = bench.runner.requests.map(\.prompt).filter { $0.contains("已裁定維持複核") }
        XCTAssertEqual(settled.count, 1)
        XCTAssertTrue(settled.allSatisfy { $0.contains("R2F1") && !$0.contains("AIROOM_DISPUTES") })
        try await acceptAll(bench)
    }

    /// Shortened for the request, a finding must still be recognised as the one the ruling is about.
    func testLongUpheldFindingsStaySettled() async throws {
        let bench = try await disputed(30, request: String(repeating: "意見", count: 600))
        try await waitUntil { !running }
        let start = bench.runner.requests.count
        try rule(bench, .review)
        try await waitUntil { !running }
        let fix = try XCTUnwrap(bench.runner.requests.dropFirst(start).first).prompt
        XCTAssertTrue(fix.contains("……（後略）") && fix.contains("已裁定維持複核"))
        XCTAssertFalse(fix.contains("AIROOM_DISPUTES"))
        for n in 1...30 { XCTAssertTrue(fix.contains("R1F\(n) "), "R1F\(n)") }
        XCTAssertEqual(bench.flow.plan?.tasks.first?.openFindings.first?.request.hasPrefix("R2F1 "), true, "the next review is open again")
        XCTAssertEqual(bench.flow.plan?.tasks.first?.disputes.count, 30)
    }

    /// Findings that differ only in a part that is cut from the request are still different findings.
    func testLongFindingsThatDifferAtTheEndCanBeDisputed() async throws {
        let long = String(repeating: "意見", count: 560)
        let cases: [(Int, Int) -> (location: String, request: String)] = [
            { ("sample.txt", "F\($1) \(long)-REVIEW-\($0)") },
            { (String(repeating: "x", count: 110) + "/file-\($0).txt", "F\($1) \(long)") },
            // Not even the archive keeps the end of these.
            { ("sample.txt", "F\($1) \(long)\(long)-REVIEW-\($0)") },
            { (String(repeating: "x", count: 310) + "/file-\($0).txt", "F\($1) \(long)") },
        ]
        for (n, finding) in cases.enumerated() {
            let bench = try await disputed(30, finding: finding)
            try await waitUntil { !running }
            try rule(bench, .review)
            try await waitUntil { !running }
            // The first fix, the one after the rulings, and the one after the second review.
            let fixes = bench.runner.requests.filter { $0.access == .stagedWrite && $0.prompt.contains("複核退回") }.map(\.prompt)
            XCTAssertEqual(fixes.count, 3, "\(n)")
            XCTAssertTrue(fixes.allSatisfy { $0.contains("……（後略）") && $0.count <= CLIRunOptions.promptLimit }, "\(n)")
            XCTAssertEqual(fixes.map { $0.contains("已裁定維持複核") }, [false, true, false], "\(n)")
            XCTAssertEqual(fixes.map { $0.contains(ProjectFlowEngine.disputeMarker) }, [true, false, true], "\(n)")
            let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
            XCTAssertEqual(task.status, .disputed, "\(n)")
            XCTAssertEqual(task.disputes.count, 30, "\(n)")
        }
    }

    /// The grounds of thirty rulings do not fit either. The author still gets the beginning of each.
    func testLongGroundsOfRulingsFitTheRequest() throws {
        var task = FlowTask(key: "t", roundKey: "r", title: "T", member: .codex, goal: "G")
        task.status = .fixing
        task.openFindings = (1...30).map { FlowFinding(id: "f\($0)", severity: "blocking", location: "a", request: "REQUEST-\($0)") }
        task.rulings = task.openFindings.map {
            FlowRuling(finding: $0, reason: "r", verdict: .review, judge: .claude, note: "GROUNDS-\($0.id) " + String(repeating: "據", count: 1_400))
        }
        let limit = CLIRunOptions.promptLimit
        let batch = try FlowPromptBatch.next(task, from: 0, limit: limit) { ProjectFlowEngine.fixSection($0, rulings: $1, ownerName: "小明") }
        XCTAssertLessThanOrEqual(batch.text.count, limit)
        for n in 1...30 { XCTAssertTrue(batch.text.contains("REQUEST-\(n)（裁定理由：GROUNDS-f\(n) "), "\(n)") }
        XCTAssertFalse(batch.text.contains(ProjectFlowEngine.disputeMarker))
    }

    /// First decided for the author, then raised again under another number and decided for the review: nobody hears of the
    /// first ruling any more.
    func testAReviewerIsNotToldOfARulingThatWasOverturned() async throws {
        let bench = try await disputed(2) { review, number in
            ("sample.txt", number == review ? "RAISED-TWICE" : "OTHER-\(review)")
        }
        for verdict in [FlowVerdict.author, .review] {
            try await waitUntil { !running }
            try rule(bench, verdict)
        }
        try await waitUntil { !running }
        let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
        XCTAssertEqual(task.rulings.filter { $0.finding.request == "RAISED-TWICE" }.map(\.finding.id), ["f1", "f2"])
        XCTAssertEqual(task.rulings.map(\.verdict), [.author, .author, .review, .review], "the archive keeps both")
        let reviews = bench.runner.requests.map(\.prompt).filter { $0.contains("請複核") && $0.contains("FIRST") }
        XCTAssertEqual(reviews.map { $0.contains("RAISED-TWICE") }, [false, true, false])
        XCTAssertEqual(reviews.map { $0.contains("OTHER-1") }, [false, true, true], "this one stays settled")
        let fix = try XCTUnwrap(bench.runner.requests.last { $0.prompt.contains("已裁定維持複核") }).prompt
        XCTAssertTrue(fix.contains("RAISED-TWICE") && !fix.contains(ProjectFlowEngine.disputeMarker))
    }

    /// Rulings add up over the reviews of a task. The review leaves out the oldest before it stops for good.
    func testRulingsOfEveryReviewDoNotOutgrowTheRequest() async throws {
        let bench = try await disputed(30, location: "docs/" + String(repeating: "長", count: 120), request: String(repeating: "意見", count: 600))
        let extra = "OWNER-" + String(repeating: "字", count: 1_900) + "-END"
        for n in 1...4 {
            try await waitUntil { !running }
            guard bench.flow.plan?.tasks.first?.status == .disputed else { break }
            if n == 1 { XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: extra)) }
            try rule(bench, .author)
        }
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.step, .acceptance, bench.flow.plan?.tasks.first?.error ?? "")
        let task = try XCTUnwrap(bench.flow.plan?.tasks.first)
        XCTAssertEqual(task.rulings.count, 120)
        XCTAssertTrue(task.rulings.allSatisfy { $0.finding.request.count > 1_200 }, "the archive keeps the whole text")
        let last = try XCTUnwrap(bench.runner.requests.last { $0.prompt.contains("請複核") && $0.prompt.contains("FIRST") }).prompt
        XCTAssertLessThanOrEqual(last.count, CLIRunOptions.promptLimit)
        XCTAssertTrue(last.contains(extra) && last.contains("才判 changes"))
        for n in 1...30 { XCTAssertTrue(last.contains("R4F\(n) "), "R4F\(n)") }
        try await acceptAll(bench)
    }
}

private final class FailingDeliveryProtector: StateProtector {
    let working = BackupTestProtector()
    var block = false
    func seal(_ data: Data) throws -> Data {
        if block { throw CocoaError(.fileWriteNoPermission) }
        return try working.seal(data)
    }
    func open(_ data: Data) throws -> Data { try working.open(data) }
}
