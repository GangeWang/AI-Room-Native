import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class CommandPresentationTests: XCTestCase {
    func testCommandAlertsKeepTheirOwnLanguageAndArgumentOrder() {
        let error = CommandWorktreeError.noCommits("Tea")
        let cases: [(CommandNotice.Kind, String, String, String)] = [
            (.approvalRequired(path: "茶/a"), "指揮室有一張核准卡", "A command room needs your approval", "茶/a"),
            (.commanderStopped(room: "Tea"), "指揮官停下來了", "The commander stopped", "Tea"),
            (.resumeFailed(detail: "offline"), "指揮官無法繼續", "The commander could not continue", "offline"),
            (.budgetExhausted(room: "Tea"), "指揮室預算用完了", "The command room's budget is used up", "Tea"),
            (.question("Tea?"), "指揮官有問題要問你", "The commander has a question", "Tea?"),
            (.reportedDone(room: "Tea"), "指揮室回報完成", "The command room reports done", "Tea"),
        ]
        for (kind, chinese, english, body) in cases {
            for language in [InterfaceLanguage.zhTW, .english] {
                let message = CommandNotice(kind: kind, language: language).message
                XCTAssertEqual(message.title, language == .english ? english : chinese)
                XCTAssertEqual(message.body, body)
            }
        }
        let paused = CommandNotice.Kind.paused(error)
        XCTAssertEqual(CommandNotice(kind: paused, language: .zhTW).message.title, "指揮室暫停了")
        XCTAssertEqual(CommandNotice(kind: paused, language: .zhTW).message.body, error.localizedDescription)
        XCTAssertEqual(CommandNotice(kind: paused, language: .english).message.title, "The command room paused")
        XCTAssertEqual(CommandNotice(kind: paused, language: .english).message.body,
                       "“Tea” is a git repository with no commits yet, so no branch can be created. Commit once first.")
    }

    func testUnclaimedFileOrderAndHandBackURLFallback() {
        let files = CommandNotice.Kind.unclaimedFiles(["c/茶", "a"])
        let zh = CommandNotice(kind: files, language: .zhTW).message
        let en = CommandNotice(kind: files, language: .english).message
        XCTAssertEqual(zh.title, "有成員改了沒申請的檔案")
        XCTAssertEqual(zh.body, "c/茶、a")
        XCTAssertEqual(en.title, "A member changed files it did not claim")
        XCTAssertEqual(en.body, "c/茶, a")
        for url in [nil, "https://example.invalid/pr/1"] {
            let kind = CommandNotice.Kind.handedBack(branch: "local/tea", pullRequestURL: url)
            let message = CommandNotice(kind: kind, language: .english).message
            XCTAssertEqual(message.title, "The branch is handed back")
            XCTAssertEqual(message.body, url ?? "local/tea")
        }
    }

    func testSaveDeliveryAndUpgradeFailuresRetainTheReason() {
        func text(_ failure: CommandRoomIssue.Kind, _ language: InterfaceLanguage = .english) -> String {
            CommandRoomIssue(kind: failure, language: language).displayText
        }
        XCTAssertEqual(text(.saveFailed(detail: "full"), .zhTW), "無法儲存指揮室。 full")
        XCTAssertEqual(text(.saveFailed(detail: "full")), "The command room could not be saved. full")
        XCTAssertEqual(text(.deliveryStopped), "Delivery was stopped.")
        XCTAssertEqual(text(.deliveryStopped, .zhTW), "交回已中止。")
        XCTAssertEqual(text(.delivery(.busy), .zhTW), "這間指揮室正在準備交回，請稍候。")
        XCTAssertEqual(text(.delivery(.notStarted), .zhTW), "這間指揮室還沒開始，沒有分支可以交回。")
        XCTAssertEqual(text(.delivery(.busy)), "This command room is preparing to hand back its branch. Please wait.")
        XCTAssertEqual(text(.delivery(.notStarted)), "This command room has not started. There is no branch to hand back.")
        XCTAssertEqual(text(.upgradeRefused), "No project was created.")
        XCTAssertEqual(text(.upgradeChanged), "The room or its members changed during the upgrade. Review it again.")
        XCTAssertEqual(text(.upgradeStopped), "The upgrade was stopped.")
        XCTAssertEqual(text(.upgradeFailed(detail: "full"), .zhTW), "沒有建立專案。 full")
        XCTAssertEqual(text(.operationFailed(detail: "fixture")), "fixture")
    }
}
