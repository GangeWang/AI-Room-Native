import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class ProjectInputFieldTests: XCTestCase {
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func input(_ placeholder: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, field.placeholderString == placeholder { return field }
        for child in view.subviews {
            if let match = input(placeholder, in: child) { return match }
        }
        return nil
    }

    private func button(_ title: String, in element: Any) -> AnyObject? {
        let node = element as AnyObject
        if node.accessibilityLabel?() == title, node.isAccessibilityEnabled?() == true,
           node.accessibilityRole?() == .button { return node }
        for child in (node.accessibilityChildren?() ?? nil) ?? [] {
            if let match = button(title, in: child) { return match }
        }
        return nil
    }

    private func verify(_ step: FlowStep, _ placeholder: String, _ title: String) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-input-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var flow = ProjectFlow(title: "Input", folder: source.path, members: [.claude, .codex])
        flow.lead = .claude
        flow.step = step
        var round = FlowRound(key: "r", title: "Round", goal: "Check")
        round.status = step == .acceptance ? .awaitingAcceptance : .pending
        flow.plan = FlowPlan(objective: "Plan", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [])
        try disk.save(SavedState(settings: NativeSettings(language: .zhTW), projectFlows: [flow]))
        let runner = FakeCLIRunner([:])
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner)
        try await waitFor { model.lifecycle.host.isLoaded }
        let project = try XCTUnwrap(model.projectFlow.flows.first)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_200, height: 980),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0
        let host = NSHostingView(rootView: FlowDetailView(store: model.projectFlow, flow: project).workbenchEnvironment(model))
        window.contentView = host
        window.orderBack(nil)
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(false, forAttribute: attribute); window.close() }
        try await waitFor { self.input(placeholder, in: host) != nil }
        let field = try XCTUnwrap(input(placeholder, in: host))
        let draft = String(repeating: "字", count: 4_000) + "末"
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(window.makeFirstResponder(nil))
        // End editing before pressing the button, including the final deferred binding write.
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(input(placeholder, in: host)?.stringValue == draft)
        try await waitFor { self.button(title, in: host) != nil }
        let submit = try XCTUnwrap(button(title, in: host))
        XCTAssertTrue(submit.accessibilityPerformPress?() == true)
        try await waitFor { model.status.message?.contains("4,000") == true }
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        let after = try XCTUnwrap(input(placeholder, in: host))
        XCTAssertTrue(after.stringValue == draft, title)
        XCTAssertTrue(window.makeFirstResponder(after))
        XCTAssertTrue((after.currentEditor() as? NSTextView)?.string == draft, title)
        XCTAssertEqual(model.projectFlow.flows.first, project)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testPlanAndNextRoundInputsKeepRejectedText() async throws {
        try await verify(.plan, "給第一輪的附言（可留空）", "確認方案，開工")
        try await verify(.plan, "要改一下：寫下要負責人改什麼", "要改一下")
        try await verify(.executing, "附言（可留空）", "按原計劃開始")
        try await verify(.executing, "附言（可留空）", "要求修改方案")
    }

    func testReturnKeepsRejectedText() async throws {
        try await verify(.acceptance, "駁回意見：哪裡要改", "駁回")
    }
}
