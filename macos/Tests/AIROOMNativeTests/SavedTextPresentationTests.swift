import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

/// What the app saved in Chinese, read in an English interface. Saved text, model input and
/// everything a person or a member wrote stay as they are.
@MainActor
final class SavedTextPresentationTests: XCTestCase {
    private let en = SystemNotePresentation(language: .english)
    private let zh = SystemNotePresentation(language: .zhTW)

    private func hasChinese(_ text: String) -> Bool {
        text.range(of: "[\\u3000-\\u303F\\u4E00-\\u9FFF\\uFF00-\\uFFEF]", options: .regularExpression) != nil
    }

    private func english(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.isEmpty, file: file, line: line)
        XCTAssertFalse(hasChinese(text), text, file: file, line: line)
    }

    private func sample<Note: NoteTemplate>(_ note: Note, first: String = "Codex", rest: String = "detail") -> String {
        switch note.rawValue.components(separatedBy: "%@").count - 1 {
        case 0: return note.text()
        case 1: return note.text(first)
        case 2: return note.text(first, rest)
        default: return note.text(first, rest, rest)
        }
    }

    private func reply(_ body: String, _ delivery: RoomDelivery, minutes: Bool = false) -> RoomEntry {
        RoomEntry(speaker: .assistant, agent: .codex, displayName: "Tea", body: body, delivery: delivery, isMinutes: minutes)
    }

    // MARK: Coverage

    func testEverySavedNoteAndFailureHasEnglishAndKeepsItsDetails() {
        for note in SystemNote.allCases {
            let number = note == .showEnded, saved = sample(note, first: number ? "3" : "Codex")
            let shown = en.text(saved, among: SystemNote.allCases)
            english(shown)
            if note.rawValue.contains("%@") { XCTAssertTrue(shown.contains(number ? "3" : "Codex"), shown) }
            XCTAssertEqual(zh.text(saved, among: SystemNote.allCases), saved)
        }
        for note in FailureNote.allCases {
            let saved = sample(note, rest: "42")
            let shown = en.failure(saved)
            english(shown)
            XCTAssertNotEqual(shown, saved)
            if note.rawValue.contains("%@") { XCTAssertTrue(shown.contains("Codex"), shown) }
            // Two sentences are saved in both languages at once. The Chinese interface shows its half.
            let both = [FailureNote.secretInPrompt, .privatePath].contains(note)
            XCTAssertEqual(zh.failure(saved), both ? saved.components(separatedBy: " / ")[0] : saved)
        }
    }

    func testProgramAndServerMessagesStayVerbatim() {
        XCTAssertEqual(en.failure("伺服器忙線中"), "伺服器忙線中")
        XCTAssertEqual(en.failure(WorkspaceError.unsafeFile("沒有回覆").localizedDescription),
                       "Symbolic links, special files and unsafe paths are not allowed: 沒有回覆", "a file's own name")
        XCTAssertEqual(en.failure(WorkspaceError.unsafeFile(FailureNote.copyExists.text()).localizedDescription),
                       "Symbolic links, special files and unsafe paths are not allowed: This workspace already exists and was not overwritten")
        XCTAssertEqual(en.failure("連線逾時 執行失敗"), "連線逾時 執行失敗", "not a program the app runs")
        XCTAssertEqual(en.failure("Claude Code 執行失敗（exit 7）：額度不足\nretry later"), "Claude Code failed (exit 7): 額度不足\nretry later")
        XCTAssertEqual(en.failure("Codex 執行失敗（exit 1）：Codex 執行失敗"), "Codex failed (exit 1): Codex failed")
        XCTAssertEqual(en.failure("Claude 執行失敗：error_max_turns"), "Claude failed: error_max_turns")
        XCTAssertEqual(en.failure("DeepSeek Harness 沒有完成這一輪（aborted）"), "DeepSeek Harness did not complete this turn (aborted)")
        XCTAssertEqual(en.failure("Antigravity 沒有完成這一輪（未知狀態）"), "Antigravity did not complete this turn (unknown status)")
        XCTAssertTrue(en.failure("圖片尺寸太大：e.png（最多 6400 萬像素）。請縮小後重新附上。").contains("64 megapixels"))
    }

    // MARK: Needs attention

    func testEveryReminderFollowsTheLanguageAndKeepsNames() {
        let reasons: [AttentionReason] = [
            .signInUnsupported(members: ["Ada", "小茶"]), .signInNeeded(members: ["Ada", "Bo"]), .programMissing(members: ["Ada"]),
            .memoryProposed(member: "Ada", count: 1, first: "喜歡 tea"), .memoryProposed(member: "Ada", count: 2, first: "x"),
            .question(member: "Ada", room: "週會", text: "要選哪個？"), .handRaised(room: "週會"), .replyUnconfirmed(member: "Ada", room: "週會"),
            .roundtablePrepared(topic: "T"), .conclusionReady(topic: "T"), .planReady(project: "P"), .roundFinished(project: "P", round: "R"),
            .nextRound(project: "P"), .reviewDisputed(project: "P", task: "K"), .quotaExhausted(project: "P", member: "Ada"),
            .quotaRecovered(project: "P", member: "Ada"), .taskUnfinished(project: "P"), .projectStopped(project: "P"), .changesToReview(project: "P"), .runFailed(project: "P")
        ]
        let names = ["Ada", "小茶", "週會", "喜歡 tea", "要選哪個？"]
        for reason in reasons {
            let shown = AttentionPresentation(language: .english).text(reason)
            english(names.reduce(shown.title) { $0.replacingOccurrences(of: $1, with: "N") })
            english(names.reduce(shown.detail) { $0.replacingOccurrences(of: $1, with: "N") })
            let chinese = AttentionPresentation(language: .zhTW).text(reason)
            XCTAssertEqual(chinese.title, reason.chinese.title)
            XCTAssertEqual(chinese.detail, reason.chinese.detail)
        }
        let question = AttentionPresentation(language: .english).text(reasons[5])
        XCTAssertEqual(question.title, "Ada asked you a question in “週會”")
        XCTAssertEqual(question.detail, "要選哪個？")
        XCTAssertEqual(AttentionPresentation(language: .english).text(reasons[0]).title, "Ada, 小茶 · Unsupported sign-in format")
        XCTAssertEqual(AttentionPresentation(language: .english).text(reasons[3]).title, "Ada suggested 1 memory")
        XCTAssertEqual(AttentionPresentation(language: .english).text(reasons[4]).title, "Ada suggested 2 memories")
    }

    // MARK: Waiting reasons

    func testWaitingReasonsAreTranslatedOnScreenAndInTheNotification() {
        let room = RoomPresentation(language: .english)
        for note in [SystemNote.chatPaused, .memberUnfinished, .discussionStopped, .nothingToAdd, .handRaised, .meetingEnded] {
            let saved = sample(note, first: "小茶")
            english(en.waitingReason(saved).replacingOccurrences(of: "小茶", with: "N"))
            XCTAssertEqual(room.body(.waitingForOwner, saved), en.waitingReason(saved))
            XCTAssertEqual(zh.waitingReason(saved), saved)
            XCTAssertEqual(room.body(.question(member: "A"), saved), saved, "a member's own question")
            XCTAssertEqual(room.body(.minutesReady, saved), saved)
        }
        XCTAssertEqual(en.waitingReason("舊版留下的原因"), "舊版留下的原因")
        XCTAssertEqual(room.body(.waitingForOwner, "週會"), "週會", "without a reason the notification names the room")
    }

    // MARK: Transcript lines

    func testStoppedAndFailedRepliesAreTranslatedOnlyInTheirOwnState() {
        let saved = ["已停止，這則回覆沒有轉交。", "已停止；這則回覆沒有轉交。", "結果待核對: 已停止",
                     "圖片沒有完成，沒有自動重送：Codex 的圖片生成額度已用完，請等額度恢復後再試。", "未完成：已停止"]
        for text in saved {
            for delivery in [RoomDelivery.interrupted, .failed] {
                let entry = reply(text, delivery)
                english(entry.displayedBody(language: .english))
                XCTAssertEqual(entry.displayedBody(language: .zhTW), text)
                XCTAssertEqual(entry.body, text)
            }
            XCTAssertEqual(reply(text, .completed).displayedBody(language: .english), text, "a member said it")
            XCTAssertEqual(reply(text, .inProgress).displayedBody(language: .english), text)
            XCTAssertEqual(RoomEntry(speaker: .user, displayName: "你", body: text, delivery: .failed).displayedBody(language: .english), text)
        }
        XCTAssertEqual(reply("結果待核對: 伺服器忙線中", .failed).displayedBody(language: .english), "Result needs checking: 伺服器忙線中")
        XCTAssertEqual(reply("直播回覆未確認：已停止", .interrupted).displayedBody(language: .english, live: true), "Reply not confirmed: Stopped")
        XCTAssertEqual(reply("直播回覆未確認：已停止", .completed).displayedBody(language: .english, live: true), "直播回覆未確認：已停止")
        for note in [SystemNote.everyonePassed, .everyoneAgreed, .discussionEnded] {
            english(RoomEntry(speaker: .system, displayName: "AIROOM", body: note.text()).displayedBody(language: .english))
            XCTAssertEqual(reply(note.text(), .completed).displayedBody(language: .english), note.text())
        }
    }

    func testDeskRepliesAreTranslatedUnlessTheMemberSaidIt() {
        let failed = "執行失敗／結果尚待確認: 已停止", running = "執行中……若中斷，請自行確認是否已完成。"
        func message(_ body: String, _ delivery: RoomDelivery?, model: String? = nil, role: MessageRole = .assistant) -> ChatMessage {
            ChatMessage(role: role, body: body, modelUsed: model, delivery: delivery)
        }
        XCTAssertEqual(message(failed, .failed).displayedBody(language: .english), "Failed / Outcome Unknown: Stopped")
        XCTAssertEqual(message(failed, nil).displayedBody(language: .english), "Failed / Outcome Unknown: Stopped", "saved before the status existed")
        XCTAssertEqual(message(running, .inProgress).displayedBody(language: .english), "Running… If interrupted, verify the result manually.")
        XCTAssertEqual(message("Failed / Outcome Unknown: offline", .failed).displayedBody(language: .zhTW), "執行失敗／結果尚待確認: offline")
        XCTAssertEqual(message(failed, .failed).displayedBody(language: .zhTW), failed)
        for text in [failed, running] {
            XCTAssertEqual(message(text, .completed).displayedBody(language: .english), text)
            XCTAssertEqual(message(text, nil, model: "m").displayedBody(language: .english), text)
            XCTAssertEqual(message(text, nil, role: .user).displayedBody(language: .english), text)
        }
        XCTAssertEqual(message("一半的回覆", .inProgress).displayedBody(language: .english), "一半的回覆")
    }

    func testDefaultSpeakerNamesFollowTheLanguageButChosenNamesDoNot() {
        func name(_ value: String, _ speaker: Speaker = .user, _ language: InterfaceLanguage = .english) -> String {
            RoomEntry(speaker: speaker, displayName: value, body: "x").displayedSpeaker(language: language)
        }
        XCTAssertEqual([name("你"), name("使用者"), name("定時任務"), name("柑橘")], ["You", "User", "Schedule", "柑橘"])
        XCTAssertEqual([name("You", .user, .zhTW), name("你", .user, .zhTW), name("使用者", .user, .zhTW)], ["你", "你", "使用者"])
        XCTAssertEqual(name("你", .assistant), "你", "a member may use any name")
    }

    // MARK: Schedules, reviews and projects

    func testScheduleOutcomesAndLeadNotes() {
        XCTAssertEqual(en.scheduleOutcome("已送到「週會」。"), "Sent to “週會”.")
        for saved in ["排程已全部暫停，這次跳過。", "找不到原本的聊天室，沒有送出。", "已提醒。", "已超過排程寬限時間，這次跳過，不會補發。",
                      "房間忙碌，寬限時間內未能送出，這次跳過。", "房間未在寬限時間內接收訊息，這次跳過。", "直播房間未在寬限時間內接收訊息，這次跳過。"] {
            english(en.scheduleOutcome(saved))
            XCTAssertEqual(zh.scheduleOutcome(saved), saved)
        }
        XCTAssertEqual(zh.scheduleOutcome("The grace period expired. This run was skipped."), "已超過排程寬限時間，這次跳過，不會補發。")
        XCTAssertEqual(en.leadNote("Ada（負責人）傾向支持作者：理由充分"), "Ada (lead) leans toward the author: 理由充分")
        XCTAssertEqual(en.leadNote("負責人 Ada 沒有完成裁定：已停止"), "Ada, the lead, did not finish the ruling: Stopped")
        XCTAssertEqual(en.leadNote("自己寫的備註"), "自己寫的備註")
    }

    func testCommandRoomTranslatesOnlyTheErrorInItsLines() {
        let labels = CommandRoomLabels(language: .english) { _ in "Ada" }
        var task = CommandTask(member: .codex, instruction: "已停止")
        task.status = .failed
        task.result = "已停止"
        let body = CommandRoomReplies(english: true) { _ in "Ada" }.detail(task)
        let entry = CommandEntry(kind: .taskResult, body: body, at: Date())
        XCTAssertEqual(labels.result(task), "Stopped")
        XCTAssertTrue(labels.body(entry, task: task).hasSuffix("Result: Stopped"), labels.body(entry, task: task))
        XCTAssertEqual(CommandRoomLabels(language: .zhTW) { _ in "Ada" }.body(entry, task: task),
                       CommandRoomReplies(english: false) { _ in "Ada" }.detail(task))
        task.status = .done
        XCTAssertEqual(labels.result(task), "已停止", "a member's report")
        XCTAssertEqual(labels.body(entry, task: task), body)
        XCTAssertEqual(labels.body(entry), body)
        let stopped = CommandEntry(kind: .system, body: "The commander could not continue · 已停止", at: Date())
        XCTAssertEqual(labels.body(stopped), "The commander could not continue · Stopped")
        XCTAssertEqual(labels.body(CommandEntry(kind: .system, body: "a · 伺服器忙線中", at: Date())), "a · 伺服器忙線中")
        XCTAssertEqual(labels.body(CommandEntry(kind: .commander, body: "a · 已停止", at: Date())), "a · 已停止")
        XCTAssertEqual(CommandNotice(kind: .resumeFailed(detail: "已停止"), language: .english).message.body, "Stopped")
        XCTAssertEqual(CommandNotice(kind: .resumeFailed(detail: "已停止"), language: .zhTW).message.body, "已停止")
        XCTAssertEqual(CommandRoomIssue(kind: .operationFailed(detail: "已停止"), language: .english).displayText, "Stopped")
    }

    func testBlockedInputAndMissingProgramsAreExplained() {
        english(LivePresentation(language: .english).text(.inputRejected(PrivacyError.sensitivePrompt)))
        english(ProjectPresentation(language: .english).failure(WorkspaceError.exceedsLimit("a")))
        XCTAssertEqual(LivePresentation(language: .zhTW).text(.inputRejected(PrivacyError.sensitivePrompt)),
                       "偵測到疑似 API Key、Token 或私鑰。請先移除機密資訊再送出。")
        XCTAssertEqual(LivePresentation(language: .zhTW).failure(PrivacyError.blockedPath("a / b")), "禁止存取機密檔案：a / b")
    }

    func testProjectLabelsCoverEveryStepStateAndLevel() {
        let labels = ProjectLabels(language: .english), chinese = ProjectLabels(language: .zhTW)
        for step in FlowStep.allCases {
            english(labels.step(step))
            XCTAssertEqual(chinese.step(step), step.title)
        }
        for status in [FlowTaskStatus.pending, .running, .reviewing, .fixing, .done, .failed, .disputed] {
            english(labels.status(status))
            XCTAssertTrue(hasChinese(chinese.status(status)), "the raw value was shown before")
        }
        for level in ReviewLevel.allCases {
            english(labels.review(level).title); english(labels.review(level).detail)
            XCTAssertEqual(chinese.review(level).title, level.title)
            XCTAssertEqual(chinese.review(level).detail, level.detail)
        }
        for step in TeamProjectStep.allCases { english(labels.legacyStep(step)); XCTAssertTrue(hasChinese(chinese.legacyStep(step))) }
        for kind in RoundtableKind.allCases {
            let shown = RoomPresentation(language: .english).roundtable(kind)
            english(shown.title); english(shown.detail)
            XCTAssertEqual(RoomPresentation(language: .zhTW).roundtable(kind).title, kind.title)
        }
    }

    func testTaskAndOlderProjectFailures() {
        let project = ProjectPresentation(language: .english)
        var task = FlowTask(key: "t", roundKey: "r", title: "T", member: .codex, goal: "g")
        task.status = .failed; task.failedAt = .reviewing
        task.error = "審查失敗／結果不明\n原文 raw"
        XCTAssertEqual(project.taskFailureSummary(task), "Review failed / outcome unknown")
        XCTAssertEqual(ProjectPresentation.taskFailure(task).detail, "原文 raw")
        task.failedAt = nil
        task.error = "和同一輪另一項任務改到同一個檔案（a.txt、b.txt），沒有合併。按「繼續」會在最新的副本上重做這項任務。"
        english(project.taskFailureSummary(task))
        XCTAssertTrue(project.taskFailureSummary(task).contains("a.txt, b.txt"))
        XCTAssertEqual(ProjectPresentation(language: .zhTW).taskFailureSummary(task), task.error)
        XCTAssertEqual(project.report(.paused(detail: "已停止")), "Project paused: Stopped")

        var older = ProjectRecord(title: "P", originalFolder: "/tmp", phase: .executing, report: "正在副本中執行，尚未觸碰原資料夾。")
        english(project.legacyReport(older))
        older.phase = .failed
        older.report = "任務中斷／失敗，結果未確認: 已停止. 請檢查工作副本，不要直接套用。"
        XCTAssertEqual(project.legacyReport(older), "Task interrupted / failed; result unconfirmed: Stopped. Inspect the working copy before applying changes.")
        older.phase = .reviewing
        XCTAssertEqual(project.legacyReport(older), older.report, "a finished report is the member's own text")
        XCTAssertEqual(project.legacyReview("審查失敗／結果不明: offline"), "Review failed / outcome unknown: offline")
        XCTAssertEqual(project.legacyReview("這裡要改"), "這裡要改")
    }
}
