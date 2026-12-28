import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

/// Names the app gave itself and the records a project posts, read in an English interface.
/// Names, plans, reports and opinions people wrote stay as they are.
@MainActor
final class SavedNamePresentationTests: XCTestCase {
    private let en = NamePresentation(language: .english)
    private let zh = NamePresentation(language: .zhTW)

    private func hasChinese(_ text: String) -> Bool {
        text.range(of: "[\\u3000-\\u303F\\u4E00-\\u9FFF\\uFF00-\\uFFEF]", options: .regularExpression) != nil
    }

    func testAppNamesFollowTheLanguageAndChosenNamesDoNot() {
        let shown: [(String, String, String)] = [
            (en.topic("新話題"), zh.topic("新話題"), "New topic"), (en.room("茶歇室"), zh.room("茶歇室"), "Lounge"),
            (en.room("直播間"), zh.room("直播間"), "Live room"), (en.room("討論室 3"), zh.room("討論室 3"), "Discussion 3"),
            (en.room("圓桌：茶單 %@"), zh.room("圓桌：茶單 %@"), "Roundtable: 茶單 %@"), (en.room("專案：網站"), zh.room("專案：網站"), "Project: 網站"),
            (en.round("第 2 輪"), zh.round("第 2 輪"), "Round 2"), (en.task("任務 4"), zh.task("任務 4"), "Task 4"),
            (en.task("依驗收意見修正"), zh.task("依驗收意見修正"), "Changes from your review"),
            (en.speaker("定時主持"), zh.speaker("定時主持"), "Scheduled host")
        ]
        for (english, _, expected) in shown { XCTAssertEqual(english, expected) }
        XCTAssertEqual(shown.map(\.1), ["新話題", "茶歇室", "直播間", "討論室 3", "圓桌：茶單 %@", "專案：網站", "第 2 輪", "任務 4", "依驗收意見修正", "定時主持"])
        for chosen in ["討論室 茶", "我的茶歇室", "週會"] { XCTAssertEqual(en.room(chosen), chosen) }
        XCTAssertEqual(en.round("第 一 輪"), "第 一 輪")
        XCTAssertEqual(en.task("任務 首頁"), "任務 首頁")
        XCTAssertEqual(en.topic("茶歇室"), "茶歇室", "a room's name says nothing about a topic")
    }

    func testRoomsNamedInAnEnglishInterfaceAreShownInChinese() {
        XCTAssertEqual(AppName.discussionRoom.text("3", in: .english), "Discussion 3")
        XCTAssertEqual(AppName.discussionRoom.text("3", in: .zhTW), "討論室 3")
        XCTAssertEqual(zh.room("Discussion 3"), "討論室 3")
        XCTAssertEqual(en.room("Discussion 3"), "Discussion 3")
        XCTAssertEqual(zh.room("Discussion of tea"), "Discussion of tea", "someone wrote it")
        XCTAssertEqual(AppName.commandRoom.text(in: .english), "Command room")
        XCTAssertEqual(AppName.commandRoom.text(in: .zhTW), "指揮室")
        XCTAssertEqual(zh.commandRoom("Command room"), "指揮室")
        XCTAssertEqual(en.commandRoom("指揮室"), "Command room")
        XCTAssertEqual(en.commandRoom("茶歇室"), "茶歇室")
        XCTAssertEqual(zh.room("Lounge"), "Lounge", "the app saves this one in Chinese")
        for reason in [AttentionReason.question(member: "A", room: "Discussion 3", text: "Discussion 3"), .handRaised(room: "Discussion 3"),
                       .replyUnconfirmed(member: "A", room: "Discussion 3")] {
            XCTAssertTrue(AttentionPresentation(language: .zhTW).text(reason).title.contains("「討論室 3」"))
            XCTAssertTrue(AttentionPresentation(language: .english).text(reason).title.contains("“Discussion 3”"))
        }
        XCTAssertEqual(AttentionPresentation(language: .zhTW).text(.question(member: "A", room: "Discussion 3", text: "Discussion 3")).detail,
                       "Discussion 3", "the member's question")
        XCTAssertEqual(SystemNotePresentation(language: .zhTW).scheduleOutcome(SystemNote.scheduleSent.text("Discussion 3")), "已送到「討論室 3」。")
        for kind in [CommandNotice.Kind.commanderStopped(room: "指揮室"), .budgetExhausted(room: "指揮室"), .reportedDone(room: "指揮室")] {
            XCTAssertEqual(CommandNotice(kind: kind, language: .english).message.body, "Command room")
            XCTAssertEqual(CommandNotice(kind: kind, language: .zhTW).message.body, "指揮室")
        }
    }

    /// The compiler asks for the English of a new name, not for a screen that uses it.
    func testEveryAppNameIsShownInEnglishSomewhere() {
        let screens = [en.topic, en.room, en.commandRoom, en.round, en.task, en.speaker, en.memoryOrigin]
        for name in AppName.allCases where name != .anonymousViewer {
            let saved = name.rawValue.replacingOccurrences(of: "%@", with: "1")
            let shown = screens.map { $0(saved) }.filter { $0 != saved }
            XCTAssertEqual(shown.count, 1, "\(name)")
            XCTAssertFalse(shown.contains(where: hasChinese), "\(name)")
        }
        let viewer = RoomEntry(speaker: .user, displayName: "觀眾 · \(AppName.anonymousViewer.text())", body: "hi")
        XCTAssertEqual(viewer.liveSpeaker(language: .english), "Viewer · Anonymous")
    }

    func testRenamingAnUntouchedTopicToItselfKeepsItUntouched() {
        XCTAssertEqual(en.savedTopic("New topic"), TopicNaming.defaultTitle)
        XCTAssertEqual(en.savedTopic("Tea"), "Tea")
        XCTAssertEqual(zh.savedTopic("新話題"), TopicNaming.defaultTitle)
        XCTAssertEqual(zh.savedTopic("New topic"), "New topic")
    }

    func testMemorySourcesKeepWhatTheyName() {
        XCTAssertEqual(en.memoryOrigin("小茶 · 話題「茶單」"), "小茶 · topic “茶單”")
        XCTAssertEqual(en.memoryOrigin("Tea · 話題「新話題」"), "Tea · topic “New topic”")
        XCTAssertEqual(en.memoryOrigin("Codex 記憶 · User Profile"), "Codex memory · User Profile")
        XCTAssertEqual(en.memoryOrigin("Claude 記憶 · install"), "Claude memory · install")
        XCTAssertEqual(en.memoryOrigin("Claude 專案記憶：/Users/me/app"), "Claude project memory: /Users/me/app")
        XCTAssertEqual(en.memoryOrigin("Codex 記憶摘要：使用者畫像與偏好"), "Codex memory summary: user profile and preferences")
        XCTAssertEqual(en.memoryOrigin(""), "")
        XCTAssertEqual(zh.memoryOrigin("Codex 記憶 · x"), "Codex 記憶 · x")
    }

    func testQuotaWindowsKeepTheVendorsName() {
        func label(_ text: String, _ language: InterfaceLanguage = .english) -> String {
            QuotaPresentation(language: language).label(QuotaWindow(id: "x", label: text, usedPercent: 1, resetsAt: nil))
        }
        XCTAssertEqual(["5 小時", "每週", "每週 Opus", "每週 模型", "90 分鐘", "secondary"].map { label($0) },
                       ["5 hours", "Weekly", "Weekly Opus", "Weekly model limit", "90 min", "secondary"])
        XCTAssertEqual(label("額度 A · 每週"), "額度 A · Weekly")
        XCTAssertEqual(label("A · 每週 · 5 小時"), "A · 每週 · 5 hours")
        XCTAssertEqual(label("額度 A · 每週", .zhTW), "額度 A · 每週")
    }

    // MARK: Project records

    private let round = FlowRound(key: "r", title: "第 1 輪", goal: "g")
    private func card(_ text: String, _ language: InterfaceLanguage = .english) -> String { ProjectCardPresentation(language: language).text(text) }

    func testAcceptedWithRetainedFilesKeepsTheReasonUnderTheTranslatedHeading() {
        var accepted = round
        let note = "Kept 1 file.\n- old/file.txt (hard links)"
        accepted.retainedFilesNote = note
        let saved = ProjectFlowEngine.acceptanceCard(accepted, accepted: true)
        XCTAssertEqual(card(saved), "[Review · Round 1] Accepted.\n" + note)
        XCTAssertEqual(card(saved, .zhTW), saved)
        XCTAssertFalse(card(ProjectFlowEngine.acceptanceCard(accepted, accepted: false)).contains(note))
    }

    func testPlanCardsTranslateOnlyTheirHeadings() {
        let task = FlowTask(key: "t", roundKey: "r", title: "任務 1", member: .codex, goal: "g")
        func saved(_ objective: String, _ scope: String, _ items: [String]) -> String {
            ProjectFlowEngine.planCard(FlowPlan(objective: objective, scope: scope, deliverables: items, acceptance: items, rounds: [round], tasks: [task, task], version: 2))
        }
        let full = saved("Build it", "One page", ["a", "b"])
        XCTAssertEqual(card(full), "[Plan · version 2]\n\nBuild it\n\nScope: One page\n\nDeliverables: a、b\n\nAcceptance: a；b\n\nRounds: 1 · Tasks: 2")
        XCTAssertEqual(card(full, .zhTW), full)
        XCTAssertEqual(card(saved("Goal\n\n範圍：mine", "One page", [])), "[Plan · version 2]\n\nGoal\n\n範圍：mine\n\nScope: One page\n\nRounds: 1 · Tasks: 2",
                       "the goal is the plan's own text even when it looks like a heading")
        XCTAssertEqual(card(saved("範圍：mine", "", [])), "[Plan · version 2]\n\n範圍：mine\n\nRounds: 1 · Tasks: 2")
    }

    func testStartReviewReportAndSummaryCards() {
        for level in ReviewLevel.allCases {
            let shown = card(ProjectFlowEngine.startCard(version: 3, level: level, round: round, note: "先做 a\n再做 b"))
            XCTAssertTrue(shown.hasPrefix("[Start · Round 1] Plan version 3 approved. Review level: \(ProjectLabels(language: .english).review(level).title)."), shown)
            XCTAssertTrue(shown.hasSuffix("\nNote: 先做 a\n再做 b"), shown)
            XCTAssertFalse(hasChinese(card(ProjectFlowEngine.startCard(version: 3, level: level, round: round, note: ""))))
        }
        var reported = round
        reported.report = "完成 a\n\n【x】"
        XCTAssertEqual(card(ProjectFlowEngine.roundReportCard(reported)), "[Round 1 · Round report]\n\n完成 a\n\n【x】")
        XCTAssertEqual(card(ProjectFlowEngine.acceptanceCard(round, accepted: true)), "[Review · Round 1] Accepted and written back to the project folder.")
        XCTAssertEqual(card(ProjectFlowEngine.acceptanceCard(round, accepted: false, opinion: "改 b")), "[Review · Round 1] Rejected: 改 b")
        XCTAssertEqual(card(ProjectFlowEngine.completionCard("全部完成")), "[Work summary]\n\n全部完成")
        for own in ["【備註】請看", "範圍：a", "hello"] { XCTAssertEqual(card(own), own) }
    }

    func testRulingCardsKeepRequestsAndReasons() {
        let finding = FlowFinding(id: "f", severity: "must", location: "", request: "改 b")
        let task = FlowTask(key: "t", roundKey: "r", title: "依驗收意見修正", member: .codex, goal: "g")
        let rulings = [FlowRuling(finding: finding, reason: "r", verdict: .author, judge: .claude, note: "核實過"),
                       FlowRuling(finding: finding, reason: "r", verdict: .review, judge: .claude)]
        XCTAssertEqual(card(ProjectFlowEngine.rulingCard(task, rulings: rulings, names: [.claude: "小茶"])),
                       "[Ruling · Changes from your review] (ruled by 小茶, the lead)\n- For the author: 改 b\n  Reason: 核實過\n- Review upheld: 改 b")
        XCTAssertEqual(card(ProjectFlowEngine.rulingCard(task, rulings: [FlowRuling(finding: finding, reason: "r", verdict: .review)])),
                       "[Ruling · Changes from your review]\n- Review upheld: 改 b")
    }

    // MARK: Lines in someone's name

    func testAppLinesInConversationsAreTranslatedOnlyWhereTheAppWritesThem() {
        let picture = RoomImage(attachment: ChatAttachment(fileName: "a.png", kind: .image, mediaType: "image/png", byteCount: 1))
        var drawn = RoomEntry(speaker: .assistant, agent: .codex, displayName: "Tea", body: "畫好了。", delivery: .completed, isImageRequest: true)
        XCTAssertEqual(drawn.displayedBody(language: .english), "畫好了。", "no picture: the member said it")
        drawn.images = [picture]
        XCTAssertEqual(drawn.displayedBody(language: .english), "The image is ready.")
        XCTAssertEqual(drawn.displayedBody(language: .zhTW), "畫好了。")
        for kind in RoundtableKind.allCases {
            let topic = RoundtableTopic(title: "t", kind: kind, material: "m", members: [.claude, .codex], lead: .claude)
            let entry = RoomEntry(speaker: .user, displayName: "使用者", body: RoundtableFlow.deliberationOpening(topic))
            XCTAssertFalse(hasChinese(entry.displayedBody(language: .english)))
        }
    }

    func testAnUndoneTurnKeepsTheReplyAboveTheNote() {
        let note = "\n\n— 已撤銷這一輪的檔案變更 —", shown = "\n\n— File changes from this turn were undone —"
        let done = ChatMessage(role: .assistant, body: "改好了" + note, delivery: .completed)
        XCTAssertEqual(done.displayedBody(language: .english), "改好了" + shown)
        XCTAssertEqual(done.displayedBody(language: .zhTW), "改好了" + note)
        let failed = ChatMessage(role: .assistant, body: "執行失敗／結果尚待確認: 沒有回覆" + note, delivery: .failed)
        XCTAssertFalse(hasChinese(failed.displayedBody(language: .english)), failed.displayedBody(language: .english))
        let typed = ChatMessage(role: .user, body: "x" + note)
        XCTAssertEqual(typed.displayedBody(language: .english), "x" + note)
    }

    func testRemindersAndNoticesShowAppNamesInEnglish() {
        let reminder = AttentionPresentation(language: .english)
        for (reason, title) in [
            (AttentionReason.question(member: "小茶", room: "直播間", text: "?"), "小茶 asked you a question in “Live room”"),
            (.handRaised(room: "圓桌：茶單"), "Someone raised a hand in “Roundtable: 茶單”"),
            (.replyUnconfirmed(member: "小茶", room: "專案：網站"), "A result in “Project: 網站” needs checking"),
            (.roundFinished(project: "網站", round: "第 2 輪"), "“網站”: Round 2 is ready for your review"),
            (.reviewDisputed(project: "網站", task: "任務 2"), "“網站”: the review of “Task 2” is disputed and needs your ruling")
        ] { XCTAssertEqual(reminder.text(reason).title, title) }
        let projects = ProjectPresentation(language: .english)
        XCTAssertEqual(projects.notification(.dispute(project: "網站", task: "任務 2")).body, "網站: Task 2")
        XCTAssertEqual(projects.notification(.awaitingAcceptance(project: "網站", round: "第 2 輪")).body, "網站: Round 2")
        XCTAssertEqual(projects.preview("（這一側沒有這個檔案：新增或已刪除）"), "(No file on this side: it was added or deleted)")
        XCTAssertEqual(projects.preview("沒有回覆"), "沒有回覆", "a file may hold any of the app's sentences")
        XCTAssertEqual(RoomPresentation(language: .english).body(.waitingForOwner, "直播間"), "Live room")
        XCTAssertEqual(SystemNotePresentation(language: .english).text(SystemNote.scheduleSent.text("直播間"), among: [.scheduleSent]), "Sent to “Live room”.")
    }
}
