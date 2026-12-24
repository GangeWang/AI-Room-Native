import Foundation

/// Has a member write down what a room talked about: the minutes that end a meeting, and the
/// summary that later prompts (or the next topic) use in place of older messages.
@MainActor
final class LoungeRecordKeeper: SavedStateBacked {
    private let context: LoungeRoomContext
    var state: any SavedStateHolding { context.state }

    init(context: LoungeRoomContext) { self.context = context }

    /// Ends the meeting: one member writes conclusions, disagreements and next steps.
    func writeMinutes(by agent: MemberID, in roomID: UUID) {
        guard state.storageAvailable, !context.running, let index = context.index(of: roomID),
              let member = context.presentMembers(in: index).first(where: { $0.agent == agent }) else { return }
        let attendees = context.presentMembers(in: index)
        let prompt = LoungeEngine.minutesPrompt(room: archive.rooms[index], state: archive.rooms[index].lounge,
                                                attendees: attendees, ownerName: context.ownerName, language: archive.settings.language)
        archive.rooms[index].lounge.phase = .summarizing
        archive.rooms[index].lounge.reason = nil
        let entryID = UUID(), runID = UUID()
        let progress = ReplyProgress()
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: agent,
            displayName: member.name, body: SystemNote.preparingMinutes.text(), delivery: .inProgress, isMinutes: true))
        context.running = true
        context.stopped = false
        context.runID = runID
        persist()
        let settings = archive.settings
        Task { [self] in
            defer { context.runID = nil; context.running = false; persist() }
            do {
                let text = try await context.services.runner.runDetailed(id: runID, agent: agent, prompt: prompt, settings: settings,
                                                                         fallbackWorkspace: context.services.workspace, access: .readOnly,
                                                                         options: CLIRunOptions()) { [weak self] output in
                    Task { @MainActor [weak self] in
                        self?.archive.updateRoomReply(roomID: roomID, entryID: entryID, text: output, progress: progress)
                    }
                }.text
                archive.finishRoomReply(roomID: roomID, entryID: entryID, text: text, delivery: .completed)
                if let current = context.index(of: roomID) {
                    archive.rooms[current].lounge.phase = .idle
                    archive.rooms[current].lounge.meetingStartEntryID = nil
                    archive.rooms[current].lounge.reason = SystemNote.meetingEnded.text()
                    // A roundtable's minutes become its conclusion, awaiting confirmation.
                    if let topicID = archive.rooms[current].roundtableID {
                        archive.finishRoundtableMinutes(topicID, text: text)
                    }
                }
                context.services.notify(.minutesReady, text)
            } catch {
                archive.finishRoomReply(roomID: roomID, entryID: entryID, text: SystemNote.replyUnconfirmed.text(error.localizedDescription),
                                        delivery: context.stopped ? .interrupted : .failed)
                if let current = context.index(of: roomID) {
                    archive.rooms[current].lounge.phase = .waitingUser
                }
            }
        }
    }

    /// A member summarises the topic. The original messages are kept.
    func summarize(_ roomID: UUID, carryInto target: UUID?) {
        guard state.storageAvailable, !context.running, let index = context.index(of: roomID),
              let member = archive.members.first(where: { $0.enabled && archive.rooms[index].participants.contains($0.agent) })
                ?? archive.members.first(where: \.enabled),
              let last = archive.rooms[index].entries.last(where: { $0.delivery == .completed && $0.speaker != .system }) else { return }
        let prompt = LoungeEngine.summaryPrompt(room: archive.rooms[index], language: archive.settings.language)
        let runID = UUID()
        context.running = true
        context.stopped = false
        context.runID = runID
        context.services.progress(target == nil ? .compressingContext : .summarizingPreviousTopic)
        let settings = archive.settings
        Task {
            defer { context.runID = nil; context.running = false; context.services.progress(nil); persist() }
            do {
                let summary = try await context.services.runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                                                                            fallbackWorkspace: context.services.workspace, access: .readOnly,
                                                                            options: CLIRunOptions(), onUpdate: { _ in }).text
                guard !context.stopped, let current = context.index(of: roomID) else { return }
                archive.rooms[current].summary = String(summary.prefix(5_000))
                archive.rooms[current].summaryThroughEntryID = last.id
                if let target { setCarriedSummary(target, summary) }
                else {
                    archive.rooms[current].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM",
                        body: SystemNote.contextCompressed.text()))
                }
            } catch {
                context.services.report(.summaryFailed(error))
            }
        }
    }

    func setCarriedSummary(_ roomID: UUID, _ summary: String) {
        guard let index = context.index(of: roomID) else { return }
        archive.rooms[index].carriedSummary = String(summary.prefix(5_000))
        archive.rooms[index].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM",
            body: SystemNote.summaryCarried.text()))
        persist()
    }
}
