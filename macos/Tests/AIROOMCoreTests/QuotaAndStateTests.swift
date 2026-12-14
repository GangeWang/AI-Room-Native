import Foundation
import XCTest
@testable import AIROOMCore

/// A quota reader that answers with an empty, ready sample and counts the questions.
final class CountingQuotaReader: AccountQuotaReading, @unchecked Sendable {
    private let lock = NSLock()
    private var asked = 0
    var queries: Int { lock.withLock { asked } }

    func query(agent: Executor, settings: NativeSettings, timeout: TimeInterval) async -> AccountQuota {
        lock.withLock { asked += 1 }
        return AccountQuota(agent: agent, windows: [])
    }
}

@MainActor
final class QuotaAndStateTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-quota-state-\(UUID())", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testTheSavedStateIsWrittenOnlyAfterLoadingAndReportsWhatChanged() throws {
        let persistence = try LocalStateStore(root: root, protector: BackupTestProtector())
        let state = ArchiveState(persistence: persistence, runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        var changes = 0
        var memberUpdates = 0
        state.onWillChange = { changes += 1 }
        state.onMembersChange = { _ in memberUpdates += 1 }

        state.archive.settings.userName = "Before loading"
        state.persist()
        XCTAssertThrowsError(try state.saveArchive())

        var loaded = SavedState()
        loaded.settings.userName = "Fixture owner"
        state.acceptLoadedState(loaded)
        XCTAssertTrue(state.storageAvailable)
        XCTAssertGreaterThan(memberUpdates, 0, "Accepting a loaded state always applies its members.")
        let applied = memberUpdates
        state.persist()
        XCTAssertEqual(try persistence.load().settings.userName, "Fixture owner")

        let before = changes
        state.archive.members[0].name = "Renamed"
        XCTAssertEqual(changes, before + 1)
        XCTAssertEqual(memberUpdates, applied + 1)
        XCTAssertEqual(state.card(state.archive.members[0].agent)?.name, "Renamed")
        state.storageAvailable = false
        state.archive.settings.userName = "Not written"
        state.persist()
        XCTAssertEqual(try persistence.load().settings.userName, "Fixture owner")
    }

    func testMemoryOnlyEditingNeverWritesAndEndsWhenSavingReturns() throws {
        let persistence = try LocalStateStore(root: root, protector: BackupTestProtector())
        let state = ArchiveState(persistence: persistence, runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        var loaded = SavedState()
        loaded.settings.userName = "Fixture owner"
        state.acceptLoadedState(loaded)
        state.persist()
        let file = root.appendingPathComponent("state.aesgcm")
        let saved = try Data(contentsOf: file)

        state.storageAvailable = false
        XCTAssertFalse(state.canEdit)
        state.memoryOnly = true
        XCTAssertTrue(state.canEdit)
        state.archive.settings.userName = "Only in memory"
        state.persist()
        XCTAssertThrowsError(try state.saveArchive())
        XCTAssertEqual(try Data(contentsOf: file), saved)

        state.storageAvailable = true
        XCTAssertFalse(state.memoryOnly)
        state.memoryOnly = true
        state.acceptLoadedState(loaded)
        XCTAssertFalse(state.memoryOnly)
        XCTAssertTrue(state.canEdit)
    }

    func testAProjectWaitHoldsTheSharedAccountUntilItsResetPasses() async throws {
        var saved = SavedState()
        let first = saved.members[0].agent
        let executor = saved.members[0].executor ?? first.builtInExecutor ?? .claude
        let sharing = saved.members.filter { ($0.executor ?? $0.agent.builtInExecutor) == executor }.map(\.agent)
        let flow = ProjectFlow(title: "Fixture", folder: root.path, members: saved.members.map(\.agent), reviewLevel: .standard)
        saved.projectFlows = [flow]
        let state = try SealedState(saved, root: root)
        let reader = CountingQuotaReader()
        let accounts = AccountQuotas(state: state, reader: reader)
        var notices: [String] = []
        let waits = ProjectQuotaWaits(state: state, quotas: accounts, notify: { title, _ in notices.append(title) })

        let reset = Date().addingTimeInterval(3_600)
        waits.recordWait(flow.id, agent: first, stage: "Fixture stage",
                         message: "Usage limit reached|\(Int(reset.timeIntervalSince1970))")
        XCTAssertEqual(state.archive.projectFlows[0].quotaWaits.count, 1)
        XCTAssertEqual(waits.unavailableMembers(flow.id), Set(sharing))
        XCTAssertEqual(reader.queries, 0, "A reset named in the message needs no quota question.")

        waits.tick(now: reset.addingTimeInterval(-60))
        XCTAssertFalse(state.archive.projectFlows[0].quotaWaits[0].ready)
        waits.tick(now: reset.addingTimeInterval(60))
        XCTAssertTrue(state.archive.projectFlows[0].quotaWaits[0].ready)
        XCTAssertEqual(notices.count, 2)

        waits.clear(flow.id, refreshingAccounts: true)
        XCTAssertTrue(state.archive.projectFlows[0].quotaWaits.isEmpty)
        XCTAssertEqual(accounts.refreshing, [executor])
        for _ in 0..<200 where !accounts.refreshing.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(accounts.samples[executor])
        XCTAssertEqual(reader.queries, 1)
    }

    func testACommandRoomWaitIsClearedOnlyOnceItHasRecovered() throws {
        let saved = SavedState()
        let member = saved.members[0].agent
        let executor = saved.members[0].executor ?? member.builtInExecutor ?? .claude
        let state = try SealedState(saved, root: root)
        let waits = CommandQuotaWaits(state: state, quotas: AccountQuotas(state: state, reader: CountingQuotaReader()),
                                      notify: { _, _ in })
        let reset = Date().addingTimeInterval(3_600)
        waits.record(member, executor: executor, message: "Usage limit reached|\(Int(reset.timeIntervalSince1970))")
        XCTAssertNotNil(waits.unavailable(member))
        XCTAssertNotNil(waits.refreshAvailability(member))
        XCTAssertEqual(state.archive.commandQuotaWaits.count, 1)

        state.archive.commandQuotaWaits[0].resetAt = Date().addingTimeInterval(-1)
        XCTAssertNil(waits.unavailable(member))
        XCTAssertEqual(state.archive.commandQuotaWaits.count, 1)
        XCTAssertNil(waits.refreshAvailability(member))
        XCTAssertTrue(state.archive.commandQuotaWaits.isEmpty)
    }
}
