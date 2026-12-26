import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

/// Use ASCII fixtures when detecting untranslated templates. Member names, paths, model text
/// and provider diagnostics may legitimately use another language and are checked separately.
final class BilingualPresentationTests: XCTestCase {
    private let failure = NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "offline"])

    private func english(_ strings: [String], file: StaticString = #filePath, line: UInt = #line) {
        for value in strings {
            XCTAssertFalse(value.isEmpty, file: file, line: line)
            XCTAssertNil(value.range(of: #"\p{sc=Han}"#, options: .regularExpression), value, file: file, line: line)
        }
    }

    func testRoomAndScheduleIncludeTheOriginalTextAndPaths() {
        let room = RoomPresentation(language: .english)
        let reasons: [RoomRejection] = [.meetingInProgress, .invalidRoomMessage, .noEnabledMember,
            .missingMaterial, .tooFewMembers, .missingFolder(path: "/tmp/ref"), .peerReviewTooLong,
            .invalidDeliberationMessage]
        english(reasons.map { room.text(.rejected($0)) })
        let notices: [RoomNotice] = [.question(member: "A"), .waitingForOwner, .minutesReady,
                                     .imageReady(member: "B"), .roundtableReady, .reminder(name: "lunch")]
        english(notices.map(room.title))
        XCTAssertEqual(room.text(.reminder(name: "小茶", text: "第一行\n第二行")), "Reminder · 小茶: 第一行\n第二行")
        XCTAssertEqual(room.text(.rejected(.missingFolder(path: "/tmp/圖"))), "Folder not found: /tmp/圖")
        XCTAssertEqual(room.text(.summaryFailed(failure)), "Could not finish the summary: offline")
        XCTAssertEqual(room.text(.memberChatFailed(member: "B", cause: failure)), "B could not finish the chat message: offline")
        XCTAssertEqual(room.progress(.compressingContext), "Compressing context…")
        XCTAssertEqual(room.progress(.summarizingPreviousTopic), "Summarizing the previous topic…")
    }

    func testDeskBackupAndMemberActionsKeepParameters() {
        let desk = DeskPresentation(language: .english)
        english([desk.text(.unappliedChanges), desk.text(.revertedRound), desk.notification(.unfinished(member: "A")).title,
                 desk.notification(.unfinished(member: "A")).body])
        XCTAssertEqual(desk.text(.workspaceFailed(failure)), "Could not prepare the workspace: offline")
        XCTAssertEqual(desk.text(.applied(count: 1)), "Applied 1 file to the original folder.")
        XCTAssertEqual(desk.text(.applied(count: 3)), "Applied 3 files to the original folder.")
        XCTAssertEqual(desk.text(.undoFailed(failure)), "Could not undo: offline")
        XCTAssertEqual(desk.notification(.reply(member: "A", text: "原文")).body, "原文")
        let backup = BackupPresentation(language: .english)
        XCTAssertEqual(backup.text(.deleted), "Backup deleted.")
        XCTAssertEqual(backup.text(.deleteFailed(failure)), "Could not delete the backup: offline")
        let member = MemberPresentation(language: .english)
        english([member.text(.busy(.codex)), member.text(.imported(count: 1, disabled: 0)),
                 member.text(.nothingToPropose(member: "A")), member.text(.proposed(member: "A", count: 2)),
                 member.imageFailure(.unsupportedImage)])
        XCTAssertEqual(member.text(.proposalFailed(failure)), "Could not finish the memory proposal: offline")
        XCTAssertEqual(member.imageFailure(.unreadableOrTooLarge(maxBytes: 8_388_608)), "Images must be 8 MB or smaller.")
        let notice = member.notification(.init(member: "小茶", entries: ["茶", "書"]))
        XCTAssertEqual(notice.title, "小茶 suggested new memories")
        XCTAssertEqual(notice.body, "茶\n書")
    }

    func testUnknownMemberIsNamedInBothLanguages() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(MemberCard(agent: .codex))) as? [String: Any])
        object["executor"] = "Next 42"
        let card = try JSONDecoder().decode(MemberCard.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(card.unavailableNotice(in: .english).contains("“Next 42”"))
        XCTAssertTrue(card.unavailableNotice(in: .zhTW).contains("「Next 42」"))
        XCTAssertTrue(card.unavailableNotice(in: .english).contains("paused"))
    }

    func testProjectStagesAndSavedQuotaTextStaySeparate() {
        let en = ProjectPresentation(language: .english)
        let zh = ProjectPresentation(language: .zhTW)
        let stages: [ProjectStage] = [.planning(lead: "Ada"), .runningRound(7), .pauseRequested,
                                      .reporting(lead: "Ada"), .summarizing(lead: "Ada"), .answering(member: "Pat")]
        let original = ["Ada 正在寫方案……", "第 7 輪執行中……", "目前的任務做完後就暫停，不再派新任務。",
                        "Ada 正在整理本輪報告……", "Ada 正在寫整段工作總結……", "Pat 正在回答……"]
        for (stage, raw) in zip(stages, original) {
            XCTAssertEqual(stage.quotaLabel, raw)
            XCTAssertEqual(zh.progress(.stage(stage)), raw)
            XCTAssertEqual(zh.savedStage(raw), raw)
            english([en.progress(.stage(stage))])
            XCTAssertEqual(en.savedStage(raw), en.progress(.stage(stage)))
        }
        XCTAssertEqual(en.savedStage("裁定「匯入」的複核異議"), "resolving a review dispute over “匯入”")
        XCTAssertEqual(en.savedStage("custom 中文"), "custom 中文")
        XCTAssertEqual(en.savedQuotaMessage("原始原因"), "原始原因")
        english(["派新任務前", "專案工作", "執行任務「ABC」", "複核「ABC」"].map(en.savedStage))
        english([en.savedQuotaMessage("最新的官方額度顯示已用完，沒有派新任務給 TA。")])
    }

    func testProjectProgressAndNotificationsKeepBothTasks() {
        let en = ProjectPresentation(language: .english)
        let tasks: [ProjectTaskActivity] = [.working(member: "Ada", task: "one"), .fixing(member: "Ada", task: "two"),
            .reviewing(member: "Pat", task: "test"), .ruling(lead: "Pat", task: "check")]
        let text = en.progress(.tasks(Dictionary(uniqueKeysWithValues: tasks.map { (UUID(), $0) })))
        english([text, en.report(.unresolvedDisputes), en.report(.revisionRequired), en.report(.noTargetTask), en.report(.planInRevision), en.report(.openTasks), en.report(.questionFailed(detail: FailureNote.wrongPhase.text())), en.report(.noOpenRound),
                 en.legacy(.cannotSelectLead), en.legacy(.approvalRequired), en.legacy(.proposalUnconfirmed(failure))])
        XCTAssertEqual(text.split(separator: "\n").count, 4)
        XCTAssertTrue(text.contains("Ada is fixing “two”"))
        let notices: [ProjectNotice] = [.planReady(project: "P"), .dispute(project: "P", task: "T"),
            .awaitingAcceptance(project: "P", round: "R"), .completed(project: "P"),
            .quotaExhausted(member: "Ada", project: "P"), .quotaRecovered(member: "Ada", project: "P")]
        for notice in notices {
            let result = en.notification(notice)
            english([result.title, result.body])
            XCTAssertTrue(result.body.contains("P"))
        }
        XCTAssertTrue(en.notification(.quotaRecovered(member: "A", project: "P")).body.contains("Continue"))
    }

    func testShowAndBodyKeepTimingAndOriginalContent() {
        let live = LivePresentation(language: .english)
        let reports: [LiveReport] = [.invalidAudienceMessage(messageLimit: 500, nameLimit: 40),
            .invalidInterjection(limit: 8_000), .interjectionAccepted, .noHosts, .topicRequired,
            .quotaExhausted(.codex), .replyFailed(.claude), .missingBody, .bodyUnavailable(failure),
            .agentFailed(name: "Pat", cause: failure), .agentExited(name: "Pat", reason: "exited (3)"),
            .nobodyCanSpeak(name: "Pat", reason: "Not logged in"), .turnTimedOut(name: "A", seconds: 7)]
        english(reports.map(live.text))
        XCTAssertTrue(live.text(.invalidInterjection(limit: 8_000)).contains("8,000"))
        XCTAssertEqual(live.text(.agentExited(name: "小茶", reason: "exited (3)")), "Show stopped because the agent for 小茶 quit: exited (3)")
        XCTAssertEqual(live.text(.turnTimedOut(name: "小茶", seconds: 120)), "Show stopped. 小茶 did not finish the turn within 2 min.")
        XCTAssertEqual(live.text(.nobodyCanSpeak(name: "小茶", reason: "Not logged in")),
                       "Show stopped because no one could speak for several turns. 小茶: Not logged in")
        XCTAssertEqual(live.note(.turnFailed(reason: "Not logged in")), "This turn failed: Not logged in")
        XCTAssertEqual(live.note(.received("原文")), "原文")
        XCTAssertEqual(live.note(.agentExited(name: "Tea", reason: "錯誤")), "The agent for Tea exited: 錯誤")
        XCTAssertEqual(live.note(.silentTurn), "No speech this turn.")
    }

    func testOBSFailuresAndWarningsRespectOutputAndOriginalDetail() {
        let en = OBSPresentation(language: .english)
        let scenes: [OBSSceneStatus] = [.notConnected, .building, .ready(scene: "Test"),
            .missingSources([.init(host: "Tea", stream: "source")]), .failed(.client(.authenticationFailed))]
        english(scenes.map(en.scene))
        let states: [OBSOutputStatus] = [.awaitingStart, .active([.record, .stream]), .stopping, .awaitingStop,
                                         .disconnected, .stopped([.record, .stream]), .confirmed]
        english(states.map(en.output))
        let warnings: [OBSWarning] = [.notConnected, .openingDelayed, .missingScene("Testing"), .sceneUnconfirmed("Testing"),
            .statusUnavailable(.record, .client(.disconnected)), .startPending(.stream),
            .startRejected(.record, reason: "test"), .verifyStopped([.stream, .record]),
            .inputUpdateFailed(name: OBSProtocol.audioInput, cause: .client(.timedOut("Read"))),
            .inputUpdateFailed(name: "Caption", cause: .client(.requestFailed("Set", "fail")))]
        english(warnings.map(en.warning))
        XCTAssertTrue(en.warning(.missingScene("茶")).contains("“茶”"))
        XCTAssertTrue(en.warning(.missingScene("茶")).contains("Build or repair the scene"))
        XCTAssertEqual(en.warning(.startRejected(.stream, reason: "測試")), "OBS did not start streaming: 測試")
        XCTAssertEqual(en.output(.active([.record, .stream])), "Active: recording and streaming")
        let errors: [OBSError] = [.unexpected("bytes"), .authenticationFailed, .inputNotFound("A"),
            .sceneNotFound("Test"), .disconnected, .timedOut("Write"), .requestFailed("Type", "detail")]
        english(errors.map { OBSFailure.client($0).displayText(language: .english) })
        XCTAssertEqual(OBSFailure.client(.sceneNotFound("detail")).displayText(language: .english),
                       "OBS rejected SetCurrentProgramScene: detail")
    }

    func testStageLaunchAndConnectionMessagesRetainParameters() {
        let issues: [LiveStageIssue] = [.armParameter(name: "arm", cause: .other("failed")), .modelUnavailable,
            .modelBusy(code: 154), .reconnectTimedOut, .client(.api(code: 99, message: "fail")),
            .client(.notAuthenticated("reason")), .client(.timedOut("type")), .client(.disconnected),
            .client(.unexpectedResponse("type")), .client(.unknownHotkey("action")), .client(.needsApproval),
            .launcher(.notInstalled), .launcher(.launchFailed("reason")), .launcher(.portNeverOpened(8017))]
        english(issues.map { $0.displayText(language: .english) })
        XCTAssertTrue(LiveStageIssue.modelBusy(code: 154).displayText(language: .english).contains("154"))
        XCTAssertTrue(LiveStageIssue.launcher(.portNeverOpened(8017)).displayText(language: .english).contains("8017"))
        XCTAssertEqual(LiveStageLaunch.opening(port: 8017).displayText(language: .english), "Opening VTube Studio on port 8017…")
        XCTAssertEqual(LiveStageLaunch.checking.displayText(language: .english), "Checking VTube Studio…")
        XCTAssertEqual(LiveStageIssue.other("原文").displayText(language: .english), "原文")
    }

    func testOnlyApplicationMarkersAndActivePlaceholdersAreTranslated() {
        let original = "直播模式開始：主題。甲。逐輪人工可停止；關閉程式後不會自動續播。"
        var entry = RoomEntry(speaker: .system, displayName: "AIROOM LIVE", body: original)
        XCTAssertEqual(entry.displayedBody(language: .zhTW), original)
        XCTAssertTrue(entry.displayedBody(language: .english).hasPrefix("Show started: 主題。甲."))
        XCTAssertEqual(entry.body, original)
        for role in [Speaker.user, .assistant] {
            let message = RoomEntry(speaker: role, displayName: "AIROOM LIVE", body: original)
            XCTAssertEqual(message.displayedBody(language: .english), original)
        }
        entry.body = "直播結束：已完成 3 輪。需要時可再次手動開始。"
        XCTAssertEqual(entry.displayedBody(language: .english), "Show ended. Turns completed: 3. You can start another show manually.")
        entry.body = "直播結束：已完成 三 輪。需要時可再次手動開始。"
        XCTAssertEqual(entry.displayedBody(language: .english), entry.body)
        let note = RoomEntry(speaker: .system, displayName: "AIROOM", body: "已帶入上一個話題的摘要，成員不用從頭了解。")
        XCTAssertEqual(note.displayedBody(language: .english), "The previous topic summary is available to members.")
        for (text, translated) in [("正在想……", "Thinking…"), ("正在整理會議紀要……", "Preparing meeting notes…"),
                                   ("準備發言……", "Preparing to speak…")] {
            var line = RoomEntry(speaker: .assistant, agent: .codex, displayName: "Tea", body: text,
                                 delivery: .inProgress, isMinutes: text.contains("會議"))
            XCTAssertEqual(line.displayedBody(language: .english), translated)
            line.delivery = .completed
            XCTAssertEqual(line.displayedBody(language: .english), text)
        }
    }

    func testMemberLabelsAndExamplesFollowTheSelectedLanguage() {
        let en = MemberPresentation(language: .english)
        let zh = MemberPresentation(language: .zhTW)
        XCTAssertEqual(Talkativeness.allCases.map(en.talkativeness), ["Quiet", "Normal", "Chatty"])
        XCTAssertEqual(MemorySource.allCases.map(en.source), ["Manual", "Imported", "Member suggestion"])
        XCTAssertEqual(RoutinePeriod.allCases.map { en.routine($0).title }, ["Morning", "Daytime", "Evening", "Night"])
        english(RoutinePeriod.allCases.map { en.routine($0).example })
        for period in RoutinePeriod.allCases {
            XCTAssertEqual(zh.routine(period).title, period.title)
            XCTAssertEqual(zh.routine(period).example, period.example)
        }
        for value in Talkativeness.allCases { XCTAssertEqual(zh.talkativeness(value), value.title) }
        for source in MemorySource.allCases { XCTAssertEqual(zh.source(source), source.title) }
    }

    func testQuotaSentenceSeparatesTheResetWithoutDoublingPunctuation() {
        let en = ProjectPresentation(language: .english)
        let zh = ProjectPresentation(language: .zhTW)
        let task = "執行任務「X」"
        XCTAssertEqual(en.stoppedAt(task) + "Expected back", "Stopped at: working on “X”. Expected back")
        XCTAssertEqual(en.stoppedAt("第 2 輪執行中……"), "Stopped at: Running round 2… ")
        XCTAssertEqual(en.stoppedAt("Already done."), "Stopped at: Already done. ")
        XCTAssertEqual(zh.stoppedAt(task), "停在：執行任務「X」。")
    }

    func testLiveStopAndImageProgressAreLimitedToTheirOriginalContext() {
        let note = "直播停止；本輪結果未轉交。"
        var stopped = RoomEntry(speaker: .assistant, agent: .claude, displayName: "Tea", body: note, delivery: .interrupted)
        XCTAssertEqual(stopped.displayedBody(language: .english, live: true), "Show stopped. This turn was not passed on.")
        XCTAssertEqual(stopped.displayedBody(language: .zhTW, live: true), note)
        XCTAssertEqual(stopped.displayedBody(language: .english), note)
        XCTAssertEqual(stopped.body, note)
        stopped.speaker = .user
        XCTAssertEqual(stopped.displayedBody(language: .english, live: true), note)
        stopped.speaker = .assistant
        stopped.delivery = .completed
        XCTAssertEqual(stopped.displayedBody(language: .english, live: true), note)
        var drawing = RoomEntry(speaker: .assistant, agent: .codex, displayName: "Tea", body: "正在畫圖……",
                                delivery: .inProgress, isImageRequest: true)
        XCTAssertEqual(drawing.displayedBody(language: .english), "Drawing…")
        XCTAssertEqual(drawing.displayedBody(language: .zhTW), drawing.body)
        drawing.isImageRequest = false
        XCTAssertEqual(drawing.displayedBody(language: .english), drawing.body)
        drawing.isImageRequest = true
        drawing.delivery = .completed
        XCTAssertEqual(drawing.displayedBody(language: .english), drawing.body)
    }
}
