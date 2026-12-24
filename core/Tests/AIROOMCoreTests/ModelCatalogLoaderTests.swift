import Foundation
import XCTest
@testable import AIROOMCore

/// Answers model-list questions with canned lists; it cannot run a member or change a default.
class CatalogAnswers: ModelCatalogQuerying, @unchecked Sendable {
    struct Failure: Error {}
    var answers: [Executor: Result<[ModelChoice], Error>] = [:]
    // A refresh asks several CLIs at once, each on its own thread.
    private let lock = NSLock()
    private var record: [Executor] = []
    var asked: [Executor] { lock.withLock { record } }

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

/// The same answers where a test needs a whole runner; it refuses to run anything.
final class CatalogRunner: CatalogAnswers, CLIRunning, @unchecked Sendable {
    var observer: (@Sendable (MemberID, CallEvent) -> Void)?
    func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String) {}
    func executor(for agent: MemberID) -> Executor { .claude }
    func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
    func reserve(_ id: UUID) {}
    func cancel(id: UUID) -> Bool { false }
    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings, fallbackWorkspace: URL,
                     access: ExecutionAccess, options: CLIRunOptions,
                     onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult { throw Failure() }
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
        let runner = CatalogAnswers()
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
        let runner = CatalogAnswers()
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
        let runner = CatalogAnswers()
        runner.answers[.codex] = .success([older])
        let loader = ModelCatalogLoader(runner: runner)
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        runner.answers[.codex] = .failure(CatalogAnswers.Failure())
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        runner.answers[.codex] = .success([])
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        XCTAssertEqual(loader.choices(for: .codex), [older])
    }

    func testEffortsFollowTheChosenModelThenTheDefaultThenWhatIsKnownOfTheProgram() async {
        let runner = CatalogAnswers()
        runner.answers[.codex] = .success([gpt, older])
        let loader = ModelCatalogLoader(runner: runner)
        loader.refresh([.codex], settings: NativeSettings())
        await settle(loader)
        XCTAssertEqual(loader.options(for: .codex, model: "").efforts, ["high"], "an empty id is the CLI's default model")
        XCTAssertEqual(loader.options(for: .codex, model: "gpt-old").efforts, [], "this model reports none")
        XCTAssertEqual(loader.options(for: .codex, model: "gone").efforts, [])
        XCTAssertEqual(loader.options(for: .claude, model: "haiku").efforts, ["low", "medium", "high"])
        XCTAssertEqual(loader.options(for: .claude, model: "a-later-model").efforts, ModelCatalog.claudeEfforts)
        XCTAssertEqual(loader.options(for: .unavailable, model: "").efforts, [])
    }

    /// ZCode's list is read from its files each time: a picker needs the list and the efforts together.
    func testAPickerReadsZCodesListOnceAndLaterSelectionsReadItAgain() {
        var reads = 0
        let first = ModelChoice(id: "glm-a", title: "GLM A", efforts: ["low"], isDefault: true)
        let second = ModelChoice(id: "glm-b", title: "GLM B", efforts: ["high", "max"])
        let loader = ModelCatalogLoader(runner: CatalogAnswers(), zcodeModels: {
            reads += 1
            return reads < 3 ? [first, second] : [second]
        })
        let options = loader.options(for: .zcode, model: "glm-b")
        XCTAssertEqual(options.choices, [first, second])
        XCTAssertEqual(options.efforts, ["high", "max"])
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(loader.options(for: .zcode, model: "").efforts, ["low"], "the desktop's default model")
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(loader.choices(for: .zcode), [second], "a new file on disk is seen without a refresh")
        _ = loader.options(for: .claude, model: "opus")
        XCTAssertEqual(reads, 3, "other programs never touch ZCode's files")
    }

    func testClaudeFallsBackToItsAliasesAndDeepSeekHasAFixedList() {
        let loader = ModelCatalogLoader(runner: CatalogAnswers())
        XCTAssertEqual(loader.choices(for: .claude), ModelCatalog.claude)
        XCTAssertEqual(loader.choices(for: .deepseek), DeepSeekHarness.models)
        XCTAssertTrue(loader.choices(for: .codex).isEmpty, "Codex has no built-in list")
    }
}
