import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

/// Errors the app words itself, read in the other interface language. The saved text and
/// anything a program, a server, a person or a member wrote stay as they are.
@MainActor
final class SavedErrorPresentationTests: XCTestCase {
    private let en = RoomPresentation(language: .english)
    private let zh = RoomPresentation(language: .zhTW)

    private func hasChinese(_ text: String) -> Bool {
        text.range(of: "[\\u3000-\\u303F\\u4E00-\\u9FFF\\uFF00-\\uFFEF]", options: .regularExpression) != nil
    }

    private func english(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.isEmpty, file: file, line: line)
        XCTAssertFalse(hasChinese(text), text, file: file, line: line)
    }

    private func sample<Note: NoteTemplate>(_ note: Note, _ detail: String) -> String {
        note.text(Array(repeating: detail, count: note.rawValue.components(separatedBy: "%@").count - 1))
    }

    // MARK: Coverage

    func testEverySavedErrorReadsInBothLanguages() {
        for note in CommandFailureNote.allCases {
            let saved = sample(note, "tea42")
            english(en.failure(saved))
            if note.rawValue.contains("%@") { XCTAssertTrue(en.failure(saved).contains("tea42"), saved) }
            XCTAssertEqual(zh.failure(saved), saved)
        }
        for note in RuntimeNote.allCases {
            let reason = [RuntimeNote.replyInterrupted, .projectInterrupted].contains(note)
            let saved = sample(note, reason ? RuntimeNote.appRestarted.text() : "tea42")
            XCTAssertTrue(hasChinese(zh.failure(saved)), saved)
            if note.rawValue.contains("%@"), !reason { XCTAssertTrue(zh.failure(saved).contains("tea42"), saved) }
            XCTAssertEqual(en.failure(saved), saved)
        }
        for note in AgentNote.allCases {
            let saved = sample(note, "42")
            english(en.agentNote(saved))
            XCTAssertTrue(hasChinese(zh.agentNote(saved)), saved)
            XCTAssertEqual((note.savedInEnglish ? en : zh).agentNote(saved), saved)
            if note.rawValue.contains("%@") { XCTAssertTrue(en.agentNote(saved).contains("42") && zh.agentNote(saved).contains("42"), saved) }
        }
        for note in AgentNote.startFailures { english(en.failure(sample(note, "42"))) }
    }

    func testEveryErrorShownDirectlyFollowsTheInterface() {
        let folder = URL(fileURLWithPath: "/tmp/tea")
        let errors: [any Error] = [
            LocalBackupError.externalBackupTooLarge(maximumMiB: 7), LocalBackupError.invalidBackupFile("tea"),
            LocalBackupError.couldNotPreserveCurrentState("tea"), LocalBackupError.unreadableCurrentState("tea"),
            LocalBackupError.unverifiedSafetyBackup(folder),
            PortableExportError.wrongPasswordOrDamaged, PortableExportError.notAnExport, PortableExportError.unsupportedVersion,
            PortableExportError.tooLarge, PortableExportError.passwordTooShort(8), PortableExportError.cryptoUnavailable,
            RosterError.builtIn, RosterError.unknown, RosterError.inProject("tea"),
            MemoryLimitError.tooMany, MemoryLimitError.entryTooLong, MemoryLimitError.activeTooLong,
            MemoryImportError.unreadable, MemoryImportError.notFound,
            DesktopAppHandoff.LinkError.noSessionLink("tea"), DesktopAppHandoff.LinkError.invalidDirectory("/tmp/tea"),
            WorkflowError.invalidTransition, WorkflowError.missingLeader, WorkflowError.emptyProposal, WorkflowError.missingReview,
            CommandWorktreeError.nothingToCommit("tea"), CommandDeliveryError.busy, StateProtectionError.invalidCiphertext
        ]
        for error in errors {
            english(en.failure(error))
            XCTAssertTrue(hasChinese(zh.failure(error)), "\(error)")
        }
        XCTAssertEqual(zh.failure(MemoryLimitError.tooMany), MemoryLimitError.tooMany.localizedDescription)
        XCTAssertEqual(zh.failure(RosterError.inProject("茶")), RosterError.inProject("茶").localizedDescription)
        // The reason inside a backup error may be in the other language.
        let locked = StateProtectionError.encryptionUnavailable.localizedDescription
        XCTAssertEqual(en.failure(LocalBackupError.unreadableCurrentState(locked)), "Could not read the current save, so no backup was made: \(locked)")
        XCTAssertFalse(zh.failure(LocalBackupError.couldNotPreserveCurrentState(locked)).contains("encryption"))
        XCTAssertEqual(zh.failure(DesktopAppHandoff.LinkError.invalidDirectory("/tmp/tea")), "請先選取存在的本機工作資料夾：/tmp/tea")
    }

    // MARK: Nested reasons

    func testTheReasonInsideASentenceIsTranslatedToo() {
        let late = RuntimeNote.programTimedOut.text()
        XCTAssertEqual(zh.failure("Codex 執行失敗（exit 1）：\(late)"), "Codex 執行失敗（exit 1）：CLI 逾時")
        XCTAssertEqual(zh.failure("Claude 執行失敗：\(late)"), "Claude 執行失敗：CLI 逾時")
        XCTAssertEqual(en.failure("Codex 執行失敗（exit 1）：\(late)"), "Codex failed (exit 1): CLI timed out")
        let notes = SystemNotePresentation(language: .zhTW)
        XCTAssertEqual(notes.text(SystemNote.replyUnconfirmed.text(late), among: SystemNote.allCases), SystemNote.replyUnconfirmed.text("CLI 逾時"))
        XCTAssertEqual(notes.text(SystemNote.leadUnfinished.text("Ada", late), among: SystemNote.allCases), SystemNote.leadUnfinished.text("Ada", "CLI 逾時"))
        XCTAssertEqual(notes.text(SystemNote.replyUnconfirmed.text("server busy"), among: SystemNote.allCases), SystemNote.replyUnconfirmed.text("server busy"))
    }

    func testProgramAndServerTextIsNotMistakenForTheAppsOwn() {
        for text in ["exited (soon)", "The network tool failed to start", "The search tool not connected: retry", "server busy", "連線逾時"] {
            XCTAssertEqual(zh.agentNote(text), text)
            XCTAssertEqual(en.agentNote(text), text)
        }
        XCTAssertEqual(zh.failure("exited (3)"), "exited (3)", "only an agent session ends this way")
        XCTAssertEqual(zh.failure("write failed: x"), "write failed: x")
        XCTAssertEqual(zh.failure("Upstream closed; previous result was not confirmed."), "Upstream closed; previous result was not confirmed.")
        XCTAssertEqual(zh.agentNote("codex error: stream 斷線"), "Codex 錯誤：stream 斷線")
        XCTAssertEqual(en.failure(CommandWorktreeError.gitFailed("fatal: 找不到遠端").localizedDescription), "git failed: fatal: 找不到遠端")
        XCTAssertEqual(en.agentNote(AgentNote.subAgentUnstoppable.text("未知錯誤")),
                       "AI Room could not stop Codex's sub-agent (unknown error). It may still be running and using quota.")
    }

    // MARK: Cut-off work

    func testInterruptedWorkIsExplainedInChinese() {
        let saved = RuntimeNote.replyInterrupted.text(RuntimeNote.appRestarted.text())
        func entry(_ speaker: Speaker, _ delivery: RoomDelivery) -> RoomEntry {
            RoomEntry(speaker: speaker, agent: speaker == .assistant ? .codex : nil, displayName: "Bo", body: saved, delivery: delivery)
        }
        for live in [false, true] {
            XCTAssertEqual(entry(.assistant, .interrupted).displayedBody(language: .zhTW, live: live), "因 App 重新啟動而中斷，先前的結果沒有確認。")
            XCTAssertEqual(entry(.assistant, .interrupted).displayedBody(language: .english, live: live), saved)
            XCTAssertEqual(entry(.assistant, .completed).displayedBody(language: .zhTW, live: live), saved, "a member said it")
            XCTAssertEqual(entry(.user, .interrupted).displayedBody(language: .zhTW, live: live), saved)
        }
        var project = ProjectRecord(title: "P", originalFolder: "/tmp", phase: .failed)
        project.report = RuntimeNote.projectInterrupted.text(RuntimeNote.executionInterrupted.text())
        XCTAssertEqual(ProjectPresentation(language: .zhTW).legacyReport(project), "執行中斷，結果不明。請先檢查工作副本再重試。")
        XCTAssertEqual(ProjectPresentation(language: .english).legacyReport(project), project.report)
        project.phase = .reviewing
        XCTAssertEqual(ProjectPresentation(language: .zhTW).legacyReport(project), project.report)
    }

    // MARK: Command room

    private func log(_ body: String, _ kind: CommandEntryKind = .system) -> CommandEntry { CommandEntry(kind: kind, body: body, at: Date()) }
    private func labels(_ language: InterfaceLanguage) -> CommandRoomLabels { CommandRoomLabels(language: language) { _ in "Ada" } }

    func testEveryCommandLogLineFollowsTheInterfaceBothWays() {
        for line in CommandLogText.allCases {
            let details = (0..<line.detailCount).map { "tea-\($0)" }
            let zh = line.text(details, english: false), en = line.text(details, english: true)
            for kind in [CommandEntryKind.system, .approval] {
                XCTAssertEqual(labels(.english).body(log(zh, kind)), en)
                XCTAssertEqual(labels(.zhTW).body(log(en, kind)), zh)
                XCTAssertEqual(labels(.english).body(log(en, kind)), en)
                XCTAssertEqual(labels(.zhTW).body(log(zh, kind)), zh)
            }
            for kind in [CommandEntryKind.owner, .commander, .dispatch] {
                XCTAssertEqual(labels(.english).body(log(zh, kind)), zh, "a person or a member wrote it")
            }
        }
        for reason in [CommandRiskReason.deletesFile, .largeRemoval, .sensitivePath, .remote, .outsideWorktree, .budgetExhausted] {
            let zh = CommandLogText.needsApproval.text("茶/a.txt", CommandRoomReplies(english: false) { $0.rawValue }.reason(reason), english: false)
            let en = CommandLogText.needsApproval.text("茶/a.txt", CommandRoomReplies(english: true) { $0.rawValue }.reason(reason), english: true)
            XCTAssertEqual(labels(.english).body(log(zh, .approval)), en)
            XCTAssertEqual(labels(.zhTW).body(log(en, .approval)), zh)
        }
    }

    func testCommandLogReasonsFollowTheInterface() {
        let labels = labels(.english), chinese = self.labels(.zhTW)
        XCTAssertEqual(labels.body(log(CommandLogText.turnFailed.text("已停止", english: true))), CommandLogText.turnFailed.text("Stopped", english: true))
        XCTAssertEqual(chinese.body(log(CommandLogText.conversationEnded.text("exited (9)", english: true))), "指揮官的對話結束了（程式已結束（9））。按「繼續」會開新的對話。")
        XCTAssertEqual(chinese.body(log(CommandLogText.turnFailed.text("server busy", english: true))), CommandLogText.turnFailed.text("server busy", english: false))
        XCTAssertEqual(labels.body(log(AgentNote.subAgentStopped.text())), "The sub-agent Codex started was stopped.")
        XCTAssertEqual(labels.body(log(AgentNote.subAgentStopped.text(), .commander)), AgentNote.subAgentStopped.text(), "the commander said it")
        XCTAssertEqual(labels.body(log("指揮官無法繼續 · Codex 執行失敗（exit 1）：line 1\nline 2")), "The commander could not continue · Codex failed (exit 1): line 1\nline 2")
        XCTAssertEqual(labels.body(log("伺服器忙線中")), "伺服器忙線中")
    }

    func testHandingBackIsShownLineByLineInTheInterfaceLanguage() {
        let ignored = CommandWorktreeError.ignoredFiles([".env", "茶/a"]).localizedDescription, git = GitRunError.timedOut(["push"]).localizedDescription
        func handedBack(_ english: Bool) -> String {
            [CommandLogText.delivered.text("airoom/x", "01234567", english: english), CommandLogText.compare.text("https://h/推送", english: english),
             CommandLogText.pushFailed.text(git, english: english), CommandLogText.retireFailed.text(ignored, english: english)].joined(separator: "\n")
        }
        XCTAssertEqual(labels(.english).body(log(handedBack(false))), """
        The branch airoom/x is in your repository (01234567).
        Open a pull request: https://h/推送
        The push failed: git push did not finish in time and was stopped.
        The worktree was not moved to the Trash: The worktree stays in place. Git ignores 2 local entries.
        .env
        茶/a
        """)
        XCTAssertEqual(labels(.zhTW).body(log(handedBack(true))), handedBack(false))
        XCTAssertEqual(labels(.english).body(log("已推送到 origin。\nx")), "已推送到 origin。\nx", "only a handover is read line by line")
    }

    func testTaskReportFollowsTheInterfaceButTheMembersWordsStay() {
        var task = CommandTask(member: .codex, instruction: "i")
        func report(_ english: Bool) -> CommandEntry {
            log(CommandRoomReplies(english: english) { _ in "Ada · 茶" }.detail(task, uncommitted: ["茶/c", "d"]), .taskResult)
        }
        task.status = .done; task.commits = ["0123456789", "abc"]; task.unclaimedChanges = ["a", "b"]
        task.result = "  結果：茶\n已提交：x\n任務已中止。 "
        XCTAssertEqual(labels(.english).body(report(false), task: task), report(true).body)
        XCTAssertEqual(labels(.zhTW).body(report(true), task: task), report(false).body)
        XCTAssertTrue(labels(.english).body(report(false), task: task).contains("Result: 結果：茶\n已提交：x\n任務已中止。\nCommits: 01234567, abc"))
        task.unclaimedChanges = ["a、b", "c, d"]
        XCTAssertEqual(labels(.zhTW).body(report(false), task: task), report(false).body, "a file's own name keeps its marks")
        XCTAssertEqual(labels(.english).body(report(true), task: task), report(true).body)

        task.status = .failed; task.result = "已停止"; task.commits = []; task.unclaimedChanges = []
        XCTAssertTrue(labels(.english).body(report(false), task: task).hasPrefix("\(task.id.uuidString.lowercased()) · Ada · 茶 · failed\nResult: Stopped\nClaimed but"))
        task.status = .cancelled; task.result = ""
        XCTAssertEqual(labels(.zhTW).body(report(true), task: task), report(false).body)
        let saved = report(false)
        XCTAssertEqual(labels(.english).body(saved), saved.body, "the task is gone, so nobody knows which words are the member's")
        task.result = "rewritten later"
        XCTAssertEqual(labels(.english).body(saved, task: task), saved.body)
    }

    func testWhyATaskDidNotRunFollowsTheInterface() {
        var task = CommandTask(member: .codex, instruction: "i")
        for (line, zh, en) in [(CommandLogText.pathsRefused, "茶/a、../b", "茶/a, ../b"), (.pathsUnclear, "茶/a、b", "茶/a, b"), (.quotaUntil, "09:30", "09:30"),
                               (.quotaUnknown, nil, nil), (.quotaSampleEmpty, nil, nil)] as [(CommandLogText, String?, String?)] {
            let chinese = line.text([zh].compactMap { $0 }, english: false), english = line.text([en].compactMap { $0 }, english: true)
            for status in [CommandTaskStatus.waitingQuota, .failed, .interrupted] {
                task.status = status
                task.result = chinese; XCTAssertEqual(labels(.english).result(task), english)
                task.result = english; XCTAssertEqual(labels(.zhTW).result(task), chinese)
            }
            task.status = .done
            task.result = chinese; XCTAssertEqual(labels(.english).result(task), chinese, "the member's report")
        }
        task.status = .failed; task.result = CommandLogText.goalReached.text(english: false)
        XCTAssertEqual(labels(.english).result(task), task.result, "the app never saves this as a result")
    }

    // MARK: Live show

    func testLiveReasonsFollowTheInterface() {
        for reason in OBSLocalReason.allCases {
            english(OBSFailure.client(.requestFailed("StopStream", reason.rawValue)).displayText(language: .english))
            XCTAssertTrue(OBSFailure.client(.requestFailed("StopStream", reason.rawValue)).displayText(language: .zhTW).contains(reason.rawValue))
        }
        XCTAssertTrue(OBSFailure.client(.requestFailed("x", "場景忙線")).displayText(language: .english).contains("場景忙線"), "OBS's own comment")
        english(LiveStageIssue.client(.notAuthenticated(VTSError.declined)).displayText(language: .english))
        for cause in [LiveStageIssue.client(.disconnected), .client(.notAuthenticated(VTSError.declined)), .other(FailureNote.stopped.text())] {
            english(LiveStageIssue.armParameter(name: "arm", cause: cause).displayText(language: .english))
        }
        let live = LivePresentation(language: .english)
        english(live.note(.received(AgentNote.subAgentStarted.text())))
        XCTAssertEqual(LivePresentation(language: .zhTW).note(.agentExited(name: "Ada", reason: "exited (9)")), "Ada 的 agent 已結束：程式已結束（9）")
        english(live.text(.agentFailed(name: "Ada", cause: AgentSessionError.serverListFailed)))
    }

    // MARK: Members

    func testTemplateMottoFollowsTheInterfaceUntilItIsEdited() {
        let english = NamePresentation(language: .english), chinese = NamePresentation(language: .zhTW)
        for template in MemberTemplate.all {
            for saved in [template.motto, template.motto(in: .english)] {
                XCTAssertEqual(english.quoted(motto: saved), "“\(template.motto(in: .english))”")
                XCTAssertEqual(chinese.quoted(motto: saved), "「\(template.motto)」")
            }
        }
        XCTAssertEqual(english.motto("我自己寫的"), "我自己寫的")
    }
}
