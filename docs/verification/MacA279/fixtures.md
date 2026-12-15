# 另外執行的 Swift 測試

這三個測試檔只放在隔離的候選版副本，未加入預設測試目標。從倉庫根目錄建立副本，再將下方三段程式依標題分別存到副本的 macos/Tests 對應位置。語音案例省略同檔未用的資料準備函式。顯示畫面與語音需要 Mac 桌面登入。最後一個命令會使用四個已登入的模型帳號及少量額度，輸入只有合成短答，請勿放入一般 CI。

```bash
work="$(mktemp -d)"
git archive c3c6396 macos | tar -xf - -C "$work"
cd "$work/macos"
# 在 Tests 下建立下列三個檔案之後執行
mkdir "$work/pages"
QA279_EVIDENCE="$work/pages" swift test -j 4 --filter StageAAcceptance
swift test -j 4 --filter A279FixtureTests.testSpeechAndStop
AIROOM_LIVE_CLI=1 swift test --skip-build --filter Acceptance279ExecutorTests
```

檢查圓桌日誌為 review 10、candidates 8、proposals 8，均為 confirmed 且交接後只有一份材料。pages 應有 16 張圖。語音兩段應曾大於零且最後回到零。短答會列印 exact 和 contains，請另核對四項 exact 均為 true，測試內只斷言 contains。

## AIROOMNativeTests/StageAAcceptance.swift

```swift
import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor final class StageAAcceptance: XCTestCase {
    private func waitForStage(_ predicate: @escaping @MainActor () -> Bool) async throws {
        let end=ContinuousClock.now + .seconds(10)
        while !predicate() {
            guard ContinuousClock.now<end else { throw CancellationError() }
            try await Task.sleep(for:.milliseconds(15))
        }
    }
    func make(_ value: SavedState, _ runner: FakeCLIRunner) async throws -> (WorkbenchModel, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("qa279-\(UUID())")
        addTeardownBlock { try FileManager.default.removeItem(at:root) }
        let disk=try LocalStateStore(root:root,protector:TestStateProtector())
        try disk.save(value)
        let model=WorkbenchModel(store:disk,startsBackgroundWork:false,runner:runner,quotaReader:FakeQuotaReader(result:AccountQuota(agent:.claude,windows:[])))
        try await waitForStage { model.stateLoaded }
        XCTAssertEqual(model.storage,.saved)
        return (model,disk)
    }
    func testAllRoundtableModesReachConfirmedMinutesAndPersist() async throws {
        for mode in RoundtableKind.allCases {
            let runner=FakeCLIRunner([.claude:.init(result:.success(CLIRunResult(text:"TEA-A"))),
                                      .codex:.init(result:.success(CLIRunResult(text:"TEA-B")))])
            let flow=ProjectFlow(title:"Review target",folder:"",members:[.claude,.codex])
            let (model,disk)=try await make(SavedState(projectFlows:[flow]),runner)
            let table=model.roundtable
            XCTAssertTrue(table.openRoundtable(title:"\(mode.rawValue)",kind:mode,material:"Tea menu",attachments:[],members:[.claude,.codex],lead:.claude,peerReview:mode == .review))
            try await waitForStage { !table.roundtableRunning }
            let item=try XCTUnwrap(table.topics.first)
            XCTAssertEqual(item.completed,2)
            XCTAssertEqual(item.status,.prepared)
            table.revealRoundtable(item.id)
            try await waitForStage { !table.roundtableRunning && !table.roomRunning }
            XCTAssertEqual(table.topics.first?.status,.discussing)
            if mode.hasCandidates {
                table.adoptCandidate(item.id,agent:.codex)
                XCTAssertEqual(table.topics.first?.adopted,.codex)
            }
            table.concludeRoundtable(item.id,by:.claude)
            try await waitForStage { !table.roomRunning }
            XCTAssertEqual(table.topics.first?.status,.conclusion)
            table.confirmConclusion(item.id)
            for _ in 0..<2 { table.handoffTopicToFlow(item.id,flowID:flow.id) }
            let result=try disk.load()
            XCTAssertEqual(result.roundtableTopics.first?.status,.confirmed)
            XCTAssertEqual(result.roundtableTopics.first?.conclusion,"TEA-A")
            XCTAssertEqual(result.projectFlows.first?.materials.count,1)
            XCTAssertEqual(result.roundtableTopics.first?.handoffProjectID,flow.id)
            print("ROUND",mode.rawValue,"requests",runner.requests.count,"saved",String(describing:result.roundtableTopics.first?.status),"materials",result.projectFlows.first?.materials.count ?? -1)
        }
    }
    func testActualProjectPages() async throws {
        _ = NSApplication.shared
        var state=SavedState(projects:[ProjectRecord(title:"Legacy",originalFolder:"/example",task:"QA")],
            projectFlows:[ProjectFlow(title:"Flow",folder:"/example",members:[.claude,.codex])])
        for language in InterfaceLanguage.allCases {
            state.settings.language=language
            let (model,disk)=try await make(state,FakeCLIRunner([:]))
            let backup=try disk.backup()
            let win=NSWindow(contentRect:CGRect(x:0,y:0,width:1010,height:680),styleMask:[.titled], backing:.buffered,defer:false)
            win.isReleasedWhenClosed=false
            defer { win.close() }
            let dir=URL(fileURLWithPath:try XCTUnwrap(ProcessInfo.processInfo.environment["QA279_EVIDENCE"]))
            for mode in ["saved","pending","memory","restored"] {
                switch mode {
                case "pending":
                    try Data("corrupt".utf8).write(to:disk.root.appendingPathComponent("state.aesgcm"))
                    model.restore(from:backup)
                    XCTAssertEqual(model.storage,.unavailable)
                case "memory":model.cancelUnverifiedRestore(); XCTAssertEqual(model.storage,.memoryOnly)
                case "restored":model.restore(from:backup);model.confirmUnverifiedRestore();XCTAssertEqual(model.storage,.saved)
                default:break
                }
                for name in ["flow","legacy"] {
                    let element = name=="flow" ? AnyView(ProjectRoomView(store:model.projectFlow,legacyProjects:model.legacyProjects)) : AnyView(ProjectsView(store:model.legacyProjects))
                    let view=NSHostingView(rootView:element.environmentObject(model))
                    win.contentView=view
                    view.layoutSubtreeIfNeeded()
                    try await Task.sleep(for:.milliseconds(160))
                    let rep=try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in:view.bounds))
                    view.cacheDisplay(in:view.bounds,to:rep)
                    let bytes=try XCTUnwrap(rep.representation(using:.png,properties:[:]))
                    XCTAssertGreaterThan(bytes.count,2000)
                    try bytes.write(to:dir.appendingPathComponent("\(language.rawValue)-\(name)-\(mode).png"))
                }
            }
        }
    }
}
```

## AIROOMCoreTests/A279FixtureTests.swift

```swift
import Foundation
import XCTest
@testable import AIROOMCore

final class A279FixtureTests: XCTestCase {
    @MainActor func testSpeechAndStop() async throws {
        let speech = SpeechPlayer()
        let speaker = LiveCharacterStage(agent:.claude)
        var values:[Double]=[]
        await speech.speak("AI Room 語音測試。",character:speaker,language:.zhTW) { values.append($0) }
        try await Task.sleep(for:.milliseconds(140))
        print("speech frames \(values.count) peak \(values.max() ?? 0) final \(values.last ?? -1)")
        XCTAssertTrue(values.contains(where:{$0>0}))
        XCTAssertEqual(values.last,0)
        var stopped=false
        var second:[Double]=[]
        await speech.speak("AI Room 這是一段中斷和收尾的測試。",character:speaker,language:.zhTW) { sample in
            second.append(sample)
            if !stopped && sample>0 { stopped=true; speech.stop() }
        }
        try await Task.sleep(for:.milliseconds(160))
        print("speech cancellation frames \(second.count) stop \(stopped) final \(second.last ?? -1)")
        XCTAssertTrue(stopped)
        XCTAssertEqual(second.last,0)
    }
}
```

## AIROOMCoreTests/Acceptance279ExecutorTests.swift

```swift
import Foundation
import XCTest
@testable import AIROOMCore

final class Acceptance279ExecutorTests: XCTestCase {
    private func echo(_ exec: AIROOMCore.Executor, _ code: String) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("air-echo-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        let member = MemberID(rawValue: "fixture")
        runner.setDefaults(member, executor: exec, model: "", effort: "")
        let output = try await runner.run(agent: member,
            prompt: "Synthetic acceptance check. Use no tools. Reply with only \(code).",
            settings: NativeSettings(workspacePath: folder.path), fallbackWorkspace: folder, access: .readOnly) { _ in }
        let reply = output.trimmingCharacters(in: .whitespacesAndNewlines)
        print("ECHO executor=\(exec.rawValue) exact=\(reply == code) contains=\(reply.contains(code))")
        XCTAssertTrue(reply.contains(code))
    }

    func testClaude() async throws { try await echo(.claude, "QUARTZ-3281") }
    func testCodex() async throws { try await echo(.codex, "MINT-3282") }
    func testDeepSeek() async throws { try await echo(.deepseek, "PEAR-3283") }
    func testGemini() async throws { try await echo(.antigravity, "CEDAR-3284") }
}
```
