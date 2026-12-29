@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

/// The real view registration and commands are checked through ProjectBench.
/// Decisions that can succeed use a separate coordinator with a private trash.
@MainActor
final class ProjectWritePanelTests: XCTestCase {
    private var fixture: ProjectWriteFixture!
    private var bench: ProjectBench { fixture.bench }
    private var panel: ProjectWritePanel!
    private let commands = HostCommands()
    private var redraws = 0
    private typealias Prompt = ProjectWritePanel.Content

    override func setUp() async throws {
        fixture = try await ProjectWriteFixture()
        panel = ProjectWritePanel(door: ProjectDoor(host: bench.host, reports: HostReports()), coordinator: fixture.coordinator)
        panel.add(to: commands) { [weak self] in self?.redraws += 1 }
    }

    override func tearDown() async throws {
        panel = nil
        fixture?.close()
    }

    private func shown(_ key: String = "") async throws -> Prompt {
        try await bench.wait("verified prompt") { self.panel.content(self.fixture.id, key: key)?.checking == false }
        return try XCTUnwrap(panel.content(fixture.id, key: key))
    }

    private func invoke(_ name: String, _ prompt: Prompt, confirmed: Bool = true, project: UUID? = nil) throws {
        guard case .now(let body) = commands.handler(for: "projects." + name) else { return XCTFail(name) }
        let parameters: [String: Any] = ["project": (project ?? prompt.project).uuidString, "ticket": prompt.ticket.uuidString, "confirmed": confirmed]
        _ = try body(JSONSerialization.data(withJSONObject: ["with": parameters]))
    }

    private func refused(_ name: String, _ prompt: Prompt, _ code: String = "writeChanged",
                         confirmed: Bool = true, project: UUID? = nil, line: UInt = #line) {
        XCTAssertThrowsError(try invoke(name, prompt, confirmed: confirmed, project: project), line: line) {
            XCTAssertEqual(($0 as? HostError)?.code, code, line: line)
        }
    }

    func testManualConfirmationCanKeepCompletedReplacementButCannotReuseATicket() async throws {
        try fixture.interruptBeforeReceipt(replacement: true)
        XCTAssertTrue(try fixture.notice.canRecordCompletedWrite)
        try await bench.open(bench.key)
        try await bench.wait("receipt update") { self.bench.object("writeRecovery")["checking"] as? Bool == false }
        let status = bench.object("writeRecovery")
        XCTAssertEqual(status["manualAction"] as? String, "updateReceipt")
        XCTAssertEqual(status["canRecover"] as? Bool, true)
        XCTAssertEqual(status["canFinishManually"] as? Bool, true)
        try await bench.sample("project-write-keep", waitForWriteCheck: true)
        bench.host.state.archive.settings.language = .english
        try await bench.sample("project-write-keep-english", waitForWriteCheck: true)

        let first = try await shown()
        XCTAssertTrue(first.canRecover && first.canFinishManually && !first.cleanupOnly)
        XCTAssertEqual(first.paths, ["index.html"])
        refused("finishManualWrite", first, "badCall", confirmed: false)
        try invoke("checkWrite", first)
        let current = try await shown()
        XCTAssertNotEqual(first.ticket, current.ticket)
        let other = try await shown("board")
        refused("finishManualWrite", first)
        XCTAssertTrue(fixture.retired.isEmpty)
        try invoke("finishManualWrite", current)
        XCTAssertNil(fixture.coordinator.pendingWrite(fixture.id))
        XCTAssertEqual(try fixture.text, "second version")
        XCTAssertFalse(fixture.retired.isEmpty)
        refused("finishManualWrite", current)
        refused("recoverWrite", other)

        // A later, reviewed revision should see the receipt for the second
        // version, not the older receipt from before the interruption.
        let round = try XCTUnwrap(bench.host.archive.projectFlows.first?.activeRound?.id)
        let staging = try ProjectWorkspace(root: fixture.bench.data, flowID: fixture.id).rounds
        try Data("third version".utf8).write(to: staging.workingDirectory(round).appendingPathComponent("index.html"))
        try staging.writeBack(id: round, original: bench.site, remembers: true)
        XCTAssertEqual(try fixture.text, "third version")
    }

    func testKeepingAReplacementRejectsJournalSwapsAndEditsAfterInspection() async throws {
        try fixture.interruptBeforeReceipt(replacement: true)
        let stale = try await shown()
        try replaceIdentically()
        refused("finishManualWrite", stale)
        let seen = try await shown()
        XCTAssertTrue(seen.canFinishManually && seen.canRecover)
        try Data("owner edit".utf8).write(to: fixture.original)
        refused("finishManualWrite", seen, "failed")
        let next = try await shown()
        XCTAssertNotEqual(next.ticket, seen.ticket)
        XCTAssertNotNil(next.problem)
        XCTAssertEqual(try fixture.notice.manualAction, .archiveOnly)
        XCTAssertEqual(try fixture.text, "owner edit")
        XCTAssertTrue(fixture.retired.isEmpty)
        refused("finishManualWrite", seen)
    }

    func testRestorableFirstWriteDoesNotOfferAnUnnecessaryManualDecision() async throws {
        try fixture.interruptBeforeReceipt(replacement: false)
        let current = try await shown()
        XCTAssertEqual(try fixture.notice.manualAction, .compareFirstWrite)
        XCTAssertTrue(current.canRecover)
        XCTAssertFalse(current.canFinishManually)
        refused("finishManualWrite", current)
        XCTAssertTrue(fixture.retired.isEmpty)
    }

    func testFirstWriteListsTheWholeRoundAndDoesNotAdoptAnUnconfirmedReceipt() async throws {
        try fixture.interruptBeforeReceipt(replacement: false)
        // The owner must handle this first write when the undo snapshot is
        // lost, even though every reported output can still be compared.
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: fixture.journal))
        let index = try XCTUnwrap(record.edits.firstIndex(where: \.before))
        let transaction = fixture.stage.appendingPathComponent("transaction-\(record.id.uuidString)")
        try Data("damaged".utf8).write(to: transaction.appendingPathComponent("before-\(index)"))
        XCTAssertEqual(try fixture.notice.manualAction, .compareFirstWrite)
        try await bench.open(bench.key)
        try await bench.wait("first write") { self.bench.object("writeRecovery")["checking"] as? Bool == false }
        XCTAssertEqual(bench.object("writeRecovery")["manualAction"] as? String, "compareFirstWrite")
        try await bench.sample("project-write-first", waitForWriteCheck: true)
        bench.host.state.archive.settings.language = .english
        try await bench.sample("project-write-first-english", waitForWriteCheck: true)
        let current = try await shown()
        XCTAssertTrue(current.canFinishManually && !current.canRecover && !current.cleanupOnly)
        XCTAssertEqual(current.paths.sorted(), ["index.html", "menu.json", "old.css"])
        refused("recoverWrite", current)
        try invoke("finishManualWrite", current)
        XCTAssertNil(fixture.coordinator.pendingWrite(fixture.id))
        XCTAssertEqual(try fixture.text, "<h1>暖色</h1>")
        for name in ["written", "unverified-write"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.stage.appendingPathComponent(name).path))
        }
    }

    func testWriteSamplesReflectCurrentRecoveryOptionsAfterReopening() async throws {
        try await bench.open(bench.key)
        try await bench.wait("current record") { self.bench.object("writeRecovery")["checking"] as? Bool == false }
        XCTAssertEqual(bench.object("writeRecovery")["canRecover"] as? Bool, true)
        try await bench.sample("project-write-interrupted", waitForWriteCheck: true)

        fixture.rejectJournal = true
        let first = try fixture.notice
        XCTAssertThrowsError(try fixture.coordinator.recoverWrite(first))
        try Data("edited after recovery".utf8).write(to: fixture.original)
        try await bench.open(bench.key)
        try await bench.wait("remaining cleanup") { self.bench.object("writeRecovery")["cleanupOnly"] as? Bool == true }
        try await bench.sample("project-write-cleanup", waitForWriteCheck: true)
        XCTAssertEqual(try fixture.text, "edited after recovery")

        let legacy = try JSONSerialization.data(withJSONObject: ["destination": bench.site.path, "edits": [["path": "index.html"]]])
        try legacy.write(to: fixture.journal)
        try await bench.open(bench.key)
        try await bench.wait("manual only") { self.bench.object("writeRecovery")["canFinishManually"] as? Bool == true }
        XCTAssertEqual(bench.object("writeRecovery")["canRecover"] as? Bool, false)
        XCTAssertEqual(bench.object("writeRecovery")["manualAction"] as? String, "archiveOnly")
        try await bench.sample("project-write-manual", waitForWriteCheck: true)
        bench.host.state.archive.settings.language = .english
        try await bench.sample("project-write-manual-english", waitForWriteCheck: true)
        XCTAssertEqual(try fixture.text, "edited after recovery")
        XCTAssertEqual(try Data(contentsOf: fixture.journal), legacy)
    }

    func testWriteBlocksOnlyThisProjectAndDoesNotDiscardDiscussion() async throws {
        let before = try Data(contentsOf: fixture.journal)
        let flows = bench.host.archive.projectFlows
        // An older page can still send acceptance before the page has noticed this file.
        try await bench.refused("accept", ["files": []], code: "pendingWrite")
        try await bench.wait("checked") { self.bench.object("writeRecovery")["checking"] as? Bool == false }
        let status = bench.object("writeRecovery")
        XCTAssertEqual(status["number"] as? Int, 1)
        let journal = try XCTUnwrap(status["journal"] as? String)
        XCTAssertEqual(try HostBench.canonicalTestPath(journal), try HostBench.canonicalTestPath(fixture.journal.path))
        XCTAssertEqual(status["paths"] as? [String], ["index.html"])
        XCTAssertEqual(status["canRecover"] as? Bool, true)
        XCTAssertEqual(status["canFinishManually"] as? Bool, false)
        XCTAssertEqual(status["cleanupOnly"] as? Bool, false)
        XCTAssertNil(bench.value("acceptance"))
        XCTAssertEqual(bench.object("project")["canContinue"] as? Bool, false)
        XCTAssertEqual(bench.list("projects").compactMap { $0["hasPendingWrite"] as? Bool }, [true, false])
        XCTAssertFalse(bench.list("tasks").isEmpty)
        XCTAssertFalse(bench.list("messages").isEmpty)
        try await bench.refused("changes", code: "pendingWrite")
        try await bench.refused("return", ["note": "再修改"], code: "pendingWrite")
        try await bench.refused("resume", code: "pendingWrite")
        try await bench.refused("delete", code: "pendingWrite")
        try await bench.refused("setParallel", ["count": 2], code: "pendingWrite")
        for purpose in ["task", "supplement"] {
            try await bench.refused("send", ["text": "@Codex my draft", "purpose": purpose], code: "pendingWrite")
        }
        XCTAssertEqual(bench.host.archive.projectFlows, flows)
        XCTAssertTrue(bench.runner.calls.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.journal), before)
        try await bench.open(ProjectStates.menuID.uuidString)
        XCTAssertNil(bench.value("writeRecovery"))
        XCTAssertEqual(bench.object("project")["id"] as? String, ProjectStates.menuID.uuidString)
        XCTAssertEqual(bench.list("projects").compactMap { $0["hasPendingWrite"] as? Bool }, [true, false])
    }

    func testClosingAndReopeningTheSameProjectRetiresItsTicket() async throws {
        try await bench.open(bench.key)
        try await bench.wait("first inspection") { self.bench.object("writeRecovery")["checking"] as? Bool == false }
        let ticket = try XCTUnwrap(bench.object("writeRecovery")["ticket"] as? String)
        try await bench.open(bench.key)
        try await bench.wait("second inspection") { self.bench.object("writeRecovery")["checking"] as? Bool == false }
        let next = try XCTUnwrap(bench.object("writeRecovery")["ticket"] as? String)
        XCTAssertNotEqual(ticket, next)
        try await bench.refused("checkWrite", ["ticket": ticket], code: "writeChanged")
        // Manual work outside the app can remove the record and change the working copy.
        try FileManager.default.moveItem(at: fixture.journal, to: bench.root.appendingPathComponent("retired"))
        try Data("new".utf8).write(to: fixture.stage.appendingPathComponent("work/later.txt"))
        try await bench.project("checkWrite", ["ticket": next])
        try await bench.wait("acceptance returns") { self.bench.value("writeRecovery") == nil && self.bench.value("acceptance") != nil }
        let files = try XCTUnwrap(bench.object("acceptance")["files"] as? [[String: Any]])
        XCTAssertTrue(files.contains { $0["path"] as? String == "later.txt" })
        XCTAssertEqual(bench.list("projects").compactMap { $0["hasPendingWrite"] as? Bool }, [false, false])
    }

    func testCheckingAndExpiredTicketsCannotAuthorizeEitherAction() async throws {
        let checking = try XCTUnwrap(panel.content(fixture.id, key: ""))
        XCTAssertTrue(checking.checking)
        XCTAssertFalse(checking.canRecover)
        refused("recoverWrite", checking)
        panel.close("")
        let current = try await shown()
        XCTAssertNotEqual(checking.ticket, current.ticket)
        XCTAssertEqual(redraws, 1, "A superseded check must not publish its result.")
        refused("recoverWrite", checking)
        refused("recoverWrite", current, "badCall", confirmed: false)
        refused("recoverWrite", current, project: ProjectStates.menuID)
        refused("finishManualWrite", current)
        XCTAssertTrue(fixture.retired.isEmpty)
        XCTAssertEqual(try fixture.text, "<h1>暖色</h1>")
    }

    func testLoadingTicketNeverBecomesAConfirmation() async throws {
        let loading = try XCTUnwrap(panel.content(fixture.id, key: ""))
        let ready = try await shown()
        XCTAssertNotEqual(loading.ticket, ready.ticket)
        refused("recoverWrite", loading)
        XCTAssertTrue(fixture.retired.isEmpty)
    }

    func testRepaintingDoesNotRehashTheTreeButRefreshAndReplacementDo() async throws {
        let first = try await shown()
        let original = try Data(contentsOf: fixture.snapshot)
        try Data().write(to: fixture.snapshot)
        for _ in 0..<5 { XCTAssertEqual(panel.content(fixture.id, key: ""), first) }
        XCTAssertEqual(redraws, 1)
        try invoke("checkWrite", first)
        let damaged = try await shown()
        XCTAssertNotEqual(first.ticket, damaged.ticket)
        XCTAssertFalse(damaged.canRecover)
        XCTAssertTrue(damaged.canFinishManually)
        refused("recoverWrite", first)
        try original.write(to: fixture.snapshot)
        try replaceIdentically()
        let current = try await shown()
        XCTAssertNotEqual(current.ticket, damaged.ticket)
        XCTAssertTrue(current.canRecover)
        XCTAssertFalse(current.canFinishManually)
        refused("finishManualWrite", damaged)
        XCTAssertTrue(fixture.retired.isEmpty)
    }

    private func replaceIdentically() throws {
        let previous = bench.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: fixture.journal, to: previous)
        try Data(contentsOf: previous).write(to: fixture.journal)
    }

    func testAConfirmingOwnerCannotRestoreAReplacementOrSilentlyAcceptLaterEdits() async throws {
        let seen = try await shown()
        try replaceIdentically()
        refused("recoverWrite", seen)
        let next = try await shown()
        XCTAssertNotEqual(next.ticket, seen.ticket)
        try Data("user edit".utf8).write(to: fixture.original)
        refused("recoverWrite", next, "failed")
        let problem = try await shown()
        XCTAssertNotNil(problem.problem)
        XCTAssertTrue(problem.canFinishManually)
        XCTAssertTrue(problem.canRecover)
        XCTAssertEqual(try fixture.text, "user edit")
        XCTAssertTrue(fixture.retired.isEmpty)
        try invoke("checkWrite", problem)
        let fresh = try await shown()
        XCTAssertNil(fresh.problem)
        XCTAssertFalse(fresh.canFinishManually)
        refused("finishManualWrite", problem)
    }

    func testAfterCleanupFailureFirstRedrawExplainsItAndRetryLeavesLaterEdits() async throws {
        let first = try await shown(), other = try await shown("board")
        fixture.rejectJournal = true
        refused("recoverWrite", first, "failed")
        let retry = try await shown()
        XCTAssertNotNil(retry.problem)
        XCTAssertTrue(retry.canFinishManually)
        XCTAssertTrue(retry.canRecover)
        XCTAssertTrue(retry.cleanupOnly)
        XCTAssertEqual(try fixture.notice.manualAction, .archiveOnly)
        XCTAssertEqual(try fixture.text, "<h1>舊</h1>")
        refused("recoverWrite", first)
        refused("recoverWrite", other)
        try invoke("checkWrite", retry)
        let refreshed = try await shown()
        XCTAssertNil(refreshed.problem)
        XCTAssertTrue(refreshed.cleanupOnly)
        XCTAssertFalse(refreshed.canFinishManually)
        try Data("later edit".utf8).write(to: fixture.original)
        fixture.rejectJournal = false
        try invoke("recoverWrite", refreshed)
        XCTAssertEqual(try fixture.text, "later edit")
        XCTAssertNil(panel.content(fixture.id, key: ""))
        XCTAssertNil(panel.content(fixture.id, key: "board"))
        XCTAssertEqual(fixture.retired.count, 2)
    }

    func testChangedSnapshotInvalidatesConfirmationAndRequiresManualReview() async throws {
        let automatic = try await shown()
        try Data().write(to: fixture.snapshot)
        refused("recoverWrite", automatic, "failed")
        let manual = try await shown()
        XCTAssertFalse(manual.canRecover)
        XCTAssertTrue(manual.canFinishManually)
        XCTAssertNotNil(manual.problem)
        XCTAssertEqual(try fixture.text, "<h1>暖色</h1>")
        XCTAssertTrue(fixture.retired.isEmpty)
    }

    func testLegacyRecordRequiresExplicitManualConfirmationAndExactBytes() async throws {
        let legacy = try JSONSerialization.data(withJSONObject: ["destination": bench.site.path, "edits": [["path": "index.html"]]])
        try legacy.write(to: fixture.journal)
        let first = try await shown()
        XCTAssertFalse(first.canRecover)
        XCTAssertFalse(first.cleanupOnly)
        XCTAssertTrue(first.canFinishManually)
        refused("finishManualWrite", first, "badCall", confirmed: false)
        refused("recoverWrite", first)
        try (legacy + Data("\n".utf8)).write(to: fixture.journal)
        refused("finishManualWrite", first)
        XCTAssertTrue(fixture.retired.isEmpty)
        let current = try await shown()
        try invoke("finishManualWrite", current)
        XCTAssertEqual(fixture.retired.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.stage.appendingPathComponent("unverified-write").path))
        XCTAssertEqual(try fixture.text, "<h1>暖色</h1>")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.stage.appendingPathComponent("work/index.html").path))
        XCTAssertNil(panel.content(fixture.id, key: ""))
    }

    func testProjectReplacementCannotBeRestoredEvenIfItsFilesMatch() async throws {
        let first = try await shown()
        let held = bench.root.appendingPathComponent("held")
        try FileManager.default.moveItem(at: bench.site, to: held)
        try FileManager.default.copyItem(at: held, to: bench.site)
        refused("recoverWrite", first, "failed")
        let changed = try await shown()
        XCTAssertFalse(changed.canRecover)
        XCTAssertTrue(changed.canFinishManually)
        XCTAssertTrue(fixture.retired.isEmpty)
        XCTAssertEqual(try fixture.text, "<h1>暖色</h1>")
    }

    func testUnlistedRoundAndFailedScanNeverLookLikeClearProjects() async throws {
        let missing = fixture.stage.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: fixture.stage, to: missing)
        let unlisted = try await shown()
        XCTAssertNil(unlisted.number)
        XCTAssertFalse(unlisted.canRecover)
        XCTAssertTrue(unlisted.canFinishManually)
        let rounds = missing.deletingLastPathComponent()
        try FileManager.default.moveItem(at: rounds, to: bench.root.appendingPathComponent("held"))
        try Data().write(to: URL(fileURLWithPath: rounds.path, isDirectory: false))
        let failure = try await shown()
        XCTAssertFalse(failure.canRecover)
        XCTAssertFalse(failure.canFinishManually)
        try await bench.sample("project-write-unreadable", waitForWriteCheck: true)
        bench.host.state.archive.settings.language = .english
        try await bench.sample("project-write-unreadable-english", waitForWriteCheck: true)
        XCTAssertFalse(failure.cleanupOnly)
        XCTAssertNil(failure.number)
        refused("finishManualWrite", failure)
        refused("recoverWrite", failure)
        try await bench.open(bench.key)
        try await bench.wait("failure shown") { self.bench.object("writeRecovery")["checking"] as? Bool == false }
        XCTAssertEqual(bench.list("projects").first?["hasPendingWrite"] as? Bool, true)
        XCTAssertNil(bench.value("acceptance"))
        XCTAssertTrue(fixture.retired.isEmpty)
    }

    func testUnavailableStorageAndBusyRoomRefuseBothActions() async throws {
        for name in ["recoverWrite", "finishManualWrite"] {
            if name == "finishManualWrite" { try Data("{}".utf8).write(to: fixture.journal) }
            let current = try await shown()
            bench.host.state.storageAvailable = false
            refused(name, current, "notSaving")
            bench.host.state.storageAvailable = true
            bench.host.activity.flowRunning = true
            refused(name, current, "running")
            bench.host.activity.flowRunning = false
            bench.host.activity.roomRunning = true
            refused(name, current, "talking")
            bench.host.activity.roomRunning = false
            XCTAssertTrue(fixture.retired.isEmpty)
            XCTAssertEqual(try fixture.text, "<h1>暖色</h1>")
        }
    }
}
