import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

final class ProjectPresentationTests: XCTestCase {
    private let zh = ProjectPresentation(language: .zhTW)
    private let en = ProjectPresentation(language: .english)
    private let failure = NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "disk full"])

    func testOversizedPlanRevisionExplainsWhatWasKeptAndHowToContinue() {
        let error = ProjectReport.paused(detail: FailureNote.planRevisionTooLong.text())
        let chinese = zh.report(error), english = en.report(error)
        XCTAssertTrue(chinese.contains("未送出") && chinese.contains("舊方案與修改要求已保留"))
        XCTAssertTrue(chinese.contains("先按原方案完成一輪"))
        XCTAssertTrue(english.contains("Nothing was sent") && english.contains("previous plan and request were kept"))
        XCTAssertTrue(english.contains("finish a round as planned"))
        XCTAssertFalse(english.contains("省略背景"))
    }

    func testReviewFailureDetailsPreserveVerbatimOutputOnlyDuringReview() {
        var task = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
        task.status = .failed
        let raw = "  [review](https://example.invalid) 🫖\r\n" + String(repeating: "未通過", count: 2_000) + "  "
        for language in [InterfaceLanguage.zhTW, .english] {
            let reason = ArchiveText.reviewFailed.text(in: language)
            task.failedAt = .reviewing
            task.error = reason + "\n" + raw
            XCTAssertEqual(ProjectPresentation.taskFailure(task).summary, reason)
            XCTAssertEqual(ProjectPresentation.taskFailure(task).detail, raw)
            task.error = reason + "\n"
            XCTAssertNil(ProjectPresentation.taskFailure(task).detail)
            task.error = reason
            XCTAssertNil(ProjectPresentation.taskFailure(task).detail)
        }
        task.failedAt = .running
        task.error = "disk full\nretry later"
        XCTAssertEqual(ProjectPresentation.taskFailure(task).summary, task.error)
        XCTAssertNil(ProjectPresentation.taskFailure(task).detail)
    }

    func testDeletionRecoveryKeepsTheWarningAndCopyLocationInBothLanguages() {
        let copies = URL(fileURLWithPath: "/fixture/茶 data")
        let issue = ProjectReport.restoringDeletionFailed(copies: copies, cause: failure)
        XCTAssertEqual(zh.report(issue), "專案紀錄未能寫回磁碟，請勿結束 App。副本位置: /fixture/茶 data · disk full")
        XCTAssertEqual(en.report(issue), "The project record could not be restored on disk. Keep the app open. Copy location: /fixture/茶 data · disk full")
        XCTAssertEqual(zh.report(.movingCopiesFailed(failure)), "專案副本沒有移到垃圾桶，專案保留: disk full")
        XCTAssertEqual(en.report(.movingCopiesFailed(failure)), "The project's copies could not be moved to the Trash, so the project was kept: disk full")
        XCTAssertEqual(zh.report(.storageUnavailable), "目前無法儲存，已保留專案和副本。")
        XCTAssertEqual(en.report(.locatingCopiesFailed(failure)), "Could not check the project's copies. The project was kept: disk full")
        XCTAssertEqual(en.report(.savingDeletionFailed(failure)), "Could not save the project changes. The copies were kept: disk full")
    }

    func testProjectReportsUseRealLimitsAndKeepUntranslatedFallbacks() {
        XCTAssertEqual(en.report(.invalidMessage(limit: 123)), "Enter a message of 1 to 123 characters.")
        XCTAssertEqual(zh.report(.ownerInputTooLong(limit: 4_000)), "最多可輸入 4,000 字。請縮短後再送出。")
        XCTAssertEqual(en.report(.ownerInputTooLong(limit: 4_000)), "Use at most 4,000 characters. Shorten the text and try again.")
        XCTAssertEqual(zh.report(.invalidTask(limit: 1_234)), "請輸入 1 至 1,234 字的任務內容。")
        XCTAssertEqual(en.report(.invalidSupplement(limit: 12_345)), "Enter a task supplement of 1 to 12,345 characters.")
        XCTAssertEqual(en.report(.missingFolder), "Choose an existing project folder.")
        XCTAssertEqual(en.report(.tooFewMembers), "A project requires at least two enabled members.")
        XCTAssertEqual(en.report(.paused(detail: "offline")), "Project paused: offline")
        XCTAssertEqual(en.report(.waitingForQuota(members: ["Tom", "Pat", "Tom"])),
                       "Project paused. Wait for quota to reset for Pat, Tom, then click Continue.")
        XCTAssertEqual(en.legacy(.proposalTooLong), "The requirements and approved plan are too long together. Shorten them and try again.")
        XCTAssertEqual(zh.report(.missingFolder), "請選擇存在的專案資料夾。")
        XCTAssertEqual(zh.report(.tooFewMembers), "專案至少需要兩位已啟用的成員。")
        XCTAssertEqual(zh.report(.paused(detail: "offline")), "專案工作暫停: offline")
        XCTAssertEqual(zh.report(.waitingForQuota(members: ["Tom", "Pat", "Tom"])),
                       "專案工作暫停：等 Pat、Tom 的額度恢復，再按「接著做」。")
        XCTAssertEqual(zh.report(.unresolvedDisputes), "請逐條裁定每一項異議。")
        XCTAssertEqual(zh.report(.revisionRequired), "請寫下要修改什麼。")
        XCTAssertEqual(zh.report(.noTargetTask), "這位成員目前沒有進行中或待開始的任務。")
        XCTAssertEqual(en.report(.applyFailed(failure)), "Write rejected; check changes and conflicts: disk full")
    }

    func testLegacyReportsKeepTheFailureReasonAndTheReviewWarnings() {
        XCTAssertEqual(en.legacy(.failure(failure)), "disk full")
        XCTAssertEqual(zh.legacy(.cannotSelectLead), "目前階段無法選擇負責人。")
        XCTAssertEqual(zh.legacy(.proposalUnconfirmed(failure)), "方案尚未確認：disk full")
        XCTAssertEqual(zh.legacy(.approvalRequired), "必須先由負責人產生方案並經使用者確認。")
        XCTAssertEqual(en.legacy(.taskRequired), "Enter a task first.")
        XCTAssertEqual(en.legacy(.codexRequired), "Only Codex supports writing in a working copy for now.")
        XCTAssertEqual(en.legacy(.stagingFailed(failure)), "Could not prepare working copy: disk full")
        XCTAssertEqual(zh.legacy(.proposalTooLong), "專案需求與核准方案合計過長，請縮短後重試。")
        XCTAssertEqual(en.legacy(.noChanges), "Finish the task to generate changes first.")
        XCTAssertEqual(en.legacy(.reviewTooLong), "Changes are too large for automatic review.")
        XCTAssertEqual(zh.legacy(.applyFailed(failure)), "拒絕寫入，請檢查差異及衝突: disk full")
    }

    func testProgressSortsRenderedLinesAndKeepsDistinctTasksWithTheSameTitle() {
        let first = ProjectTaskActivity.working(member: "Amy", task: "A")
        let tasks: [UUID: ProjectTaskActivity] = [
            UUID(): .ruling(lead: "A", task: "D"), UUID(): .reviewing(member: "Tess", task: "C"),
            UUID(): .fixing(member: "Pat", task: "B"), UUID(): first, UUID(): first
        ]
        XCTAssertEqual(zh.progress(.tasks(tasks)), """
        Amy 正在做「A」……
        Amy 正在做「A」……
        Pat 正在修正「B」……
        Tess 正在複核「C」……
        負責人 A 正在裁定「D」的複核異議……
        """)
        XCTAssertEqual(zh.progress(.stage(.runningRound(2))), "第 2 輪執行中……")
        XCTAssertEqual(zh.progress(.stage(.reporting(lead: "Tess"))), "Tess 正在整理本輪報告……")
        XCTAssertEqual(zh.progress(.stage(.summarizing(lead: "Amy"))), "Amy 正在寫整段工作總結……")
        XCTAssertEqual(zh.progress(.stage(.answering(member: "Pat"))), "Pat 正在回答……")
    }

    func testRoundAndLegacyNotificationsKeepTheirDifferentBodies() {
        let message = ProjectPresentation(language: .zhTW).notification
        let dispute = message(.dispute(project: "Tea", task: "Review"))
        XCTAssertEqual(dispute.title, "有複核異議等你裁定")
        XCTAssertEqual(dispute.body, "Tea：Review")
        let round = message(.awaitingAcceptance(project: "Tea", round: "Round 1"))
        XCTAssertEqual(round.title, "專案等你驗收")
        XCTAssertEqual(round.body, "Tea：Round 1")
        XCTAssertEqual(message(.awaitingAcceptance(project: "Tea", round: nil)).body, "Tea")
        XCTAssertEqual(message(.completed(project: "Tea")).title, "專案完成")
        XCTAssertEqual(message(.completed(project: "Tea")).body, "Tea")
    }
}
