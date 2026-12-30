import AppKit
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class MissingRoundConfirmationTests: XCTestCase {
    private final class Press: NSObject {
        var titles: [String] = []
        @MainActor @objc func pressed(_ sender: NSButton) { titles.append(sender.title) }
    }

    private func project(open: Bool = false, confirm: @escaping @MainActor (MissingRoundCopy, InterfaceLanguage) -> MissingRoundCopy.Choice?)
    throws -> (ProjectFlowStore, ProjectFlow) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-reopen-\(UUID())")
        let folder = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try Data("Unverified".utf8).write(to: folder.appendingPathComponent("sample.txt"))
        let runner = FakeCLIRunner([:])
        let storage = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        let status = WorkbenchStatus()
        let state = ArchiveStore(persistence: storage, runner: runner, status: status)
        var flow = ProjectFlow(title: "Fixture", folder: folder.path, members: [.claude, .codex])
        var round = FlowRound(key: "one", title: "Check", goal: "Test")
        round.changes = [FileChange(path: "sample.txt", kind: .modified)]
        round.status = .awaitingAcceptance
        var task = FlowTask(key: "task", roundKey: round.key, title: "Edit", member: .codex, goal: "Edit")
        task.status = open ? .pending : .done
        flow.step = .acceptance
        flow.lead = .claude
        flow.plan = FlowPlan(objective: "Test", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        var saved = SavedState(settings: NativeSettings(language: .zhTW))
        saved.projectFlows = [flow]
        state.acceptLoadedState(saved)
        let activity = AgentActivity()
        let quotas = AccountQuotaStore(archiveStore: state, reader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let workspace = root.appendingPathComponent("workspace")
        let lounge = LoungeStore(archiveStore: state, activity: activity, status: status, runner: runner, workspace: workspace)
        let session = ProjectSession(state: state.state, runner: runner, workspace: workspace, activity: activity.state,
                                     quotas: quotas.accounts, lounge: lounge.session, report: { _ in }, progress: { _ in }, notify: { _ in })
        let store = ProjectFlowStore(archiveStore: state, activity: activity, status: status, session: session,
                                     quotas: quotas, lounge: lounge.session, confirmMissing: confirm)
        return (store, flow)
    }

    func testReturnAndAdditionalTaskKeepDraftsWhenTheOwnerCancels() throws {
        var prompts: [MissingRoundCopy] = []
        let (store, flow) = try project { prompt, _ in prompts.append(prompt); return nil }
        XCTAssertFalse(store.returnRound(flow.id, opinion: "Try again"))
        XCTAssertFalse(store.addFlowTask(flow.id, member: .codex, goal: "Another edit"))
        XCTAssertEqual(prompts.count, 2)
        XCTAssertEqual(store.flows, [flow])
        let prompt = try XCTUnwrap(prompts.first)
        for language in [InterfaceLanguage.zhTW, .english] {
            let window = MissingRoundConfirmation.alert(prompt, language)
            XCTAssertEqual(window.buttons.map(\.title), language == .english
                           ? ["Cancel", "Run tasks again", "Use current folder"] : ["取消", "重跑本輪任務", "沿用目前資料夾"])
            XCTAssertTrue(window.informativeText.contains(flow.folder))
            XCTAssertTrue(window.informativeText.contains("sample.txt"))
            XCTAssertTrue(window.informativeText.contains(language == .english ? "could not be verified" : "無法確認"))
            XCTAssertNil(window.window.defaultButtonCell)
            XCTAssertEqual(window.buttons.first?.keyEquivalent, "\u{1b}")
            let presses = Press()
            for button in window.buttons {
                button.target = presses
                button.action = #selector(Press.pressed(_:))
            }
            for (key, code) in [("\u{1b}", UInt16(53)), ("\r", UInt16(36)), ("\u{3}", UInt16(76))] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 76 ? .numericPad : [], timestamp: 0,
                                                          windowNumber: window.window.windowNumber, context: nil,
                                                          characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                presses.titles = []
                if !window.window.performKeyEquivalent(with: event) { window.window.sendEvent(event) }
                XCTAssertEqual(presses.titles, code == 53 ? [try XCTUnwrap(window.buttons.first?.title)] : [], "Key \(code)")
            }
            window.window.close()
        }
    }

    func testOldPlansWithOpenTasksAskBeforeAcceptingOrResuming() throws {
        var prompts = 0
        let (store, flow) = try project(open: true) { _, _ in prompts += 1; return nil }
        store.acceptRound(flow.id)
        store.resumeFlow(flow.id)
        XCTAssertEqual(prompts, 2)
        XCTAssertEqual(store.flows, [flow])
    }

    func testOnlyTheTwoExplicitResponsesChooseARecoveryAction() {
        XCTAssertNil(MissingRoundConfirmation.choice(for: .alertFirstButtonReturn))
        XCTAssertNil(MissingRoundConfirmation.choice(for: .abort))
        XCTAssertNil(MissingRoundConfirmation.choice(for: .cancel))
        XCTAssertEqual(MissingRoundConfirmation.choice(for: .alertSecondButtonReturn), .repeatTasks)
        XCTAssertEqual(MissingRoundConfirmation.choice(for: .alertThirdButtonReturn), .useCurrentFolder)
    }
}
