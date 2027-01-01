import Foundation

/// Rejections and results of the multi-member flow. An absent report clears
/// the current status. A failed task's detail can also be part of its saved record.
public enum ProjectReport: Sendable {
    case retainedPreparations([URL])
    case missingFolder
    case tooFewMembers
    case invalidMessage(limit: Int)
    case paused(detail: String)
    case waitingForQuota(members: Set<String>)
    case unresolvedDisputes
    case applyFailed(any Error)
    case revisionRequired
    case ownerInputTooLong(limit: Int)
    case invalidTask(limit: Int)
    case invalidSupplement(limit: Int)
    case noTargetTask
    /// A task, a requirement or a handover came while the lead rewrites the plan it would belong to.
    case planInRevision
    /// The owner accepts a round in which something is still to be done: it goes back to work first.
    case openTasks
    case questionFailed(detail: String)
    case noOpenRound
    case storageUnavailable
    #if os(Windows)
    /// The project files changed before the archive could record acceptance.
    case acceptanceNotSaved(lastRound: Bool)
    #endif
    case locatingCopiesFailed(any Error)
    case savingDeletionFailed(any Error)
    case restoringDeletionFailed(copies: URL, cause: any Error)
    case movingCopiesFailed(any Error)
}

public enum LegacyProjectReport: Sendable {
    case failure(any Error)
    case cannotSelectLead
    case proposalUnconfirmed(any Error)
    case approvalRequired
    case invalidProject
    case taskRequired
    case codexRequired
    case stagingFailed(any Error)
    case proposalTooLong
    case noChanges
    case reviewTooLong
    case applyFailed(any Error)
}

public enum ProjectNotice: Equatable, Sendable {
    case planReady(project: String)
    case dispute(project: String, task: String)
    case awaitingAcceptance(project: String, round: String?)
    case completed(project: String)
    case quotaExhausted(member: String, project: String)
    case quotaRecovered(member: String, project: String)
}

/// A job can be interrupted while its call is pending. The quota record must
/// identify the stage at failure time, even if the owner has since requested a pause.
public enum ProjectStage: Equatable, Sendable {
    case planning(lead: String)
    case runningRound(Int)
    case pauseRequested
    case reporting(lead: String)
    case summarizing(lead: String)
    case answering(member: String)

    /// Existing FlowQuotaWait.stage values are saved as text. Keep that format
    /// independent of the display of concurrent tasks and future UI translations.
    package var quotaLabel: String {
        switch self {
        case .planning(let lead): "\(lead) 正在寫方案……"
        case .runningRound(let number): "第 \(number) 輪執行中……"
        case .pauseRequested: "目前的任務做完後就暫停，不再派新任務。"
        case .reporting(let lead): "\(lead) 正在整理本輪報告……"
        case .summarizing(let lead): "\(lead) 正在寫整段工作總結……"
        case .answering(let member): "\(member) 正在回答……"
        }
    }
}

public enum ProjectTaskActivity: Equatable, Sendable {
    case working(member: String, task: String)
    case fixing(member: String, task: String)
    case reviewing(member: String, task: String)
    case ruling(lead: String, task: String)
}

public enum ProjectProgress: Equatable, Sendable {
    case stage(ProjectStage)
    /// Two simultaneous tasks can have the same title and member.
    case tasks([UUID: ProjectTaskActivity])
}
