import Foundation
import XCTest
@testable import AIROOMCore

final class SavedProgramTests: XCTestCase {
    private func decoded<T: Codable>(_ value: T, program: Any) throws -> T {
        let data = try JSONEncoder().encode(value)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["executor"] = program
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func name<T: Encodable>(_ value: T) throws -> NSObject? {
        let data = try JSONEncoder().encode(value)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return object["executor"] as? NSObject
    }

    private func mixed(_ program: Any) throws -> SavedState {
        let a = FlowQuotaWait(agent: .claude, stage: "first", message: "A", executor: .claude)
        let b = FlowQuotaWait(agent: .codex, stage: "second", message: "B", executor: .codex)
        var state = SavedState()
        state.commandQuotaWaits = [a, b]
        var project = ProjectFlow(title: "existing", folder: "/fixture", members: [.claude, .codex])
        project.quotaWaits = [a, b]
        state.projectFlows = [project]
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        var waits = try XCTUnwrap(object["commandQuotaWaits"] as? [[String: Any]])
        waits[0]["executor"] = program
        object["commandQuotaWaits"] = waits
        var projects = try XCTUnwrap(object["projectFlows"] as? [[String: Any]])
        projects[0]["quotaWaits"] = waits
        object["projectFlows"] = projects
        return try JSONDecoder().decode(SavedState.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testMixedCommandAndProjectWaitsSurviveStoreReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let state = try mixed("Future service 8")
        try store.save(state)
        let reopened = try store.load()
        for waits in [reopened.commandQuotaWaits, try XCTUnwrap(reopened.projectFlows.first).quotaWaits] {
            XCTAssertEqual(waits.count, 2)
            XCTAssertEqual(waits.map(\.executor), [.unavailable, .codex])
            XCTAssertEqual(waits.map(\.message), ["A", "B"])
            XCTAssertEqual(try name(XCTUnwrap(waits.first)), "Future service 8" as NSString)
        }
    }

    func testMalformedSelectionsStayInactiveAndKeepTheirValues() throws {
        let inputs: [NSObject] = [NSNumber(value: 23), NSNumber(value: false), ["name": "bad"] as NSDictionary,
                                  ["unknown", 42] as NSArray]
        for input in inputs {
            var saved = try mixed(input)
            let card = try decoded(MemberCard(agent: .codex), program: input)
            saved.members = [card]
            let reopened = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(saved))
            let last = try XCTUnwrap(reopened.members.last)
            XCTAssertFalse(last.enabled)
            XCTAssertEqual(last.executor, .unavailable)
            XCTAssertEqual(try name(last), input)
            XCTAssertEqual(try name(last.resetCard()), input)
            XCTAssertEqual(reopened.commandQuotaWaits.map(\.executor), [.unavailable, .codex])
            XCTAssertEqual(try name(XCTUnwrap(reopened.commandQuotaWaits.first)), input)
            let project = try XCTUnwrap(reopened.projectFlows.first)
            XCTAssertEqual(try name(XCTUnwrap(project.quotaWaits.first)), input)
        }
    }

    @MainActor
    func testAnUnknownWaitDoesNotMoveToTheNewProgramOrEraseAnotherWait() async throws {
        let state = InMemoryState()
        state.archive = try mixed("Future A")
        let waits = CommandQuotaWaits(state: state, quotas: AccountQuotas(state: state, reader: CountingQuotaReader()),
                                      notify: { _ in })
        XCTAssertNil(waits.refreshAvailability(.claude))
        XCTAssertNotNil(waits.unavailable(.codex))
        waits.record(.claude, executor: .claude, message: "usage limit|4102444800")
        XCTAssertEqual(state.archive.commandQuotaWaits.map(\.executor), [.unavailable, .codex, .claude])
        XCTAssertEqual(try name(XCTUnwrap(state.archive.commandQuotaWaits.first)), "Future A" as NSString)
    }

    func testUnrepresentableNumberCannotDiscardTheArchive() throws {
        let state = try mixed("oversized")
        let text = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        let data = Data(text.replacingOccurrences(of: #""oversized""#, with: "1e999").utf8)
        let initial = try JSONDecoder().decode(SavedState.self, from: data)
        let loaded = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(initial))
        XCTAssertEqual(loaded.commandQuotaWaits.map(\.executor), [.unavailable, .codex])
        XCTAssertEqual(loaded.projectFlows.first?.quotaWaits.map(\.executor), [.unavailable, .codex])
    }

    func testExplicitNullIsNotALegacyMemberWithoutASelection() throws {
        let card = try decoded(MemberCard(agent: .codex), program: NSNull())
        XCTAssertFalse(card.enabled)
        XCTAssertEqual(card.executor, .unavailable)
        XCTAssertEqual(try name(card), NSNull())
    }

    @MainActor
    func testDifferentUnknownAccountsCannotReplaceOneAnother() async throws {
        let state = InMemoryState()
        state.archive = try mixed("Future A")
        let other = try decoded(try XCTUnwrap(state.archive.commandQuotaWaits.last), program: "Future B")
        state.archive.commandQuotaWaits.append(other)
        state.archive.members = [try decoded(MemberCard(agent: .claude), program: "Future B")]
        let waits = CommandQuotaWaits(state: state, quotas: AccountQuotas(state: state, reader: CountingQuotaReader()),
                                      notify: { _ in XCTFail("No new wait for a placeholder") })
        XCTAssertNil(waits.refreshAvailability(.claude))
        waits.record(.claude, executor: .unavailable, message: "usage limit|4102444800")
        XCTAssertEqual(state.archive.commandQuotaWaits.map(\.executorName), ["Future A", "Codex", "Future B"])
        state.archive.commandQuotaWaits[0].executor = .unavailable
        XCTAssertEqual(state.archive.commandQuotaWaits[0].executorName, "Future A")
    }

    @MainActor
    func testRunnerRetainsOriginalNameForExistingWorkWithoutLaunching() async throws {
        let runner = CLIProcessRunner(executors: CLIExecutors(
            codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()),
            zcode: ZCodeCLI(inspector: UnexpectedInspector()), resolve: { _, _ in
                XCTFail("An unavailable selection must not be resolved")
                throw NativeCLIError.invalidPrompt
            }))
        let card = try decoded(MemberCard(agent: .codex), program: "Next engine")
        MemberDefaults.apply(SavedState(members: [card]), to: runner)
        runner.setDefaults(.codex, model: "fixture", effort: "")
        for language in [InterfaceLanguage.zhTW, .english] {
            do {
                _ = try await runner.runDetailed(agent: .codex, prompt: "test", settings: NativeSettings(language: language),
                                                 fallbackWorkspace: FileManager.default.temporaryDirectory, onUpdate: { _ in })
                XCTFail("No executable should run")
            } catch let error as UnavailableProgramError {
                XCTAssertEqual(error.name, "Next engine")
                XCTAssertEqual(error.localizedDescription, card.unavailableNotice(in: language))
                XCTAssertTrue(error.localizedDescription.contains("Next engine"))
                XCTAssertFalse(error.localizedDescription.contains("codex-cli"))
            }
        }
    }

    func testOldWaitWithoutAProgramKeepsLegacyLookup() throws {
        let wait = FlowQuotaWait(agent: .codex, stage: "before", message: "base")
        XCTAssertNil(try name(wait))
        XCTAssertNil(try JSONDecoder().decode(FlowQuotaWait.self, from: JSONEncoder().encode(wait)).executor)
    }
}
