import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class WorkstationUsageTests: XCTestCase {
    func testExistingArchiveOwnsExecutionAndCountsOneUnsentAttempt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        try store.save(SavedState(conversations: [Conversation(agent: .codex, draft: "fixture")]))
        // Exercise the real attempt / notSent path, stopping before any CLI can launch.
        let selected = CLIProcessRunner(executors: CLIExecutors(
            codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()),
            zcode: ZCodeCLI(inspector: UnexpectedInspector()), resolve: { _, _ in
                throw NativeCLIError.executableMissing("fixture")
            }))
        let state = ArchiveState(persistence: store, runner: selected)
        let other = CatalogRunner()
        let services = WorkstationServices(runner: other, quotaReader: CountingQuotaReader(),
                                           stage: { SilentStage() }, broadcast: RecordingBroadcast())
        let host = WorkstationHost(state: state, activity: ActivityState(), services: services,
                                   composer: nil, startsBackgroundWork: false, outlets: WorkstationOutlets())
        for _ in 0..<500 where !host.isLoaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(host.isLoaded)
        host.installCallObserver()
        XCTAssertNotNil(selected.observer)
        XCTAssertNil(other.observer)
        host.submit(to: .codex)
        for _ in 0..<500 where host.isBusy(.codex) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(host.isBusy(.codex))
        let usage = host.archive.calls.usage(.codex)
        XCTAssertEqual(usage.total, 1)
        XCTAssertEqual(usage.notSent, 1)
        XCTAssertEqual(usage.delivered, 0)
        XCTAssertEqual(host.archive.calls.usage(.claude).total, 0)
    }
}
