import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor final class BatchOneWindowTests: XCTestCase {
    private func wait(_ ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < end else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    func testContinuationInTheRenderedChat() async throws {
        _ = NSApplication.shared
        for language in [InterfaceLanguage.zhTW, .english] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = try LocalStateStore(root: folder, protector: TestStateProtector())
            let last = ChatMessage(role:.assistant, body:"QA first answer", delivery:.completed)
            var topic = Conversation(agent:.codex, messages:[
                ChatMessage(role:.user, body:"QA first question"), last
            ], draft:"QA second question")
            topic.sessionID = "before"
            topic.sessionThrough = last.id
            var state = SavedState(conversations:[topic])
            state.settings.language = language
            try store.save(state)
            let runner = FakeCLIRunner([.codex: .init(result:.success(CLIRunResult(text:"QA second answer",sessionID:"after")),
                                                       waitsForRelease:true,partial:"QA streaming")])
            let model = WorkbenchModel(store:store, startsBackgroundWork:false, runner:runner,
                                       quotaReader:FakeQuotaReader(result: AccountQuota(agent:.claude, windows:[])))
            try await wait { model.lifecycle.host.isLoaded }
            let view = ChatView(agent:.codex, store:model.desk, memberLife:model.memberLife)
            let content = NSHostingView(rootView:view.workbenchEnvironment(model))
            let win = NSWindow(contentRect:CGRect(x:0,y:0,width:950,height:600),styleMask:[.titled],
                               backing:.buffered,defer:false)
            win.isReleasedWhenClosed = false
            defer { win.close() }
            win.contentView = content
            func snap(_ phase:String) async throws {
                let current = try XCTUnwrap(model.desk.activeTopic(for:.codex))
                XCTAssertTrue(model.desk.showsContinuation(for:current))
                XCTAssertEqual(current.canContinueSession,phase != "during")
                for _ in 0..<10 { content.layoutSubtreeIfNeeded();content.displayIfNeeded();try await Task.sleep(for:.milliseconds(34)) }
                let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in:content.bounds))
                content.cacheDisplay(in:content.bounds,to:rep)
                let data = try XCTUnwrap(rep.representation(using:.png,properties:[:]))
                let dest = URL(fileURLWithPath:try XCTUnwrap(ProcessInfo.processInfo.environment["QA_WINDOW_OUT"]))
                try data.write(to:dest.appendingPathComponent((language == .english ? "en-" : "zh-")+phase+".png"))
            }
            try await snap("before")
            model.desk.submit(to:.codex)
            try await wait { model.desk.activeTopic(for:.codex)?.messages.last?.body == "QA streaming" }
            let request = try XCTUnwrap(runner.requests.first)
            XCTAssertEqual(request.options.session?.resumeID, "before")
            try await snap("during")
            runner.release(request.id)
            try await wait { model.desk.activeTopic(for:.codex)?.sessionID == "after" }
            try await snap("after")
            XCTAssertEqual(runner.requests.count,1)
        }
    }
    func testWorkbenchAndAppDelegatePreserveEachUnflushedRoomMessage() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let device = TestStateProtector()
        let store = try LocalStateStore(root:root.appendingPathComponent("source"),protector:device)
        try store.save(SavedState())
        let runner = FakeCLIRunner([:])
        let model = WorkbenchModel(store:store,startsBackgroundWork:false,runner:runner,
                                   quotaReader:FakeQuotaReader(result:AccountQuota(agent:.claude,windows:[])))
        let host = model.lifecycle.host
        try await wait { host.isLoaded }
        let delegate = AppDelegate()
        delegate.workbench = model
        let command = try XCTUnwrap(host.commands.create(title:"QA",goal:"wait",folder:root.path,
                                                         commander:.claude,members:[],budgetLimit:2))
        func has(_ state:SavedState,_ note:String) -> Bool {
            state.commandRooms.rooms.contains { $0.id == command && $0.entries.contains { $0.body == note } }
        }
        let reader = try LocalStateStore(root:root.appendingPathComponent("reader"),protector:device)
        host.commands.send(command,"immediate backup")
        XCTAssertFalse(has(try store.load(),"immediate backup"))
        model.backup()
        let first = try XCTUnwrap(model.backupFiles().first)
        XCTAssertTrue(has(try reader.restore(from:first.url),"immediate backup"))
        host.commands.send(command,"immediate export")
        XCTAssertFalse(has(try store.load(),"immediate export"))
        let dest = root.appendingPathComponent("room.airoomexport")
        XCTAssertTrue(model.exportPortable(to:dest,password:"fixture-only"))
        XCTAssertTrue(has(try reader.openPortable(dest,password:"fixture-only").state,"immediate export"))
        host.commands.send(command,"immediate restore")
        XCTAssertFalse(has(try store.load(),"immediate restore"))
        model.restore(from:first.url)
        let safety = try XCTUnwrap(model.backupFiles().first { $0.beforeRestore })
        XCTAssertTrue(has(try reader.restore(from:safety.url),"immediate restore"))
        XCTAssertFalse(has(try store.load(),"immediate restore"))
        let before = Set(model.backupFiles().map(\.id))
        let incoming = try reader.openPortable(dest,password:"fixture-only")
        host.commands.send(command,"pending-before-import")
        XCTAssertFalse(has(try store.load(),"pending-before-import"))
        model.importPortable(incoming)
        let preserved = try XCTUnwrap(model.backupFiles().first { $0.beforeRestore && !before.contains($0.id) })
        XCTAssertTrue(has(try reader.restore(from:preserved.url),"pending-before-import"))
        XCTAssertFalse(has(try store.load(),"pending-before-import"))
        XCTAssertTrue(has(try store.load(),"immediate export"))
        host.commands.send(command,"immediate quit")
        XCTAssertFalse(has(try store.load(),"immediate quit"))
        XCTAssertEqual(delegate.attemptToQuit(activate:{ XCTFail("Unnecessary activation") },
                                              confirm:{ _,_ in XCTFail("Unnecessary confirmation");return false }),
                       .terminateNow)
        let reopened = try LocalStateStore(root:store.root,protector:device)
        XCTAssertTrue(has(try reopened.load(),"immediate quit"))
        let stateURL = store.root.appendingPathComponent("state.aesgcm")
        // No pending edits. A second quit must not rewrite anything.
        let bad = Data("private test only".utf8)
        try bad.write(to:stateURL)
        func quit() {
            XCTAssertEqual(delegate.attemptToQuit(activate:{ XCTFail("unexpected activation") },
                                                  confirm:{ _,_ in XCTFail("unexpected warning");return false }),
                           .terminateNow)
        }
        quit()
        XCTAssertEqual(try Data(contentsOf:stateURL),bad)
        host.commands.send(command,"quit after damage")
        quit()
        XCTAssertTrue(has(try reopened.load(),"quit after damage"))
        try bad.write(to:stateURL)
        host.setDraft("未到 800 ms",for:.claude)
        host.draftChanged(.claude)
        quit()
        XCTAssertEqual(try reopened.load().conversations.first { $0.agent == .claude }?.draft,"未到 800 ms")
        try FileManager.default.moveItem(at:stateURL,to:root.appendingPathComponent("held"))
        try FileManager.default.createDirectory(at:stateURL,withIntermediateDirectories:false)
        host.setDraft("失敗後再試",for:.claude)
        host.draftChanged(.claude)
        var warnings = [QuitConfirmation.Reason]()
        XCTAssertEqual(delegate.attemptToQuit(activate:{},confirm:{ reason,_ in warnings.append(reason);return false }),
                       .terminateCancel)
        XCTAssertEqual(warnings,[.saveFailed])
        try FileManager.default.removeItem(at:stateURL)
        try bad.write(to:stateURL)
        quit()
        let recovered = try reopened.load()
        XCTAssertTrue(has(recovered,"quit after damage"))
        XCTAssertEqual(recovered.conversations.first { $0.agent == .claude }?.draft,"失敗後再試")
        print("CHECK delegate idle intact, recovered command and draft, cancelled failed write, recovered without edits")
        let data = try Data(contentsOf:stateURL)
        try await Task.sleep(for:.milliseconds(700))
        XCTAssertEqual(try Data(contentsOf:stateURL),data)
        XCTAssertTrue(runner.requests.isEmpty)
    }

}
