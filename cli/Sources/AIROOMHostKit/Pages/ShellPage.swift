import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// What every page needs: whether the data is open, the language, who is there
/// and what waits for the owner.
struct ShellPage: HostPage {
    let host: WorkstationHost

    struct Member: Encodable, Equatable {
        let look: MemberLook, isBusy: Bool
        /// The member's own line for this part of the day. Empty: nothing special.
        let status: String
        /// Percent left in the tightest window, when it was read a short while ago.
        let quota: Double?, quotaWindow: String?
    }
    struct Project: Encodable, Equatable { let id: UUID, title: String, needsYou: Bool }

    private struct Attachment: Decodable { let id: UUID }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("shell") { _ in
            let attention = AttentionPage.current(host)
            let storage = switch host.storage { case .saved: "saved"; case .memoryOnly: "memoryOnly"; case .unavailable: "unavailable" }
            let backups = BackupPresentation(language: host.archive.settings.language)
            return ViewContent(values: [
                "isLoaded": host.isLoaded, "storage": storage, "loadError": host.storage == .unavailable && host.unverifiedCopy == nil
                    ? host.initialLoadError.map(HostWords(host).archiveFailure) : nil,
                "attachmentRepairNotice": backups.attachmentRepairNotice(host.state.pendingAttachmentRepair),
                "language": host.archive.settings.language.rawValue, "ownerName": host.archive.settings.userName,
                "attention": attention.visible.count, "approvals": host.commands.pendingApprovalCount,
                "isLive": host.live.isRunning, "isRunning": host.anythingRunning
            ], lists: [
                "members": members(),
                "projects": host.archive.projectFlows.prefix(8).map { flow in
                    ViewContent.Entry(flow.id.uuidString, Project(id: flow.id, title: flow.title,
                                                                 needsYou: attention.visible.contains { $0.target == .project(flow.id) }))
                }
            ])
        }
        commands.on("stopAll") { (_: Nothing) in host.stopAll() }
        // One picture at a time, whole: at most 8 MB, and the client keeps what it has read.
        commands.onAsk("attachment.read") { (with: Attachment) in
            guard let data = try? host.state.persistence?.loadAttachment(id: with.id) else { throw HostError("noSuchAttachment") }
            return data.base64EncodedString()
        }
    }

    private func members() -> [ViewContent.Entry] {
        host.archive.members.filter { $0.enabled && !$0.cardHidden }.map { card in
            let quota = host.quotas.quota(of: card.agent)
            let tightest = quota?.isFresh() == true ? quota?.windows.min { $0.remainingPercent < $1.remainingPercent } : nil
            return ViewContent.Entry(card.agent.rawValue, Member(
                look: MemberLook(card), isBusy: host.isBusy(card.agent), status: MemberLife.status(card) ?? "",
                quota: tightest?.remainingPercent, quotaWindow: tightest.map(QuotaPresentation(language: host.archive.settings.language).label)))
        }
    }
}
