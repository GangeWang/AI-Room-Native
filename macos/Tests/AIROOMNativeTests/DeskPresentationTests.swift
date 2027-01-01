import Combine
import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

@MainActor
final class DeskPresentationTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("desk-output-\(UUID())")
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testUndoAndPartialUndoKeepTheirSuccessTextAndNameTheRemainingSnapshot() async {
        let en = DeskPresentation(language: .english), zh = DeskPresentation(language: .zhTW)
        let remaining = root.appendingPathComponent("還原 test")
        let all = DeskReport.revertedWithSnapshot(selectionCount: nil, remaining: remaining)
        let some = DeskReport.revertedWithSnapshot(selectionCount: 2, remaining: remaining)
        XCTAssertTrue(en.text(.revertedWithSnapshot(selectionCount: 1, remaining: remaining)).hasPrefix("Reverted 1 selected file. "))
        XCTAssertEqual(en.text(all), "Restored the state from before this turn. The old snapshot could not be fully removed. Check this location.\n" + remaining.path)
        XCTAssertEqual(zh.text(all), "已恢復到這一輪開始前的樣子。舊快照未清理完畢，請檢查下列位置。\n" + remaining.path)
        XCTAssertEqual(en.text(some), "Reverted 2 selected files. The old snapshot could not be fully removed. Check this location.\n" + remaining.path)
        XCTAssertEqual(zh.text(some), "已撤銷選取的 2 個檔案。舊快照未清理完畢，請檢查下列位置。\n" + remaining.path)
    }

    func testRetainedPreparationIsNotReportedAsTrashedInEitherLanguage() {
        let file = URL(fileURLWithPath: "/fixture/this Mac/to Trash/.airoom-example")
        var result = DeskWorkspace.DiscardResult(trashedSnapshots: [], remainingSnapshots: [])
        result.retainedPreparations = [file]
        XCTAssertTrue(result.hasReport)
        for language in [InterfaceLanguage.zhTW, .english] {
            let desk = DeskPresentation(language: language).text(.snapshots(after: nil, result: result))
            let project = ProjectPresentation(language: language).report(.retainedPreparations([file]))
            XCTAssertEqual(desk, project)
            XCTAssertTrue(desk.hasSuffix(file.path))
            XCTAssertTrue(desk.contains(language == .english ? "left in place" : "保留在原處"))
        }
    }

    func testKeepingEveryFileDoesNotReportAnEmptyWrite() {
        let en = DeskPresentation(language: .english), zh = DeskPresentation(language: .zhTW)
        XCTAssertEqual(en.text(.keptOriginals(count: 1)), "Kept 1 file. No other changes.")
        XCTAssertEqual(en.text(.keptOriginals(count: 2)), "Kept 2 files. No other changes.")
        XCTAssertEqual(zh.text(.keptOriginals(count: 2)), "已保留 2 個檔案，沒有其他變更。")
        XCTAssertEqual(en.text(.applied(count: 1)), "Applied 1 file to the original folder.")
    }

    func testFailedComparisonKeepsThePathAndExplainsUnknownChangesInBothLanguages() {
        let error = PrivacyError.blockedPath(".env")
        let zh = DeskPresentation(language: .zhTW).comparisonFailure(error)
        let en = DeskPresentation(language: .english).comparisonFailure(error)
        XCTAssertTrue(zh.contains("無法比對") && zh.contains(".env"))
        XCTAssertTrue(en.contains("Could not compare") && en.contains(".env"))
        XCTAssertFalse(en.contains("禁止"))
    }

    func testManualRecoveryReportsOutcomeThenBothSnapshotListsAndCanRetry() throws {
        let fm = FileManager.default
        let source = root.appendingPathComponent("source")
        let trash = root.appendingPathComponent("test-trash")
        for directory in [source, trash] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let disk = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        let runner = FakeCLIRunner([:])
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: disk, runner: runner, status: status)
        let topic = Conversation(agent: .claude, workFolder: source.path)
        archive.acceptLoadedState(SavedState(settings: NativeSettings(language: .english), conversations: [topic]))
        var block = true
        let work = try DeskWorkspace(root: root.appendingPathComponent("desk")) { file in
            if block && file.lastPathComponent == "baseline-next" { throw CocoaError(.fileWriteNoPermission) }
            let moved = trash.appendingPathComponent(file.lastPathComponent)
            try fm.moveItem(at: file, to: moved)
            return moved
        }
        try Data("v1".utf8).write(to: source.appendingPathComponent("note.txt"))
        try work.beginRound(topic: topic.id, agent: .claude, original: source.path)
        let stage = work.staging.stageDirectory(topic.id)
        let before = stage.appendingPathComponent("baseline-previous")
        let after = stage.appendingPathComponent("baseline-next")
        for directory in [before, after] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("v1".utf8).write(to: before.appendingPathComponent("note.txt"))
        try Data("v2".utf8).write(to: after.appendingPathComponent("note.txt"))
        try Data("v2".utf8).write(to: source.appendingPathComponent("note.txt"))
        try Data("v2".utf8).write(to: work.staging.baselineDirectory(topic.id).appendingPathComponent("note.txt"))
        let journal = stage.appendingPathComponent("write-back.json")
        let edit = ["path": "note.txt", "before": before.appendingPathComponent("note.txt").path,
                    "after": after.appendingPathComponent("note.txt").path]
        try JSONSerialization.data(withJSONObject: ["destination": source.path, "edits": [edit]]).write(to: journal)
        let (desk, _) = DeskStore.make(archiveStore: archive, activity: AgentActivity(), status: status,
                                       runner: runner, workspace: root, deskWorkspace: work)
        var messages: [String] = []
        let watch = status.$message.compactMap { $0 }.sink { message in
            messages.append(message)
            // Synchronous observers can change the setting between the outcome and its detail.
            if block && messages.count == 1 { archive.state.archive.settings.language = .zhTW }
        }
        defer { watch.cancel() }
        desk.refreshDesk(topic.id)
        let notice = try XCTUnwrap(desk.deskRecoveryNotices[topic.id])
        desk.finishManualDeskRecovery(.claude, topicID: topic.id, notice: notice)
        let incomplete = "Some recovery files are still in place. Try again."
        XCTAssertEqual(messages, [incomplete, [
            incomplete, "舊快照已移到垃圾桶", trash.appendingPathComponent("baseline-previous").path,
            "無法移到垃圾桶，舊快照保留在原處", after.path, journal.path
        ].joined(separator: "\n")])
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
        block = false
        archive.state.archive.settings.language = .english
        messages = []
        desk.finishManualDeskRecovery(.claude, topicID: topic.id, notice: notice)
        let unlocked = "The topic is unlocked."
        XCTAssertEqual(messages, [unlocked, [unlocked, "Old snapshots moved to Trash",
                                             trash.appendingPathComponent("baseline-next").path,
                                             trash.appendingPathComponent("write-back.json").path].joined(separator: "\n")])
        XCTAssertNil(desk.deskRecoveryNotices[topic.id])
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
    }

    func testDeskNoticesKeepTheReplyAndFailedRoundsKeepTheOriginalWarning() async throws {
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        let status = WorkbenchStatus()
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "one\ntwo"))),
                                    .codex: .init(result: .failure(CocoaError(.fileReadUnknown)))])
        let archive = ArchiveStore(persistence: disk, runner: runner, status: status)
        archive.acceptLoadedState(SavedState(conversations: [Conversation(agent: .claude), Conversation(agent: .codex)]))
        let activity = AgentActivity()
        var titles: [String] = [], bodies: [String] = []
        let (desk, _) = DeskStore.make(archiveStore: archive, activity: activity, status: status,
                                       runner: runner, workspace: root) { title, body in
            titles.append(title)
            bodies.append(body)
        }
        for member in [MemberID.claude, .codex] {
            desk.chatDrafts[member] = "Tea"
            desk.submit(to: member)
            let deadline = ContinuousClock.now + .seconds(5)
            while desk.work.isRunning && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertFalse(desk.work.isRunning)
        }
        XCTAssertEqual(titles, ["\(archive.archive.memberName(.claude)) 回覆了", "\(archive.archive.memberName(.codex)) 的回覆未完成"])
        XCTAssertEqual(bodies, ["one\ntwo", "結果待核對，沒有自動重送。"])
        XCTAssertEqual(desk.messages(for: .claude).last?.body, "one\ntwo")
        XCTAssertTrue(desk.messages(for: .codex).last?.body.hasPrefix("執行失敗／結果尚待確認: ") == true)
        XCTAssertEqual(runner.requests.count, 2)
    }

    func testInputLimitAndOmittedNamesAreFormattedForTheSelectedLanguage() {
        let en = DeskPresentation(language: .english)
        let zh = DeskPresentation(language: .zhTW)
        XCTAssertEqual(en.text(.inputTooLong(limit: 30_000)), "Input must be 30,000 characters or fewer.")
        XCTAssertEqual(zh.text(.inputTooLong(limit: 12_345)), "輸入文字不可超過 12,345 字。")
        let report = DeskReport.omittedText(names: ["b.txt", "a.txt"])
        XCTAssertTrue(zh.text(report).contains("「b.txt、a.txt」"))
        XCTAssertTrue(en.text(report).contains("attachments: b.txt, a.txt."))
        XCTAssertEqual(en.text(.stopRequested(member: "A 乙")), "Stop requested for A 乙. Unconfirmed work will not be retried automatically.")
        XCTAssertEqual(en.text(.stopNotAccepted), "Process may have finished. Check the latest response.")
        XCTAssertEqual(zh.text(.revertedSelection(count: 2)), "已撤銷選取的 2 個檔案。")
    }

    func testASavedCopyIsNamedApartFromOldSnapshotsAndKeepsTheReason() {
        let copy = URL(fileURLWithPath: "/fixture/Trash/copy"), old = URL(fileURLWithPath: "/fixture/Trash/retained")
        let none = DeskWorkspace.DiscardResult(trashedSnapshots: [], remainingSnapshots: [])
        let saved = DeskReport.copyMovedToTrash(
            copy, snapshots: .init(trashedSnapshots: [old], remainingSnapshots: []), failure: nil)
        let failed = DeskReport.copyMovedToTrash(copy, snapshots: none, failure: WorkspaceError.missing("/fixture/rounds"))
        let chinese = DeskPresentation(language: .zhTW), english = DeskPresentation(language: .english)
        XCTAssertEqual(chinese.text(saved), """
        無法確認工作副本有沒有改動，整份已移到垃圾桶
        /fixture/Trash/copy
        舊快照已移到垃圾桶
        /fixture/Trash/retained
        """)
        XCTAssertEqual(english.text(saved), """
        Could not check the working copy for changes, so all of it was moved to Trash
        /fixture/Trash/copy
        Old snapshots moved to Trash
        /fixture/Trash/retained
        """)
        XCTAssertEqual(chinese.text(failed), """
        無法確認工作副本有沒有改動，整份已移到垃圾桶
        /fixture/Trash/copy
        舊快照沒有清除，工作資料夾沒有更換: 找不到工作區：/fixture/rounds
        """)
        XCTAssertTrue(english.text(failed).hasPrefix("Could not check the working copy"))
        XCTAssertTrue(english.text(failed).contains("the working folder was not changed: "))
        XCTAssertTrue(english.text(failed).hasSuffix("/fixture/rounds"))
    }
}
