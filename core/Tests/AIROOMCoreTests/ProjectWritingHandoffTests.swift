import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ProjectWritingHandoffTests: ProjectFlowBenchCase {
    private func waiting(_ bench: Bench) -> ProjectFlowCoordinator {
        let quotas = AccountQuotas(state: bench.state, reader: CountingQuotaReader())
        let waits = ProjectQuotaWaits(state: bench.state, quotas: quotas, notify: { _ in })
        return ProjectFlowCoordinator(state: bench.state, services: ProjectFlowServices(
            runner: bench.runner, workspace: root, quotaWaits: waits, activity: activity,
            report: { [unowned self] in reports.append($0) }))
    }

    private func interrupted(summary: Bool) async throws -> (Bench, ProjectFlowCoordinator) {
        let b = try await atAcceptance()
        let flows = waiting(b)
        b.runner.script = { _ in throw NativeCLIError.processFailed("You've hit your usage limit.") }
        if summary {
            flows.acceptRound(b.id)
        } else {
            b.state.archive.projectFlows[0].step = .executing
            b.state.archive.projectFlows[0].plan?.rounds[0].status = .checking
            b.state.archive.projectFlows[0].plan?.rounds[0].report = ""
            flows.resume(b.id)
        }
        try await waitUntil { !running }
        XCTAssertTrue(b.flow.paused)
        XCTAssertEqual(b.flow.quotaWaits.map(\.agent), [.claude])
        XCTAssertEqual(b.flow.lacksSummary, summary)
        XCTAssertEqual(b.flow.activeRound?.status, summary ? .accepted : .checking)
        b.runner.script = { _ in "DELEGATED" }
        return (b, flows)
    }

    func testHandingOverNewWorkDuringAQuotaWaitReturnsToExecutionWithoutRetryingTheLead() async throws {
        let (b, flows) = try await interrupted(summary: false)
        XCTAssertTrue(flows.addTask(b.id, member: .claude, goal: "ADDED-WHILE-WAITING"))
        let wait = b.flow.quotaWaits, start = b.runner.requests.count
        let previous = try XCTUnwrap(b.flow.plan?.tasks.first)
        let store = try XCTUnwrap(b.state.persistence)
        try store.save(b.state.archive)
        b.state.archive = try store.load()
        let next = waiting(b)
        b.runner.script = { request in
            if request.access == .stagedWrite {
                try Data("Handed over".utf8).write(to: URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("added.txt"))
                return "EXTRA-RESULT"
            }
            return "FRESH-REPORT"
        }
        next.handOverQuotaWork(b.id, from: .claude, to: .codex)
        let savesAfterTransfer = b.state.saves.count
        XCTAssertNil(ProjectTaskHandoff(flow: b.flow, from: .claude, archive: b.state.archive))
        next.handOverQuotaWork(b.id, from: .claude, to: .codex)
        XCTAssertEqual(b.state.saves.count, savesAfterTransfer, "An empty handoff must not persist or queue another run.")
        XCTAssertTrue(running)
        XCTAssertEqual(b.flow.activeRound?.status, .executing)
        XCTAssertFalse(b.flow.paused)
        let sent = try XCTUnwrap(b.state.saves.last?.projectFlows.first)
        XCTAssertEqual(sent.activeRound?.status, .executing)
        XCTAssertEqual(sent.plan?.tasks.last?.member, .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(start).map(\.agent), [.codex])
        XCTAssertEqual(writes(b, "ADDED-WHILE-WAITING"), 1)
        XCTAssertEqual(b.flow.plan?.tasks.first, previous)
        XCTAssertEqual(b.flow.plan?.tasks.last?.status, .done)
        XCTAssertEqual(b.flow.quotaWaits.map(\.id), wait.map(\.id))
        XCTAssertTrue(b.flow.paused)
        XCTAssertEqual(b.flow.activeRound?.status, .checking)
        XCTAssertEqual(b.flow.activeRound?.report, "")
        XCTAssertEqual(b.flow.step, .executing)
        XCTAssertNil(b.text("added.txt"))
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")

        // A second, explicit action can delegate the report but does not change the lead.
        guard b.flow.plan?.tasks.last?.status == .done else { return }
        next.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        let calls = b.runner.requests.dropFirst(start)
        XCTAssertEqual(calls.map(\.agent), [.codex, .codex])
        XCTAssertEqual(calls.last?.access, .readFiles)
        XCTAssertTrue(calls.last?.prompt.contains("EXTRA-RESULT") == true)
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(b.flow.activeRound?.report, "FRESH-REPORT")
        XCTAssertEqual(b.flow.lead, .claude)
        XCTAssertEqual(b.flow.quotaWaits.map(\.id), wait.map(\.id))
        next.acceptRound(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.text("added.txt"), "Handed over")
        XCTAssertEqual(b.text("sample.txt"), "Changed")
    }

    func testActiveReportHandoffHonorsPauseAndStopAndDiscardsTheOldAnswer() async throws {
        for action in ["continue", "pause", "stop"] {
            let (b, flows) = try await interrupted(summary: false)
            let start = b.runner.requests.count
            b.runner.script = { $0.access == .stagedWrite ? "EXTRA-RESULT" : "STALE-REPORT" }
            let latch = hold(b.runner) { $0.access == .readFiles }
            defer { latch.finish() }
            flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
            try await waitUntil { b.runner.requests.count == start + 1 }
            XCTAssertTrue(flows.addTask(b.id, member: .claude, goal: "ADDED-IN-FLIGHT"))
            if action == "pause" { flows.pause(b.id) }
            if action == "stop" { flows.stop() }
            flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
            XCTAssertEqual(b.runner.requests.count, start + 1, action)
            latch.finish()
            try await waitUntil { !running }
            XCTAssertEqual(writes(b, "ADDED-IN-FLIGHT"), action == "continue" ? 1 : 0, action)
            XCTAssertEqual(b.runner.requests.count, start + (action == "continue" ? 2 : 1), action)
            XCTAssertTrue(b.flow.paused, action)
            XCTAssertEqual(b.flow.step, .executing, action)
            XCTAssertEqual(b.flow.activeRound?.report, "", action)
            XCTAssertEqual(b.flow.quotaWaits.map(\.agent), [.claude], action)
            XCTAssertEqual(b.flow.plan?.tasks.last?.member, action == "continue" ? .codex : .claude, action)
            XCTAssertEqual(b.flow.plan?.tasks.last?.status, action == "continue" ? .done : .pending, action)
        }
    }

    func testRoomReplyAllowsOneTaskHandoffButNotAReport() async throws {
        let (b, flows) = try await interrupted(summary: false)
        let calls = b.runner.requests.count
        activity.roomRunning = true
        defer { activity.roomRunning = false }
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        XCTAssertFalse(running)
        XCTAssertEqual(b.runner.requests.count, calls)
        XCTAssertTrue(flows.addTask(b.id, member: .claude, goal: "WHILE-CHATTING"))
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(calls).map(\.agent), [.codex])
        XCTAssertEqual(writes(b, "WHILE-CHATTING"), 1)
        XCTAssertTrue(activity.roomRunning)
        XCTAssertEqual(b.flow.plan?.tasks.last?.status, .done)
        XCTAssertEqual(b.flow.activeRound?.status, .checking)
        XCTAssertTrue(b.flow.paused)
    }

    func testHandoffQueuesOnceBehindAnotherProjectForExecutingAndInterruptedReports() async throws {
        for reporting in [false, true] {
            let (b, flows) = try await interrupted(summary: false)
            XCTAssertTrue(flows.addTask(b.id, member: .claude, goal: "QUEUED-WORK"))
            if !reporting { b.state.archive.projectFlows[0].plan?.rounds[0].status = .executing }
            let wait = b.flow.quotaWaits
            let other = ProjectFlow(title: "Other", folder: b.flow.folder, members: [.codex])
            b.state.archive.projectFlows.append(other)
            let calls = b.runner.requests.count
            let latch = hold(b.runner) { $0.prompt.contains("HOLD-OTHER") }
            defer { latch.finish() }
            flows.ask(other.id, member: .codex, question: "HOLD-OTHER") { _ in }
            try await waitUntil { b.runner.requests.count == calls + 1 }
            flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
            let saves = b.state.saves.count
            flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
            XCTAssertEqual(b.state.saves.count, saves)
            XCTAssertEqual(flows.runningProjectID, other.id)
            XCTAssertEqual(b.flow.activeRound?.status, .executing)
            XCTAssertFalse(b.flow.paused)
            XCTAssertEqual(b.flow.plan?.tasks.last?.member, .codex)
            XCTAssertEqual(b.flow.plan?.tasks.last?.status, .pending)
            XCTAssertEqual(writes(b, "QUEUED-WORK"), 0)
            latch.finish()
            try await waitUntil { !running }
            XCTAssertEqual(b.runner.requests.dropFirst(calls).map(\.access), [.readFiles, .stagedWrite])
            XCTAssertEqual(writes(b, "QUEUED-WORK"), 1)
            XCTAssertEqual(b.flow.plan?.tasks.last?.status, .done)
            XCTAssertEqual(b.flow.quotaWaits, wait)
            XCTAssertTrue(b.flow.paused)
        }
    }

    func testStoppingAnotherProjectBlocksHandoffUntilItFinishes() async throws {
        let (b, flows) = try await interrupted(summary: false)
        XCTAssertTrue(flows.addTask(b.id, member: .claude, goal: "AFTER-STOP"))
        let other = ProjectFlow(title: "Other", folder: b.flow.folder, members: [.codex])
        b.state.archive.projectFlows.append(other)
        let latch = hold(b.runner) { $0.prompt.contains("WAIT-FOR-STOP") }
        defer { latch.finish() }
        flows.ask(other.id, member: .codex, question: "WAIT-FOR-STOP") { _ in }
        try await waitUntil { b.runner.requests.last?.prompt.contains("WAIT-FOR-STOP") == true }
        let previous = b.flow
        flows.stop()
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        XCTAssertEqual(b.flow, previous)
        latch.finish()
        try await waitUntil { !running }
        XCTAssertEqual(writes(b, "AFTER-STOP"), 0)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(writes(b, "AFTER-STOP"), 1)
    }

    func testTaskHandoffRequiresAnAvailableReplacementAndTheCurrentRoundCopy() async throws {
        let (b, flows) = try await interrupted(summary: false)
        XCTAssertTrue(flows.addTask(b.id, member: .claude, goal: "KEEP-PENDING"))
        let start = b.runner.requests.count
        func refused(_ coordinator: ProjectFlowCoordinator, line: UInt = #line) {
            let previous = b.flow
            coordinator.handOverQuotaWork(b.id, from: .claude, to: .codex)
            XCTAssertEqual(b.flow, previous, line: line)
            XCTAssertFalse(running, line: line)
            XCTAssertEqual(b.runner.requests.count, start, line: line)
        }
        let wait = b.flow.quotaWaits
        b.state.archive.projectFlows[0].quotaWaits = []
        refused(flows)
        b.state.archive.projectFlows[0].quotaWaits = wait
        let member = try XCTUnwrap(b.state.archive.members.firstIndex { $0.agent == .codex })
        b.state.archive.members[member].enabled = false
        refused(flows)
        b.state.archive.members[member].enabled = true
        b.state.archive.members[member].executor = .claude
        refused(flows)
        b.state.archive.members[member].executor = .codex
        b.state.archive.projectFlows[0].quotaWaits.append(FlowQuotaWait(agent: .codex, stage: "task", message: "usage limit"))
        refused(flows)
        b.state.archive.projectFlows[0].quotaWaits = wait
        let live = RecordingQuotaWaits()
        live.unavailable = [.codex]
        refused(coordinator(b.state, b.runner, live))
        let stage = try roundCopy(b)
        let journal = stage.appendingPathComponent("write-back.json")
        try Data("{}".utf8).write(to: journal)
        refused(flows)
        XCTAssertTrue(exists(journal))
        try FileManager.default.moveItem(at: stage, to: root.appendingPathComponent("held"))
        reports.removeAll()
        refused(flows)
        guard case .applyFailed? = reports.compactMap({ $0 }).last else { return XCTFail("Expected missing round") }
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
    }

    func testHandoffAfterQuotaRecoveryRunsOnlyThisRoundsNewTasksThenReportsOnce() async throws {
        let (b, flows) = try await interrupted(summary: false)
        for title in ["FIRST-EXTRA", "SECOND-EXTRA"] {
            XCTAssertTrue(flows.addTask(b.id, member: .claude, goal: title))
        }
        let later = FlowRound(key: "future", title: "Later", goal: "Other work")
        let pending = FlowTask(key: "next", roundKey: later.key, title: "Next", member: .claude, goal: "NEXT-ROUND")
        b.state.archive.projectFlows[0].plan?.rounds.append(later)
        b.state.archive.projectFlows[0].plan?.tasks.append(pending)
        b.state.archive.projectFlows[0].paused = false
        b.state.archive.projectFlows[0].quotaWaits[0].ready = true
        let start = b.runner.requests.count
        b.runner.script = { $0.access == .stagedWrite ? "EXTRA-TASK" : "REPORT-AFTER-EXTRA" }
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(start).map(\.agent), [.codex, .codex, .claude])
        XCTAssertEqual(writes(b, "FIRST-EXTRA"), 1)
        XCTAssertEqual(writes(b, "SECOND-EXTRA"), 1)
        XCTAssertEqual(b.flow.plan?.tasks.last, pending)
        XCTAssertEqual(b.flow.activeRound?.report, "REPORT-AFTER-EXTRA")
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertTrue(b.flow.quotaWaits.first?.ready == true)
    }

    func testRelaunchDuringDelegatedReportCanChooseWriterAgainWithoutRetryingLead() async throws {
        let (b, original) = try await interrupted(summary: false)
        let before = b.runner.requests.count, previousSaves = b.state.saves.count
        let latch = hold(b.runner) { $0.agent == .codex && $0.access == .readFiles }
        defer { latch.finish() }
        original.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { b.runner.requests.count == before + 1 }
        XCTAssertTrue(running)
        original.handOverQuotaWork(b.id, from: .claude, to: .codex)
        // Take the actual save from the in-flight job, not the paused state produced by Stop.
        let snapshot = try XCTUnwrap(b.state.saves.dropFirst(previousSaves).last)
        let store = try XCTUnwrap(b.state.persistence)
        try store.save(snapshot)
        original.stop()
        latch.finish()
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, before + 1)
        b.state.archive = try store.load()
        XCTAssertFalse(b.flow.paused)
        XCTAssertTrue(b.flow.canContinue)
        XCTAssertEqual(b.flow.activeRound?.status, .checking)
        XCTAssertEqual(b.flow.quotaWaits.map(\.agent), [.claude])
        let next = waiting(b)
        let choice = try XCTUnwrap(ProjectWritingHandoff(flow: b.flow, from: .claude, archive: b.state.archive))
        XCTAssertEqual(choice.kind, .round)
        XCTAssertEqual(choice.candidates, [.codex])
        b.runner.script = { _ in "AFTER-RESTART" }
        next.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(before).map(\.agent), [.codex, .codex])
        XCTAssertEqual(b.flow.activeRound?.report, "AFTER-RESTART")
        XCTAssertEqual(b.flow.lead, .claude)
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
    }

    func testUnpausedSummaryCanBeDelegatedAfterReload() async throws {
        let (b, _) = try await interrupted(summary: true)
        b.state.archive.projectFlows[0].paused = false
        let store = try XCTUnwrap(b.state.persistence)
        try store.save(b.state.archive)
        b.state.archive = try store.load()
        let calls = b.runner.requests.count
        let choice = try XCTUnwrap(ProjectWritingHandoff(flow: b.flow, from: .claude, archive: b.state.archive))
        XCTAssertEqual(choice.kind, .summary)
        let next = waiting(b)
        next.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(calls).map(\.agent), [.codex])
        XCTAssertEqual(b.flow.completionReport, "DELEGATED")
        XCTAssertEqual(b.flow.lead, .claude)
    }

    func testDelegatedReportUsesWritersOwnPersonaAndProfile() async throws {
        let (b, flows) = try await interrupted(summary: false)
        let writer = try XCTUnwrap(b.state.archive.members.firstIndex { $0.agent == .codex })
        let lead = try XCTUnwrap(b.state.archive.members.firstIndex { $0.agent == .claude })
        b.state.archive.members[writer].persona = "WRITER-VOICE"
        b.state.archive.members[lead].persona = "LEAD-VOICE"
        let calls = b.runner.requests.count
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls + 1)
        let sent = try XCTUnwrap(b.runner.requests.last)
        XCTAssertEqual(sent.agent, .codex)
        XCTAssertTrue(sent.prompt.contains("WRITER-VOICE"))
        XCTAssertFalse(sent.prompt.contains("LEAD-VOICE"))
        XCTAssertTrue(sent.prompt.contains(MemberPersona.workPersona(for: .codex, in: b.state.archive)))
        XCTAssertEqual(b.flow.lead, .claude)
    }

    func testRecoveredAccountCanWriteAgainButDoesNotStartAutomatically() async throws {
        let (b, _) = try await interrupted(summary: false)
        let time = Date(timeIntervalSince1970: 2_000_000_000)
        let alias = MemberID(rawValue: "same-writer-account")
        b.state.archive.members.append(MemberCard(agent: alias, executor: .codex))
        b.state.archive.projectFlows[0].members.append(alias)
        let exhausted = FlowQuotaWait(agent: .codex, stage: "report", since: time.addingTimeInterval(-1),
                                     resetAt: time, message: "Usage limit")
        b.state.archive.projectFlows[0].quotaWaits.append(exhausted)
        let quotas = AccountQuotas(state: b.state, reader: CountingQuotaReader())
        let waits = ProjectQuotaWaits(state: b.state, quotas: quotas, notify: { _ in })
        let flows = ProjectFlowCoordinator(state: b.state, services: ProjectFlowServices(
            runner: b.runner, workspace: root, quotaWaits: waits, activity: activity))
        let calls = b.runner.requests.count
        @MainActor func writers() throws -> [MemberID] {
            try XCTUnwrap(ProjectWritingHandoff(flow: b.flow, from: .claude, archive: b.state.archive)).candidates
        }
        waits.tick(now: time.addingTimeInterval(-0.1))
        XCTAssertTrue(try writers().isEmpty)
        flows.handOverQuotaWork(b.id, from: .claude, to: alias)
        XCTAssertFalse(running)
        waits.tick(now: time)
        XCTAssertTrue(try XCTUnwrap(b.flow.quotaWaits.first { $0.id == exhausted.id }).ready)
        XCTAssertEqual(try writers(), [.codex, alias])
        XCTAssertTrue(waits.unavailableMembers(b.id).isDisjoint(with: [.codex, alias]))
        XCTAssertEqual(b.runner.requests.count, calls)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(calls).map(\.agent), [.codex])
        XCTAssertEqual(b.flow.activeRound?.report, "DELEGATED")
    }

    private func reviseDelegatedReport(addingTask: Bool) async throws {
        let (b, flows) = try await interrupted(summary: false)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .acceptance)
        let waits = b.flow.quotaWaits, before = b.runner.requests.count
        reports.removeAll()
        b.runner.script = { request in
            request.access == .stagedWrite ? "New task done" : "REVISED REPORT"
        }
        if addingTask {
            XCTAssertTrue(flows.addTask(b.id, member: .codex, goal: "New work"))
        } else {
            XCTAssertTrue(flows.returnRound(b.id, opinion: "Revise this report"))
        }
        try await waitUntil { !running }
        let after = b.runner.requests.dropFirst(before)
        XCTAssertEqual(after.map(\.agent), [.codex])
        XCTAssertEqual(after.first?.access, .stagedWrite)
        XCTAssertEqual(b.flow.step, .executing)
        XCTAssertEqual(b.flow.activeRound?.status, .checking)
        XCTAssertTrue(b.flow.paused)
        XCTAssertEqual(b.flow.quotaWaits, waits)
        let last = try XCTUnwrap(b.state.saves.last?.projectFlows.first)
        XCTAssertTrue(last.paused && last.activeRound?.status == .checking)
        guard case .waitingForQuota(let members)? = reports.compactMap({ $0 }).last else {
            return XCTFail("Expected the existing lead wait, without a failed retry")
        }
        XCTAssertEqual(members, [b.state.archive.memberName(.claude)])
        let resumed = b.runner.requests.count
        if addingTask {
            // Explicit Continue clears the wait. It must not redispatch the new task.
            flows.resume(b.id)
        } else {
            flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        }
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(resumed).map(\.agent), [addingTask ? .claude : .codex])
        XCTAssertEqual(b.runner.requests.last?.access, .readFiles)
        XCTAssertEqual(b.flow.activeRound?.report, "REVISED REPORT")
        XCTAssertEqual(b.flow.lead, .claude)
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertFalse(b.flow.paused)
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
    }

    func testReturningDelegatedReportWaitsBeforeReusingLeadAndAllowsAnotherWriter() async throws {
        try await reviseDelegatedReport(addingTask: false)
    }

    func testAddingWorkAfterDelegationWaitsForExplicitContinueBeforeRetryingLead() async throws {
        try await reviseDelegatedReport(addingTask: true)
    }

    func testReadyLeadCanReportAfterNewWorkAndSummarizeWithoutAnExtraPause() async throws {
        let (b, flows) = try await interrupted(summary: false)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        let calls = b.runner.requests.count
        b.state.archive.projectFlows[0].quotaWaits[0].ready = true
        XCTAssertTrue(flows.addTask(b.id, member: .codex, goal: "One more task"))
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .acceptance)
        flows.acceptRound(b.id)
        try await waitUntil { !running }
        let sent = b.runner.requests.dropFirst(calls)
        XCTAssertEqual(sent.map(\.agent), [.codex, .claude, .claude])
        XCTAssertEqual(sent.map(\.access), [.stagedWrite, .readFiles, .readOnly])
        XCTAssertEqual(b.flow.step, .completed)
    }

    func testTaskAuthorCanWriteOneReportWithoutBecomingLeadOrRedispatchingWork() async throws {
        let (b, flows) = try await interrupted(summary: false)
        let calls = b.runner.requests.count, tasks = b.flow.plan?.tasks
        XCTAssertEqual(tasks?.first?.member, .codex)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls + 1)
        let request = try XCTUnwrap(b.runner.requests.last)
        XCTAssertEqual(request.agent, .codex)
        XCTAssertEqual(request.access, .readFiles)
        XCTAssertTrue(request.prompt.contains("Updated the fixture."))
        XCTAssertEqual(b.flow.activeRound?.report, "DELEGATED")
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(b.flow.lead, .claude)
        XCTAssertEqual(b.flow.plan?.tasks, tasks)
        XCTAssertEqual(b.state.archive.rooms.first { $0.id == b.flow.roomID }?.entries.last?.agent, .codex)
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        XCTAssertFalse(b.flow.paused)

        // The next job is separate. Never silently retry an exhausted lead or
        // treat the previous volunteer as a permanent appointment.
        flows.acceptRound(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.runner.requests.count, calls + 1)
        XCTAssertTrue(b.flow.lacksSummary && b.flow.paused)
        flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls + 2)
        XCTAssertEqual(b.runner.requests.last?.agent, .claude)
        XCTAssertEqual(b.flow.step, .completed)
    }

    func testSecondBatchQuotaRestartsTheWholeReportAndNextRoundGoesBackToLead() async throws {
        let b = try await atAcceptance(plan: twoRounds)
        let flows = waiting(b), normal = b.runner.script, count = Counter()
        let requirements = (0..<16).map { "PART-\($0)-" + String(repeating: "字", count: 1_970) + "-END-\($0)" }
        var plan = try XCTUnwrap(b.flow.plan)
        plan.tasks[0].supplements = requirements
        plan.tasks[0].supplementsSent = requirements.count
        plan.rounds[0].status = .checking
        plan.rounds[0].report = ""
        b.state.archive.projectFlows[0].plan = plan
        b.state.archive.projectFlows[0].step = .executing
        b.runner.script = { request in
            if request.agent == .claude && request.access == .readFiles {
                if count.next() == 2 { throw NativeCLIError.processFailed("You've hit your usage limit.") }
                return "OLD-PART"
            }
            return try await normal(request)
        }
        let before = b.runner.requests.count
        flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count - before, 2)
        XCTAssertEqual(b.flow.quotaWaits.map(\.agent), [.claude])
        XCTAssertEqual(b.flow.activeRound?.report, "")

        let retry = b.runner.requests.count
        b.runner.script = { _ in "NEW-PART" }
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        let calls = b.runner.requests.dropFirst(retry)
        XCTAssertGreaterThan(calls.count, 1)
        XCTAssertTrue(calls.allSatisfy { $0.agent == .codex && $0.access == .readFiles })
        for item in requirements { XCTAssertEqual(calls.filter { $0.prompt.contains(item) }.count, 1) }
        let expected = Array(repeating: "NEW-PART", count: calls.count).joined(separator: "\n\n")
        XCTAssertEqual(b.flow.activeRound?.report, expected)
        XCTAssertEqual(b.flow.plan?.tasks, plan.tasks)
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")

        b.runner.script = normal
        flows.acceptRound(b.id)
        XCTAssertEqual(b.flow.currentRound, 1)
        XCTAssertTrue(flows.startRound(b.id, note: "SECOND-ROUND"))
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(b.flow.lead, .claude)
        let report = try XCTUnwrap(b.runner.requests.last)
        XCTAssertEqual(report.access, .readFiles)
        XCTAssertEqual(report.agent, .claude)
        XCTAssertTrue(report.prompt.contains("SECOND-ROUND"))
    }

    func testDelegateCanFinishASummaryAfterReloadWithoutTakingTheLeadsRole() async throws {
        let (b, _) = try await interrupted(summary: true)
        let saved = try JSONEncoder().encode(b.flow)
        b.state.archive.projectFlows[0] = try JSONDecoder().decode(ProjectFlow.self, from: saved)
        let flows = waiting(b), calls = b.runner.requests.count
        let accepted = b.flow.activeRound
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls + 1)
        let request = try XCTUnwrap(b.runner.requests.last)
        XCTAssertEqual(request.agent, .codex)
        XCTAssertEqual(request.access, .readOnly)
        XCTAssertTrue(request.prompt.contains("代寫"))
        XCTAssertFalse(request.prompt.contains("這個專案的負責人"))
        XCTAssertEqual(b.flow.lead, .claude)
        XCTAssertEqual(b.flow.step, .completed)
        XCTAssertEqual(b.flow.activeRound, accepted)
        XCTAssertEqual(b.flow.completionReport, "DELEGATED")
        XCTAssertEqual(b.state.archive.rooms.first { $0.id == b.flow.roomID }?.entries.last?.agent, .codex)
        XCTAssertTrue(b.flow.quotaWaits.isEmpty)
        XCTAssertFalse(b.flow.paused)
        XCTAssertEqual(b.text("sample.txt"), "Changed")
    }

    func testNoAvailableWriterLeavesTheOriginalWaitAndFilesAlone() async throws {
        let (b, flows) = try await interrupted(summary: false)
        let calls = b.runner.requests.count
        func refused(from agent: MemberID = .claude, to other: MemberID = .codex, line: UInt = #line) {
            let old = b.flow
            flows.handOverQuotaWork(b.id, from: agent, to: other)
            XCTAssertEqual(old, b.flow, line: line)
            XCTAssertFalse(running, line: line)
            XCTAssertEqual(b.runner.requests.count, calls, line: line)
        }
        refused(from: .codex, to: .claude)
        refused(to: .claude)
        refused(to: MemberID(rawValue: "not-in-project"))
        let member = try XCTUnwrap(b.state.archive.members.firstIndex { $0.agent == .codex })
        b.state.archive.members[member].enabled = false
        refused()
        b.state.archive.members[member].enabled = true
        b.state.archive.members[member].executor = .claude
        refused()
        b.state.archive.members[member].executor = .codex
        b.state.archive.projectFlows[0].quotaWaits.append(FlowQuotaWait(agent: .codex, stage: "other", message: "usage limit"))
        refused()
        b.state.archive.projectFlows[0].quotaWaits.removeAll()
        refused()
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
    }

    func testMissingWorkspaceAndPendingJournalDoNotRestartTaskAuthors() async throws {
        let (b, flows) = try await interrupted(summary: false)
        let calls = b.runner.requests.count, old = b.flow
        let stage = try roundCopy(b)
        let journal = stage.appendingPathComponent("write-back.json")
        try Data("{}".utf8).write(to: journal)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        XCTAssertFalse(running)
        XCTAssertEqual(b.flow, old)
        XCTAssertTrue(exists(journal))
        try FileManager.default.removeItem(at: stage)
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        XCTAssertFalse(running)
        XCTAssertEqual(b.flow, old)
        XCTAssertEqual(b.runner.requests.count, calls)
        XCTAssertFalse(exists(stage))
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
    }

    func testStoppingAnInFlightSummaryDoesNotPublishALateAnswer() async throws {
        let (b, flows) = try await interrupted(summary: true)
        let calls = b.runner.requests.count
        let wait = hold(b.runner) { $0.agent == .codex && $0.access == .readOnly }
        defer { wait.finish() }
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { b.runner.requests.count == calls + 1 }
        flows.stop()
        wait.finish()
        try await waitUntil { !running }
        XCTAssertTrue(b.flow.paused && b.flow.lacksSummary)
        XCTAssertEqual(b.flow.quotaWaits.map(\.agent), [.claude])
        XCTAssertEqual(b.flow.completionReport, "")
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.flow.lead, .claude)
    }

    func testDelegateAlsoRunsOutAndOnlyAnExplicitRetryCanFinish() async throws {
        let (b, flows) = try await interrupted(summary: true)
        b.runner.script = { _ in throw NativeCLIError.processFailed("You've hit your usage limit.") }
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.quotaWaits.map(\.agent), [.claude, .codex])
        let choice = try XCTUnwrap(ProjectWritingHandoff(flow: b.flow, from: .claude, archive: b.state.archive))
        XCTAssertTrue(choice.candidates.isEmpty)
        let calls = b.runner.requests.count
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        XCTAssertEqual(b.runner.requests.count, calls)
        XCTAssertTrue(b.flow.paused && b.flow.lacksSummary)
        XCTAssertFalse(running)
        b.runner.script = { _ in "AFTER-RESET" }
        flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls + 1)
        XCTAssertEqual(b.runner.requests.last?.agent, .claude)
        XCTAssertEqual(b.flow.completionReport, "AFTER-RESET")
        XCTAssertTrue(b.flow.quotaWaits.isEmpty)
    }

    func testHandoffRechecksStorageActivityAndLiveQuotaBeforePosting() async throws {
        let (b, _) = try await interrupted(summary: true)
        let waits = RecordingQuotaWaits()
        let flows = coordinator(b.state, b.runner, waits)
        let calls = b.runner.requests.count, old = b.flow
        b.state.storageAvailable = false
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        b.state.storageAvailable = true
        activity.roomRunning = true
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        activity.roomRunning = false
        waits.unavailable = [.codex]
        flows.handOverQuotaWork(b.id, from: .claude, to: .codex)
        XCTAssertEqual(b.flow, old)
        XCTAssertFalse(running)
        XCTAssertEqual(b.runner.requests.count, calls)
    }

    func testWriterChoicesRespectSharedAccountsAvailabilityAndActiveWork() async throws {
        let (b, _) = try await interrupted(summary: false)
        let alias = MemberID(rawValue: "same-account"), author = MemberID(rawValue: "other-writer")
        b.state.archive.members += [MemberCard(agent: alias, executor: .claude), MemberCard(agent: author, executor: .codex)]
        b.state.archive.projectFlows[0].members += [alias, author]
        let old = b.flow
        let choice = try XCTUnwrap(ProjectWritingHandoff(flow: old, from: .claude, archive: b.state.archive))
        XCTAssertEqual(choice.kind, .round)
        XCTAssertEqual(choice.candidates, [.codex, author])
        let exhausted = try XCTUnwrap(ProjectWritingHandoff(flow: old, from: .claude, archive: b.state.archive,
                                                           blocked: { b.state.archive.executor(of: $0) == .codex }))
        XCTAssertTrue(exhausted.candidates.isEmpty)
        XCTAssertEqual(b.flow, old)
        var reopened = old
        reopened.plan?.tasks[0].status = .pending
        XCTAssertNil(ProjectWritingHandoff(flow: reopened, from: .claude, archive: b.state.archive))
    }
}
