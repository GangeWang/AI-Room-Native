import AIROOMCore
import AIROOMPresentation
import AIROOMWording
import Foundation

/// Words of the project pages. Whatever the core reports or has saved is put into words by the
/// types the Mac app uses; only the refusals at the end are the host's own.
extension HostWords {
    var projects: ProjectPresentation { ProjectPresentation(language: language) }
    var projectLabels: ProjectLabels { ProjectLabels(language: language) }
    var projectNames: NamePresentation { NamePresentation(language: language) }

    func project(_ report: ProjectReport) -> String { projects.report(report) }
    func olderProject(_ report: LegacyProjectReport) -> String { projects.legacy(report) }
    func projectRoom(_ report: RoomReport) -> String { RoomPresentation(language: language).text(report) }
    func projectFailure(_ error: any Error) -> String { projects.failure(error) }

    func projectSpeaker(_ entry: RoomEntry) -> String { entry.displayedSpeaker(language: language) }
    func projectReply(_ entry: RoomEntry) -> String { entry.displayedBody(language: language) }
    func projectMessage(_ entry: RoomEntry) -> String {
        ProjectCardPresentation(language: language).text(entry.displayedBody(language: language))
    }
    /// What came with a review that could not be read, without its first line.
    func projectReview(_ task: FlowTask) -> String? { ProjectPresentation.taskFailure(task).detail }
    func leadNote(_ saved: String) -> String { SystemNotePresentation(language: language).leadNote(saved) }

    /// Mac: InterruptedProjectList, the messages after "Discard record".
    func projectDismissal(_ error: any Error) -> String {
        if case ProjectDismissalError.projectRunning = error { return projectRefusal(.running) }
        if (error as? CocoaError)?.code == .fileReadUnknown {
            return pick("紀錄或副本狀態已改變，請重新檢查。", "The record or copies changed. Check again.")
        }
        return pick("無法移除紀錄。", "Could not discard the record.") + " " + projectFailure(error)
    }

    func olderPhase(_ phase: ProjectPhase) -> String { LocalizedUI.phase(phase, language: language) }
    /// The core takes no longer request and says nothing.
    var olderDiscussionLimit: String { pick("討論內容最多 3,000 字。", "The discussion message can have up to 3,000 characters.") }

    /// Only seen when the page was a moment behind; it does not offer what cannot be done.
    func projectRefusal(_ why: ProjectDoor.Refusal) -> String {
        switch why {
        case .noSuchProject: pick("這個專案已經不在了。", "This project is no longer there.")
        case .noSuchMember: pick("這位成員不在這個專案裡。", "This member is not in this project.")
        case .noSuchTask: pick("找不到這項任務。", "This task was not found.")
        case .noSuchFile: pick("沒辦法比較這個檔案，它可能已經不在改動裡。", "This file cannot be compared. It may no longer be among the changes.")
        case .otherStep: pick("專案已經不在這一步了，請看上方的下一步。", "The project has moved on. See the next step at the top.")
        // The Mac app says the same when a recovery record is discarded meanwhile.
        case .running: pick("專案執行中，請稍後再試。", "A project is running. Try again later.")
        case .talking: pick("成員還在討論，等他們說完或先按停止。", "Members are still talking. Wait for them, or stop them first.")
        case .notRunning: pick("現在沒有專案在執行。", "No project is running right now.")
        case .notTalking: pick("現在沒有人在發言。", "Nobody is talking right now.")
        case .onAir: pick("直播中，成員要等直播結束才能在這裡回答。", "A show is on. Members can answer here after it ends.")
        case .nothingWritten: pick("還沒有寫內容。", "Nothing is written yet.")
        case .noOneNamed: pick("訊息裡沒有點名這個專案的成員。", "The message does not name a member of this project.")
        case .leadIsRuling: pick("負責人正在裁定這項異議。", "The lead is ruling on this dispute.")
        case .writingChanged: pick("代寫條件已改變，請重新選擇可代寫的成員。", "The writing options have changed. Choose an available writer again.")
        case .handoffChanged: pick("接手條件已改變，請重新確認任務和接手人選。", "The handoff options have changed. Check the tasks and choose again.")
        case .handoffUnavailable: pick("這位成員目前無法接手，請選擇其他成員或等額度恢復。", "This member cannot take over right now. Choose another member or wait for quota to reset.")
        case .nothingToHandOver: pick("這位成員在這一輪沒有可以交出去的任務。", "This member has no work to hand over in this round.")
        case .alreadyChecking: pick("正在查詢額度。", "The quota is being checked.")
        case .pendingWrite: pick("請先在專案頁處理上次中斷的寫入。", "Resolve the interrupted write on the project page first.")
        case .writeChanged: pick("這份回復確認已失效，請重新檢查紀錄。", "This recovery confirmation expired. Check the record again.")
        case .filesChanged: pick("改動的檔案剛剛變了，還沒有寫入。請再看一次。", "The changed files are not the ones you saw. Nothing was written. Look again.")
        case .notCarriedOut: pick("這個動作現在沒辦法進行。", "This cannot be done right now.")
        }
    }
}
