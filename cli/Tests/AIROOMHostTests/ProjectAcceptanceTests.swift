@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import AIROOMWording
import Foundation
import XCTest

/// What can cost the owner something: writing a round into their folder, and deleting a project.
@MainActor
final class ProjectAcceptanceTests: XCTestCase {
    private var bench: ProjectBench!
    override func tearDown() async throws { bench?.close() }

    func testRoundListingAndMergeRefusalsExplainWhatHappenedInBothLanguages() {
        for language in [InterfaceLanguage.zhTW, .english] {
            let words = ProjectPresentation(language: language)
            let empty = ProjectRoundFiles(words: words) { [] }
            XCTAssertEqual(empty.count, 0)
            XCTAssertNil(empty.readError)
            let failed = ProjectRoundFiles(words: words) { throw WorkspaceError.exceedsLimit("sample.txt") }
            XCTAssertNil(failed.count)
            XCTAssertTrue(failed.readError?.contains("sample.txt") == true)
            XCTAssertTrue(failed.readError?.contains(language == .english ? "Could not read" : "無法讀取") == true)
            let limit = words.failure(FailureNote.roundTooLarge.text())
            XCTAssertTrue(limit.contains(language == .english ? "file count or total size" : "檔案數或總容量"))
            XCTAssertTrue(limit.contains(language == .english ? "intact" : "保留"))
        }
    }

    /// A round with a changed, an added and a deleted file, in real folders.
    static func waitingForTheOwner() async throws -> ProjectBench {
        let bench = try await ProjectBench(ProjectStates.running { _ in }, key: ProjectStates.siteID.uuidString)
        for (name, text) in [("index.html", "<h1>舊</h1>"), ("old.css", "body {}")] { try Data(text.utf8).write(to: bench.site.appendingPathComponent(name)) }
        let round = ProjectStates.plan().rounds[0].id
        let copy = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: ProjectStates.siteID).roundFolder(round, original: bench.site.path)
        try Data("<h1>暖色</h1>".utf8).write(to: copy.appendingPathComponent("index.html"))
        try Data("[]".utf8).write(to: copy.appendingPathComponent("menu.json"))
        try FileManager.default.removeItem(at: copy.appendingPathComponent("old.css"))
        var flow = bench.host.state.archive.projectFlows[0]
        flow.folder = bench.site.path
        flow.step = .acceptance
        flow.plan!.rounds[0].status = .awaitingAcceptance
        flow.plan!.rounds[0].changes = [
            FileChange(path: "index.html", kind: .modified), FileChange(path: "menu.json", kind: .added),
            FileChange(path: "old.css", kind: .deleted)
        ]
        flow.plan!.rounds[0].report = "首頁完成，菜單抽成 `menu.json`。\n- 手機改成一欄\n- 營業時間放在頁首"
        for index in 0..<3 { flow.plan!.tasks[index].status = .done }
        bench.host.state.archive.projectFlows[0] = flow
        bench.host.state.persist()
        try await bench.wait("acceptance") { bench.step == "acceptance" }
        return bench
    }

    func testUnreadableListingStaysCachedUntilTheViewOrReportChanges() async throws {
        bench = try await Self.waitingForTheOwner()
        var flow = try XCTUnwrap(bench.host.state.archive.projectFlows.first)
        let round = try XCTUnwrap(flow.activeRound)
        let workspace = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: flow.id)
        let blocked = workspace.rounds.workingDirectory(round.id).appendingPathComponent(".env")
        let page = ProjectAcceptance(door: ProjectDoor(host: bench.host, reports: HostReports()))
        func content() throws -> ProjectAcceptance.Content {
            try XCTUnwrap(page.content(flow, blocked: false))
        }
        try Data("fixture".utf8).write(to: blocked)
        let first = try content()
        XCTAssertNotNil(first.readError)
        XCTAssertNil(first.count)
        try FileManager.default.removeItem(at: blocked)
        for _ in 0..<10 {
            flow.calls += 1
            XCTAssertEqual(try content(), first)
        }
        page.close()
        XCTAssertEqual(try content().count, 3)
        try Data("fixture".utf8).write(to: blocked)
        page.close()
        XCTAssertNotNil(try content().readError)
        try FileManager.default.removeItem(at: blocked)
        flow.plan!.rounds[0].report += " updated"
        XCTAssertEqual(try content().count, 3)
    }

    func testListingErrorUpdatesWithTheLanguageAndIsClearedWhenBlocked() async throws {
        bench = try await Self.waitingForTheOwner()
        let flow = try XCTUnwrap(bench.host.state.archive.projectFlows.first)
        let round = try XCTUnwrap(flow.activeRound)
        let workspace = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: flow.id)
        let blocked = workspace.rounds.workingDirectory(round.id).appendingPathComponent(".env")
        let page = ProjectAcceptance(door: ProjectDoor(host: bench.host, reports: HostReports()))
        try Data("fixture".utf8).write(to: blocked)
        bench.host.state.archive.settings.language = .zhTW
        XCTAssertTrue(page.content(flow, blocked: false)?.readError?.contains("無法讀取") == true)
        bench.host.state.archive.settings.language = .english
        XCTAssertTrue(page.content(flow, blocked: false)?.readError?.contains("Could not read") == true)
        XCTAssertNil(page.content(flow, blocked: true))
        try FileManager.default.removeItem(at: blocked)
        XCTAssertEqual(page.content(flow, blocked: false)?.count, 3)
    }

    func testAnUnreadableListCannotBeApprovedAsEmptyAndRetryOnlyRefreshes() async throws {
        bench = try await Self.waitingForTheOwner()
        let round = try XCTUnwrap(bench.host.state.archive.projectFlows.first?.activeRound)
        let workspace = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: ProjectStates.siteID)
        let work = workspace.rounds.workingDirectory(round.id)
        let blocked = work.appendingPathComponent(".env")
        let original = bench.site.appendingPathComponent("index.html")
        let oldList = try await bench.project("changes")
        try Data("not a secret".utf8).write(to: blocked)
        let message = try await bench.refused("changes", code: "failed")
        try await bench.wait("list failure") { self.bench.object("acceptance")["readError"] as? String == message }
        XCTAssertNil(bench.object("acceptance")["count"])
        for files in [oldList, [[String: Any]]() as Any] {
            try await bench.refused("accept", ["files": files], code: "failed")
        }
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "<h1>舊</h1>")
        try FileManager.default.removeItem(at: blocked)
        let updated = try await bench.project("changes")
        XCTAssertEqual((updated as? [[String: Any]])?.count, 3)
        try await bench.wait("readable again") { self.bench.object("acceptance")["count"] as? Int == 3 }
        XCTAssertNil(bench.object("acceptance")["readError"])
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "<h1>舊</h1>")
        XCTAssertEqual(bench.step, "acceptance")
    }

    func testAConflictIsReportedAndNothingIsWritten() async throws {
        bench = try await Self.waitingForTheOwner()
        XCTAssertEqual((bench.object("acceptance")["files"] as? [[String: Any]])?.map { "\($0["kind"] ?? "") \($0["path"] ?? "")" },
                       ["modified index.html", "added menu.json", "deleted old.css"])
        try Data("你剛剛自己改的".utf8).write(to: bench.site.appendingPathComponent("index.html"))
        let why = try await bench.refused("accept", ["files": try await bench.project("changes")], code: "failed")
        XCTAssertTrue(why.contains("index.html"), why)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
        XCTAssertEqual(bench.step, "acceptance")
        XCTAssertEqual(bench.object("acceptance")["isOpen"] as? Bool, true)
    }

    /// The owner agreed to a list. A file that changed since is not on it.
    func testAnotherListThanTheOwnerSawIsNotWritten() async throws {
        bench = try await Self.waitingForTheOwner()
        let seen = try await bench.project("changes")
        let copy = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: ProjectStates.siteID).rounds.workingDirectory(ProjectStates.plan().rounds[0].id)
        try Data("多的".utf8).write(to: copy.appendingPathComponent("extra.txt"))
        try await bench.refused("accept", ["files": seen], code: "filesChanged")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
        try await bench.wait("new list") { bench.object("acceptance")["count"] as? Int == 4 }
    }

    func testARoundGoesBackWithTheOwnersWords() async throws {
        bench = try await Self.waitingForTheOwner()
        try await bench.refused("return", ["note": "  "], code: "failed")
        try await bench.project("return", ["note": "標題再大一點"])
        try await bench.wait("back at work") { bench.step == "executing" && bench.list("tasks").count == 6 }
        try await bench.refused("accept", ["files": [[String: Any]]()], code: "running")
    }

    /// The files are written before the summary is. When that call fails the page still says so and offers nothing twice.
    func testAnAcceptedRoundWithoutASummaryCannotBeAcceptedAgain() async throws {
        bench = try await Self.waitingForTheOwner()
        bench.host.state.archive.projectFlows[0].plan!.rounds.removeLast()
        try await bench.project("accept", ["files": try await bench.project("changes")])
        try await bench.wait("asked for the summary") { bench.runner.calls.count == 1 }
        bench.runner.answer(.failure(NativeCLIError.processFailed("斷線了")))
        try await bench.wait("told") { bench.notices.contains { $0.contains("斷線了") } }
        try await bench.wait("closed") {
            bench.object("acceptance")["isOpen"] as? Bool == false
                && bench.object("project")["lacksSummary"] as? Bool == true
                && bench.object("project")["canContinue"] as? Bool == true
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
        try await bench.refused("accept", ["files": [[String: Any]]()], code: "otherStep")
        try await bench.project("resume")
        try await bench.answer("工作總結", call: 2)
        try await bench.wait("summary") { bench.step == "completed" }
        XCTAssertEqual(bench.value("summary") as? String, "工作總結")
    }

    func testUnfinishedTasksGoBackToWorkInsteadOfWritingTheProject() async throws {
        bench = try await Self.waitingForTheOwner()
        bench.host.state.archive.projectFlows[0].plan!.tasks[0].status = .pending
        try await bench.wait("offer remaining work") {
            bench.object("project")["canContinue"] as? Bool == true && bench.object("acceptance")["remainingTasks"] as? Int == 1
        }
        try await bench.refused("accept", ["files": try await bench.project("changes")], code: "otherStep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
        try await bench.project("resume")
        try await bench.wait("back at work") { bench.step == "executing" && !bench.runner.calls.isEmpty }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
    }

    func testInterruptedWorkIsListedOnlyWhileIdle() async throws {
        bench = try await ProjectBench(ProjectStates.running { _ in }, key: ProjectStates.siteID.uuidString)
        bench.host.state.archive.projectFlows[0].folder = bench.site.path
        let reminder = "flow-stopped-\(ProjectStates.siteID)"
        XCTAssertEqual(bench.object("project")["isPaused"] as? Bool, false)
        XCTAssertEqual(bench.object("project")["canContinue"] as? Bool, true)
        XCTAssertTrue(AttentionPage.current(bench.host).visible.contains { $0.id == reminder })
        try await bench.project("resume")
        try await bench.wait("running") { bench.value("isRunning") as? Bool == true }
        XCTAssertFalse(AttentionPage.current(bench.host).visible.contains { $0.id == reminder })
        XCTAssertEqual(bench.object("project")["canContinue"] as? Bool, false)
    }

    // MARK: Deleting

    /// Without copies nothing goes to the computer's own Recycle Bin.
    func testADeletedProjectIsGoneWithItsRoom() async throws {
        bench = try await ProjectBench(ProjectStates.state(.discussion), key: ProjectStates.siteID.uuidString)
        try await bench.project("delete")
        try await bench.wait("the other one") { bench.object("project")["id"] as? String == ProjectStates.menuID.uuidString }
        XCTAssertEqual(bench.host.archive.rooms.map(\.projectID), [ProjectStates.menuID])
        try await bench.refused("delete", ["project": ProjectStates.siteID.uuidString], code: "noSuchProject")
        try await bench.project("delete")
        try await bench.wait("no projects") { bench.list("projects").isEmpty }
        let cleared = try XCTUnwrap(bench.client.views("projects").last)
        XCTAssertEqual(cleared["reset"] as? Bool, true)
        XCTAssertNil((cleared["set"] as? [String: Any])?["project"])
    }

    private func interrupted(keepsCopies: Bool) async throws {
        let whole = ProjectStates.state(.executing)
        var state = whole
        state.projectFlows.removeFirst()
        state.rooms.removeFirst()
        bench = try await ProjectBench(state, key: "") { store in
            let copies = try WorkspacePaths.project(store.root, ProjectStates.siteID, create: true)
            try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
            XCTAssertTrue(try store.projectJournal.begin(whole.projectFlows[0], room: whole.rooms[0]))
            if !keepsCopies { try FileManager.default.moveItem(at: copies, to: store.root.appendingPathComponent("elsewhere")) }
        }
    }

    func testAnInterruptedDeletionIsUndone() async throws {
        try await interrupted(keepsCopies: true)
        XCTAssertEqual(bench.list("interrupted").first?["title"] as? String, "茶館官網改版")
        XCTAssertNotNil(bench.list("interrupted").first?["copies"] as? String)
        try await bench.refused("dismiss", ["project": ProjectStates.siteID.uuidString], code: "failed")
        try await bench.call("projects.recover", ["project": ProjectStates.siteID.uuidString])
        try await bench.wait("back") { bench.list("projects").count == 2 && bench.list("interrupted").isEmpty }
        XCTAssertEqual(bench.host.archive.rooms.count, 2)
    }

    func testARecordWithoutCopiesIsDismissedOrFoundAgain() async throws {
        try await interrupted(keepsCopies: false)
        XCTAssertNil(bench.list("interrupted").first?["copies"] as? String)
        XCTAssertEqual(bench.list("interrupted").first?["canDismiss"] as? Bool, true)
        try await bench.refused("recover", ["project": ProjectStates.siteID.uuidString], code: "failed")
        let root = try XCTUnwrap(bench.host.stateRoot)
        let copies = try WorkspacePaths.project(root, ProjectStates.siteID)
        try FileManager.default.moveItem(at: root.appendingPathComponent("elsewhere"), to: copies)
        try await bench.call("projects.lookForInterrupted")
        try await bench.wait("found again") { bench.list("interrupted").first?["copies"] as? String != nil }
        try FileManager.default.moveItem(at: copies, to: root.appendingPathComponent("elsewhere"))
        try await bench.call("projects.lookForInterrupted")
        try await bench.wait("gone again") { bench.list("interrupted").first?["canDismiss"] as? Bool == true }
        try await bench.call("projects.dismiss", ["project": ProjectStates.siteID.uuidString])
        try await bench.wait("no record") { bench.list("interrupted").isEmpty }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("elsewhere").path), "The folders are left alone.")
    }
}
