import Foundation
import XCTest
@testable import AIROOMCore

/// A CLI runner that only answers model-list questions, with canned answers.
final class CatalogRunner: CLIRunning, @unchecked Sendable {
    struct Failure: Error {}
    var answers: [Executor: Result<[ModelChoice], Error>] = [:]
    // A refresh asks several CLIs at once, each on its own thread.
    private let lock = NSLock()
    private var record: [Executor] = []
    var asked: [Executor] { lock.withLock { record } }

    var observer: (@Sendable (MemberID, CallEvent) -> Void)?
    func setDefaults(_ agent: MemberID, executor: Executor?, model: String, effort: String) {}
    func executor(for agent: MemberID) -> Executor { .claude }
    func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
    func reserve(_ id: UUID) {}
    func cancel(id: UUID) -> Bool { false }
    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings, fallbackWorkspace: URL,
                     access: ExecutionAccess, options: CLIRunOptions,
                     onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult { throw Failure() }

    private func answer(_ executor: Executor) throws -> [ModelChoice] {
        lock.withLock { record.append(executor) }
        return try (answers[executor] ?? .success([])).get()
    }
    func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { try answer(.claude) }
    func codexModels(settings: NativeSettings) async throws -> [ModelChoice] { try answer(.codex) }
    func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] {
        try answer(.antigravity)
    }
}

@MainActor
final class ModelCatalogLoaderTests: XCTestCase {
    private let gpt = ModelChoice(id: "gpt-x", title: "GPT X", efforts: ["high"], isDefault: true)
    private let older = ModelChoice(id: "gpt-old", title: "GPT Old", efforts: [])

    private func settle(_ loader: ModelCatalogLoader) async {
        for _ in 0..<1_000 where !loader.loading.isEmpty { await Task.yield() }
        XCTAssertTrue(loader.loading.isEmpty, "every CLI answered")
    }

    func testUnavailableProgramDoesNotQueryAnotherCatalog() async {
        let runner = CatalogRunner()
        let loader = ModelCatalogLoader(runner: runner)
        loader.refresh([.unavailable], settings: NativeSettings())
        await settle(loader)
        XCTAssertTrue(runner.asked.isEmpty)
        XCTAssertTrue(loader.choices(for: .unavailable).isEmpty)
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        XCTAssertEqual(runner.asked, [.codex])
    }

    func testEachCLIIsAskedOnceAndItsAnswerKept() async {
        let runner = CatalogRunner()
        runner.answers[.codex] = .success([gpt])
        let loader = ModelCatalogLoader(runner: runner)
        var changes = 0
        loader.onChange = { changes += 1 }
        loader.refresh([.codex, .deepseek, .zcode], settings: NativeSettings())
        loader.refresh([.codex], settings: NativeSettings())
        XCTAssertEqual(loader.loading, [.codex], "DeepSeek and ZCode have fixed lists")
        await settle(loader)
        XCTAssertEqual(runner.asked, [.codex], "a CLI being asked is not asked again")
        XCTAssertEqual(loader.choices(for: .codex), [gpt])
        XCTAssertGreaterThanOrEqual(changes, 3, "loading on, the list, loading off")
    }

    func testAFailedOrEmptyAnswerKeepsThePreviousList() async {
        let runner = CatalogRunner()
        runner.answers[.codex] = .success([older])
        let loader = ModelCatalogLoader(runner: runner)
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        runner.answers[.codex] = .failure(CatalogRunner.Failure())
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        runner.answers[.codex] = .success([])
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        XCTAssertEqual(loader.choices(for: .codex), [older])
    }

    func testClaudeFallsBackToItsAliasesAndDeepSeekHasAFixedList() {
        let loader = ModelCatalogLoader(runner: CatalogRunner())
        XCTAssertEqual(loader.choices(for: .claude), ModelCatalog.claude)
        XCTAssertEqual(loader.choices(for: .deepseek), DeepSeekHarness.models)
        XCTAssertTrue(loader.choices(for: .codex).isEmpty, "Codex has no built-in list")
    }
}
