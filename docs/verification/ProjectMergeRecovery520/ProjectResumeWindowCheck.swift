import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor final class ProjectResumeWindowCheck: XCTestCase {
    private func wait(_ label: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < end else {
                XCTFail("Waiting for \(label)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func find<T: NSView>(_ view: NSView, _ isMatch: (T) -> Bool) -> T? {
        if let found = view as? T, isMatch(found) { return found }
        for sub in view.subviews {
            if let found = find(sub, isMatch) { return found }
        }
        return nil
    }

    private func action(_ label: String, in view: Any) -> AnyObject? {
        let node = view as AnyObject
        if node.accessibilityLabel?() == label, node.isAccessibilityEnabled?() == true { return node }
        for sub in (node.accessibilityChildren?() ?? nil) ?? [] {
            if let result = action(label, in: sub) { return result }
        }
        return nil
    }

    func testResumeTwiceThenAddOneRequirementInTheProjectRoom() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("flow-window-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try Data("Owner".utf8).write(to: source.appendingPathComponent("sample.txt"))
        let disk = try LocalStateStore(root: root.appendingPathComponent("app"), protector: TestStateProtector())
        var flow = ProjectFlow(title: "Resume QA", folder: source.path, members: [.claude, .codex])
        flow.lead = .claude
        flow.step = .executing
        flow.paused = true
        var round = FlowRound(key: "one", title: "Work", goal: "Write")
        round.status = .executing
        var done = FlowTask(key: "done", roundKey: round.key, title: "Prior", member: .claude, goal: "Prior")
        done.status = .done
        var task = FlowTask(key: "edit", roundKey: round.key, title: "Revise", member: .codex, goal: "Edit")
        task.status = .running
        flow.plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [done, task])
        let space = try ProjectWorkspace(root: disk.root, flowID: flow.id)
        let merged = try space.roundFolder(round.id, original: source.path)
        let work = try space.taskFolder(task.id, round: round.id)
        let file = work.appendingPathComponent("second.bin")
        let draft = work.appendingPathComponent("a.txt")
        let partial = merged.appendingPathComponent("a.txt")
        let prior = merged.appendingPathComponent("first.bin")
        for url in [prior, file] {
            try Data([42]).write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 128 * 1024 * 1024)
            try handle.close()
        }
        try Data("pending".utf8).write(to: draft)
        try Data("pending".utf8).write(to: partial)
        let stage = space.tasks.stageDirectory(task.id)
        let edits = [draft, file].map { ["path": $0.lastPathComponent, "before": "", "after": $0.path] }
        try JSONSerialization.data(withJSONObject: ["destination": merged.path, "edits": edits])
            .write(to: stage.appendingPathComponent("write-back.json"))
        try disk.save(SavedState(settings: NativeSettings(language: .zhTW), projectFlows: [flow]))
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "Round ready"))),
            .codex: .init(result: .success(CLIRunResult(text: "Reduced")), waitsForRelease: true)
        ])
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner,
                                   quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        try await wait("host") { model.lifecycle.host.isLoaded }
        let store = model.projectFlow
        store.selectedFlowID = flow.id
        let note = "保留舊成果，縮小新檔 520"
        try await withWorkbenchWindow(size: CGSize(width: 1280, height: 980), content: {
            ProjectRoomView(store: store, legacyProjects: model.legacyProjects).workbenchEnvironment(model)
        }) { window, view in
            @MainActor func press(_ text: String) async throws {
                try await self.wait(text) { self.action(text, in: view) != nil }
                let button = try XCTUnwrap(self.action(text, in: view))
                XCTAssertTrue(button.accessibilityPerformPress?() == true)
                print("PRESSED \(text)")
            }
            for _ in 0..<2 {
                try await press("繼續")
                try await self.wait("paused without dispatch") {
                    !store.flowRunning && store.flows.first?.plan?.tasks.last?.status == .failed
                }
                XCTAssertTrue(runner.requests.isEmpty)
                XCTAssertFalse(fm.fileExists(atPath: partial.path))
                XCTAssertTrue(fm.fileExists(atPath: draft.path))
            }
            let field: NSTextField = try XCTUnwrap(self.find(view) {
                $0.isEditable && $0.placeholderString?.contains("在會議室發言") == true
            })
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText("@\(store.memberName(.codex)) \(note)", replacementRange: NSRange(location: 0, length: 0))
            XCTAssertTrue(window.makeFirstResponder(nil))
            try await Task.sleep(for: .milliseconds(350))
            let label = "補充到他目前的任務"
            if let picker: NSSegmentedControl = self.find(view, { $0.segmentCount == 3 && $0.label(forSegment: 2) == label }) {
                picker.selectedSegment = 2
                XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
                print("PICKED \(label)")
            } else {
                try await press(label)
            }
            try await Task.sleep(for: .milliseconds(150))
            try await press("送出")
            try await self.wait("supplement saved") { store.flows.first?.plan?.tasks.last?.supplements == [note] }
            XCTAssertTrue(runner.requests.isEmpty)
            try await press("繼續")
            try await self.wait("one request") { !runner.requests.isEmpty }
            let request = try XCTUnwrap(runner.requests.first)
            XCTAssertEqual(request.agent, .codex)
            XCTAssertEqual(request.access, .stagedWrite)
            XCTAssertEqual(request.prompt.components(separatedBy: note).count, 2)
            XCTAssertEqual(try Data(contentsOf: draft), Data("pending".utf8))
            XCTAssertFalse(fm.fileExists(atPath: stage.appendingPathComponent("interrupted.json").path))
            XCTAssertEqual(try disk.load().projectFlows.first?.plan?.tasks.last?.status, .fixing)
            try Data("reduced".utf8).write(to: file)
            try Data("new".utf8).write(to: draft)
            runner.release(request.id)
            try await self.wait("acceptance") { !store.flowRunning && store.flows.first?.step == .acceptance }
        }
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        let saved = try XCTUnwrap(try disk.load().projectFlows.first)
        XCTAssertEqual(saved.step, .acceptance)
        XCTAssertEqual(saved.plan?.tasks.map(\.status), [.done, .done])
        XCTAssertEqual(saved.plan?.tasks.last?.supplementsSent, 1)
        XCTAssertEqual(try prior.resourceValues(forKeys: [.fileSizeKey]).fileSize, 128 * 1024 * 1024)
        XCTAssertEqual(try Data(contentsOf: partial), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: merged.appendingPathComponent("second.bin")), Data("reduced".utf8))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: source.path), ["sample.txt"])
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("sample.txt")), Data("Owner".utf8))
        print("RESULT writes=1 note=1 acceptance=true previous=preserved owner=unchanged")
    }
}
