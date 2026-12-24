import Foundation
import XCTest
@testable import AIROOMCore

/// A suspended call lets the tests order partial frames, terminal output and late callbacks.
final class PausedStreamRunner: CLITaskRunning {
    struct Call {
        let update: (String) -> Void
        let workspace: String
        let result: CheckedContinuation<CLIRunResult, Error>
    }
    private let lock = NSLock()
    private var current: Call?
    var call: Call? { lock.withLock { current } }

    func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
    func reserve(_ id: UUID) {}
    func cancel(id: UUID) -> Bool { false }
    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings,
                     fallbackWorkspace: URL, access: ExecutionAccess, options: CLIRunOptions,
                     onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        try await withCheckedThrowingContinuation { result in
            lock.withLock { current = Call(update: onUpdate, workspace: settings.workspacePath, result: result) }
        }
    }

    func finish(_ text: String? = nil) {
        let pending = lock.withLock {
            defer { current = nil }
            return current
        }
        if let text { pending?.result.resume(returning: CLIRunResult(text: text)) }
        else { pending?.result.resume(throwing: NativeCLIError.processFailed("offline")) }
    }
}

@MainActor
final class StreamOutputCompatibilityTests: XCTestCase {
    private var root: URL!
    private var state: SealedState!
    private let runner = PausedStreamRunner()
    private let activity = ActivityState()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-stream-\(UUID())", isDirectory: true)
        let source = root.appendingPathComponent("original")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("Before".utf8).write(to: source.appendingPathComponent("notes.txt"))
        let project = ProjectRecord(title: "Tea", originalFolder: source.path, task: "Write notes")
        let archive = SavedState(conversations: [Conversation(agent: .claude)], projects: [project])
        state = try SealedState(archive, root: root.appendingPathComponent("state"))
    }

    override func tearDown() async throws {
        runner.finish()
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw StreamTimeout.waitingForCall }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private enum StreamTimeout: Error { case waitingForCall }

    private func pending() async throws -> PausedStreamRunner.Call {
        try await waitFor { runner.call != nil }
        return try XCTUnwrap(runner.call)
    }

    private func desk() throws -> DeskEngine {
        let workspace = try DeskWorkspace(root: root.appendingPathComponent("desk"), trashSnapshot: { $0 })
        return DeskEngine(state: state, services: DeskServices(runner: runner, workspace: root, activity: activity), deskWorkspace: workspace)
    }

    private func project() -> LegacyProjectEngine {
        LegacyProjectEngine(state: state, services: LegacyProjectServices(runner: runner, activity: activity))
    }

    private func beginReview(_ engine: LegacyProjectEngine) async throws -> PausedStreamRunner.Call {
        let id = state.archive.projects[0].id
        engine.startProject(id: id)
        let work = try await pending()
        let file = URL(fileURLWithPath: work.workspace).appendingPathComponent("notes.txt")
        try Data("After".utf8).write(to: file)
        runner.finish(String(repeating: "Project result ", count: 8))
        try await waitFor { !engine.isRunning }
        XCTAssertEqual(state.archive.projects[0].phase, .reviewing)
        engine.reviewProjectWithClaude(id: id)
        return try await pending()
    }

    func testDeskLanguageChangeDoesNotHideTheFirstFrameOrTurnRealTextIntoAPlaceholder() async throws {
        let engine = try desk()
        XCTAssertTrue(engine.submit("Tea", attachments: [], to: .claude))
        let call = try await pending()
        func reply() -> String? { engine.activeTopic(for: .claude)?.messages.last?.body }
        let original = try XCTUnwrap(reply())
        state.archive.settings.language = .english
        call.update("")
        await Task { @MainActor in }.value
        XCTAssertEqual(reply(), original)
        call.update("A")
        await Task { @MainActor in }.value
        XCTAssertEqual(reply(), "A")
        state.archive.settings.language = .zhTW
        call.update(original)
        await Task { @MainActor in }.value
        call.update("B")
        await Task { @MainActor in }.value
        XCTAssertEqual(reply(), original)
        runner.finish("Done")
        try await waitFor { activity.isDeskIdle(.claude) }
        XCTAssertEqual(reply(), "Done")
    }

    func testTaskKeepsShortSuccessAndIgnoresProgressDuringTheNextReview() async throws {
        let engine = project()
        let id = state.archive.projects[0].id
        engine.startProject(id: id)
        let work = try await pending()
        try Data("After".utf8).write(to: URL(fileURLWithPath: work.workspace).appendingPathComponent("notes.txt"))
        work.update("A")
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].report, "A")
        work.update("A much longer intermediate report")
        await Task { @MainActor in }.value
        runner.finish("OK")
        try await waitFor { !engine.isRunning }
        XCTAssertEqual(state.archive.projects[0].report, "OK")
        XCTAssertEqual(state.archive.projects[0].phase, .reviewing)
        engine.reviewProjectWithClaude(id: id)
        let review = try await pending()
        work.update(String(repeating: "late task ", count: 50))
        review.update("Review in progress")
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].report, "OK")
        XCTAssertEqual(state.archive.projects[0].reviewNotes, "Review in progress")
        runner.finish("好")
        try await waitFor { !engine.isRunning }
        review.update(String(repeating: "late review ", count: 50))
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].reviewNotes, "好")
        let saved = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state.archive))
        XCTAssertEqual(saved.projects.first?.report, "OK")
        XCTAssertEqual(saved.projects.first?.reviewNotes, "好")
    }

    func testReportFailurePrefixFromAModelDoesNotBypassProgressOrdering() async throws {
        let engine = project()
        engine.startProject(id: state.archive.projects[0].id)
        let call = try await pending()
        let frame = String(repeating: "progress", count: 12)
        call.update(frame)
        try await waitFor { state.archive.projects[0].report == frame }
        call.update("任務中斷／失敗，結果未確認")
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].report, frame)
        runner.finish("done")
        try await waitFor { !engine.isRunning }
        XCTAssertEqual(state.archive.projects[0].report, "done")
    }

    func testReviewLiteralIsARealFrameAndLateProgressCannotReplaceAnError() async throws {
        let engine = project()
        let review = try await beginReview(engine)
        let original = try XCTUnwrap(state.archive.projects[0].reviewNotes)
        state.archive.settings.language = .english
        review.update("A")
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].reviewNotes, "A")
        state.archive.settings.language = .zhTW
        review.update(original)
        await Task { @MainActor in }.value
        review.update("x")
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].reviewNotes, original)
        runner.finish()
        try await waitFor { !engine.isRunning }
        let error = try XCTUnwrap(state.archive.projects[0].reviewNotes)
        XCTAssertTrue(error.contains("offline"))
        review.update(String(repeating: "old review ", count: 30))
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].reviewNotes, error)
    }

    func testMinutesAllowOneCharacterAndNeverReinterpretALiteralRunningFrame() async throws {
        let meeting = TeamRoom(title: "Tea", participants: [.claude], lounge: LoungeState(style: .meeting))
        state.archive.rooms = [meeting]
        let engine = LoungeRoomEngine(state: state, services: LoungeRoomServices(runner: runner, workspace: root, activity: activity))
        engine.writeMinutes(by: .claude, in: meeting.id)
        let call = try await pending()
        func reply() -> String? { state.archive.rooms.first?.entries.last?.body }
        call.update("A")
        await Task { @MainActor in }.value
        XCTAssertEqual(reply(), "A")
        call.update("執行中……")
        await Task { @MainActor in }.value
        call.update("B")
        await Task { @MainActor in }.value
        XCTAssertEqual(reply(), "執行中……")
        runner.finish("OK")
        try await waitFor { !activity.roomRunning }
        XCTAssertEqual(reply(), "OK")
    }

    func testDeskAcceptsFirstShortFrameRejectsRegressionsAndUsesFinalText() async throws {
        state.archive.settings.language = .english
        let engine = try desk()
        XCTAssertTrue(engine.submit("Tea", attachments: [], to: .claude))
        let call = try await pending()
        func reply() -> String? { engine.activeTopic(for: .claude)?.messages.last?.body }
        XCTAssertEqual(reply(), "Running… If interrupted, verify the result manually.")
        call.update("🍵")
        try await waitFor { reply() == "🍵" }
        call.update("new frame")
        try await waitFor { reply() == "new frame" }
        call.update("old")
        await Task { @MainActor in }.value
        XCTAssertEqual(reply(), "new frame")
        runner.finish("OK")
        try await waitFor { activity.isDeskIdle(.claude) }
        XCTAssertEqual(reply(), "OK")
        call.update("late callback")
        await Task { @MainActor in }.value
        XCTAssertEqual(reply(), "OK")
    }

    func testMinutesKeepOrderedFramesAndCloseEvenWhenTheResultIsShort() async throws {
        let meeting = TeamRoom(title: "Tea", participants: [.claude], lounge: LoungeState(style: .meeting))
        state.archive.rooms = [meeting]
        let engine = LoungeRoomEngine(state: state, services: LoungeRoomServices(runner: runner, workspace: root, activity: activity))
        engine.writeMinutes(by: .claude, in: meeting.id)
        let call = try await pending()
        func last() -> RoomEntry? { state.archive.rooms.first?.entries.last }
        XCTAssertEqual(last()?.body, "正在整理會議紀要……")
        call.update("A longer meeting summary")
        try await waitFor { last()?.body == "A longer meeting summary" }
        call.update("old")
        await Task { @MainActor in }.value
        XCTAssertEqual(last()?.body, "A longer meeting summary")
        runner.finish("短")
        try await waitFor { !activity.roomRunning }
        call.update("A very long and very late meeting summary")
        await Task { @MainActor in }.value
        XCTAssertEqual(last()?.delivery, .completed)
        XCTAssertEqual(last()?.body, "短")
    }

    func testLegacyTaskFailureReplacesLongProgressInBothLanguages() async throws {
        let engine = project()
        for language in [InterfaceLanguage.zhTW, .english] {
            state.archive.settings.language = language
            engine.startProject(id: state.archive.projects[0].id)
            let call = try await pending()
            XCTAssertEqual(state.archive.projects[0].report, language == .english
                ? "Running in the working copy. Original files are unchanged." : "正在副本中執行，尚未觸碰原資料夾。")
            let frame = String(repeating: "long frame ", count: 50)
            call.update(frame)
            try await waitFor { state.archive.projects[0].report == frame }
            runner.finish()
            try await waitFor { !engine.isRunning }
            let result = state.archive.projects[0]
            XCTAssertEqual(result.phase, .failed)
            XCTAssertTrue(result.report.hasPrefix(language == .english
                ? "Task interrupted / failed; result unconfirmed: " : "任務中斷／失敗，結果未確認: "))
            XCTAssertTrue(result.report.contains("offline"))
        }
    }

    func testLegacyReviewKeepsTheLongestFrameAndAllowsShorterFailure() async throws {
        let engine = project()
        state.archive.settings.language = .english
        let review = try await beginReview(engine)
        XCTAssertEqual(state.archive.projects[0].reviewNotes, "Reviewing…")
        review.update("A")
        try await waitFor { state.archive.projects[0].reviewNotes == "A" }
        let long = String(repeating: "progress", count: 60)
        review.update(long)
        try await waitFor { state.archive.projects[0].reviewNotes == long }
        review.update("old")
        await Task { @MainActor in }.value
        XCTAssertEqual(state.archive.projects[0].reviewNotes, long)
        runner.finish()
        try await waitFor { !engine.isRunning }
        XCTAssertTrue(state.archive.projects[0].reviewNotes?.contains("offline") == true)
    }
}
