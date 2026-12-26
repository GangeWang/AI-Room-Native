import AIROOMCore
import AIROOMIdentity
import Foundation

/// The lounge topic in front, the others to switch to, and what is being written. The client may
/// open it with any key: it always shows the room in front, and `lounge.open` brings another there.
@MainActor
final class LoungePage: HostPage {
    private let host: WorkstationHost
    private let door: LoungeDoor
    private let entries: LoungeEntries
    private let pictures: LoungePictures
    private let draft = LoungeDraft()
    private var progress: RoomProgress?

    init(host: WorkstationHost, reports: HostReports) {
        self.host = host
        door = LoungeDoor(host: host, reports: reports)
        entries = LoungeEntries(host: host)
        pictures = LoungePictures(door: door, draft: draft)
        reports.listen { [weak self] in if case .roomProgress(let now) = $0 { self?.progress = now } }
    }

    struct Topic: Encodable, Equatable, Identifiable { let id: UUID, title: String }
    struct Room: Encodable, Equatable {
        let id: UUID, title: String, style: LoungeStyle, handRaise: Bool, hostPick: Bool
        let phase: LoungePhase, reason: String?
        /// A meeting has begun, so minutes can be written.
        let hasMeeting: Bool
    }
    struct Member: Encodable, Equatable { let look: MemberLook, isBusy: Bool, isEnabled: Bool, isPresent: Bool }
    struct Question: Encodable, Equatable, Identifiable { let id: UUID, agent: MemberID, name: String, text: String }
    struct Hand: Encodable, Equatable { let agent: MemberID, want: Int, why: String, canAdd: Bool }
    /// How much of the topic the next member reads.
    struct Shared: Encodable, Equatable { let included: Int, total: Int, omitted: Int }

    private struct New: Decodable { let carryOver: Bool }
    private struct Style: Decodable { let room: UUID, style: LoungeStyle }
    private struct Options: Decodable { let room: UUID, handRaise: Bool?, hostPick: Bool? }
    private struct Presence: Decodable { let room: UUID, agent: MemberID, isPresent: Bool }
    private struct Someone: Decodable { let room: UUID, agent: MemberID }
    private struct Anyone: Decodable { let room: UUID, agent: MemberID? }
    private struct Asked: Decodable { let room: UUID, question: UUID }
    private struct Edit: Decodable { let room: UUID, text: String, edit: Int }
    private struct Copy: Decodable { let room: UUID, path: String }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("lounge") { [self] _ in content() }
        let changed = { [views] in views.changed() }
        addTopics(to: commands)
        addTalk(to: commands, changed: changed)
        addWriting(to: commands, changed: changed)
        pictures.add(to: commands, changed: changed)
        // The owner is back at the window: the first time each day a member may greet.
        commands.on("lounge.windowOpened") { [host] (_: Nothing) in
            if host.isLoaded, host.unverifiedCopy == nil { host.lounge.windowOpened(now: host.now()) }
        }
    }

    // MARK: Topics

    private func addTopics(to commands: HostCommands) {
        commands.on("lounge.open") { [self] (with: LoungeDoor.Room) in
            let room = try door.room(with.room)
            guard room.id != host.activeRoom?.id else { return }
            try door.isIdle()
            host.selectRoom(room.id)
        }
        commands.on("lounge.newTopic") { [self] (with: New) in
            try door.canSave()
            try door.isIdle()
            var made: UUID?
            try door.carryOut { made = host.createRoom(carryOver: with.carryOver) }
            guard made != nil else { throw door.refusal(.closed) }
        }
        commands.on("lounge.clear") { [self] (with: LoungeDoor.Room) in
            let room = try door.room(with.room)
            try door.canEdit()
            try door.isIdle()
            guard host.lounge.clear(room.id) else { throw door.refusal(.closed) }
        }
        commands.on("lounge.compress") { [self] (with: LoungeDoor.Room) in
            let room = try door.room(with.room)
            try door.start(orElse: .nothingToSummarize) { host.lounge.compress(room.id) }
        }
        commands.on("lounge.export") { [self] (with: Copy) in
            try door.canSave()
            let room = try door.room(with.room)
            do { try entries.markdown(of: room).write(to: URL(fileURLWithPath: with.path), atomically: true, encoding: .utf8) }
            catch { throw HostError("failed", door.words.roomFailure(error)) }
        }
    }

    // MARK: Who talks and how

    private func addTalk(to commands: HostCommands, changed: @escaping () -> Void) {
        commands.on("lounge.setStyle") { [self] (with: Style) in
            let room = try door.room(with.room)
            try door.canEdit()
            try door.isIdle()
            host.lounge.setStyle(with.style, in: room.id)
        }
        commands.on("lounge.setOptions") { [self] (with: Options) in
            let room = try door.room(with.room)
            try door.canEdit()
            host.lounge.setOption(handRaise: with.handRaise, hostPick: with.hostPick, in: room.id)
        }
        commands.on("lounge.setPresent") { [self] (with: Presence) in
            let room = try door.room(with.room)
            guard host.enabledMemberIDs.contains(with.agent) else { throw HostError("noSuchMember") }
            try door.canEdit()
            try door.isIdle()
            // Adding someone who is there already would only change the order of speaking.
            guard room.participants.contains(with.agent) != with.isPresent else { return }
            guard host.lounge.setParticipant(with.agent, included: with.isPresent, in: room.id) else { throw door.refusal(.closed) }
        }
        commands.on("lounge.stop") { [self] (_: Nothing) in
            guard host.roomRunning else { throw door.refusal(.notRunning) }
            host.loungeSession.stop()
        }
        commands.on("lounge.resume") { [self] (with: LoungeDoor.Room) in
            let room = try door.room(with.room)
            try door.canSave()
            try door.isIdle()
            guard room.lounge.phase == .paused else { throw door.refusal(.notPaused) }
            try door.carryOut { host.lounge.resume(room.id) }
        }
        commands.on("lounge.pickHand") { [self] (with: Anyone) in
            let room = try door.room(with.room)
            try door.canSave()
            try door.isIdle()
            guard room.lounge.phase == .awaitingHost else { throw door.refusal(.notChoosing) }
            if let agent = with.agent, !hands(of: room).contains(where: { $0.agent == agent && $0.canAdd }) { throw door.refusal(.notChoosing) }
            try door.carryOut { host.lounge.pickHand(with.agent, in: room.id) }
        }
        commands.on("lounge.writeMinutes") { [self] (with: Someone) in
            let room = try door.room(with.room)
            try door.start(orElse: .noMembers) { host.lounge.writeMinutes(by: with.agent, in: room.id) }
        }
        commands.on("lounge.skipQuestion") { [self] (with: Asked) in
            let room = try door.room(with.room)
            try door.canEdit()
            guard room.lounge.pendingQuestions.contains(where: { $0.id == with.question }) else { throw door.refusal(.answered) }
            host.lounge.dismissQuestion(with.question, in: room.id)
        }
    }

    // MARK: Writing

    private func addWriting(to commands: HostCommands, changed: @escaping () -> Void) {
        commands.on("lounge.draft") { [self] (with: Edit) in
            draft.type(with.text, edit: with.edit, in: try door.room(with.room).id)
            changed()
        }
        commands.on("lounge.setTarget") { [self] (with: Anyone) in
            try door.canSave()
            let room = try door.room(with.room)
            if let agent = with.agent, !room.participants.contains(agent) || !host.enabledMemberIDs.contains(agent) {
                throw HostError("noSuchMember")
            }
            draft.choose(with.agent, in: room.id)
            changed()
        }
        commands.on("lounge.answerQuestion") { [self] (with: Asked) in
            let room = try door.room(with.room)
            try door.canEdit()
            guard let question = room.lounge.pendingQuestions.first(where: { $0.id == with.question }) else { throw door.refusal(.answered) }
            draft.answer(question, by: host.member(question.from)?.name ?? question.from.rawValue, in: room.id)
            changed()
        }
        commands.on("lounge.send") { [self] (with: LoungeDoor.Room) in
            let room = try door.room(with.room)
            try door.canSave()
            guard !host.activity.liveActive else { throw door.refusal(.live) }
            let text = draft.text(in: room.id)
            guard !text.allSatisfy(\.isWhitespace) else { throw door.refusal(.nothingToSend) }
            var isSent = false
            try door.carryOut {
                isSent = host.lounge.send(text, to: room.id, target: draft.target(in: room, of: host.enabledMemberIDs), answering: draft.answering(in: room))
            }
            guard isSent else { throw door.refusal(.notSent) }
            draft.clear(in: room.id)
            changed()
        }
    }

    // MARK: What it shows

    /// Raised hands, while the owner is to see them, in the members' own order.
    private func hands(of room: TeamRoom) -> [Hand] {
        let lounge = room.lounge
        guard [.raising, .awaitingHost].contains(lounge.phase) else { return [] }
        return host.archive.members.compactMap { card in
            lounge.hands[card.agent.rawValue].map { vote in
                Hand(agent: card.agent, want: vote.want, why: door.words.handReason(vote),
                     canAdd: lounge.phase == .awaitingHost && vote.want > 0 && !lounge.supplemented.contains(card.agent))
            }
        }
    }

    private func content() -> ViewContent {
        let words = door.words, room = host.activeRoom, enabled = host.enabledMemberIDs
        let members = host.archive.members.map { card in
            Member(look: MemberLook(card), isBusy: host.isBusy(card.agent), isEnabled: enabled.contains(card.agent),
                   isPresent: room?.participants.contains(card.agent) ?? false)
        }
        let context = RoomPromptBuilder.snapshot(room: room ?? TeamRoom(), language: words.language)
        return ViewContent(values: [
            "room": room.map {
                Room(id: $0.id, title: words.roomTitle($0), style: $0.lounge.style, handRaise: $0.lounge.handRaise, hostPick: $0.lounge.hostPick,
                     phase: $0.lounge.phase, reason: $0.lounge.reason.map(words.waitingReason),
                     hasMeeting: $0.lounge.style == .meeting && $0.lounge.meetingStartEntryID != nil)
            },
            "canEdit": host.storage.canEdit, "canSave": host.storage.canPersist,
            "isRunning": host.roomRunning, "isLive": host.activity.liveActive, "activity": progress.map(words.roomProgress),
            "shared": Shared(included: context.includedCount, total: room?.entries.count ?? 0, omitted: context.omittedEntries),
            "draft": room.map { draft.known(in: $0, of: enabled) },
            "canDraw": host.storage.canPersist && pictures.canDraw(in: room), "referenceLimit": LoungeImageReference.limit
        ], lists: [
            "topics": ViewContent.list(host.archive.rooms.filter(\.isLounge).map { Topic(id: $0.id, title: words.roomTitle($0)) }),
            "members": members.map { ViewContent.Entry($0.look.id.rawValue, $0) },
            "entries": ViewContent.list(room.map(entries.rows) ?? []),
            // More than four would push the editor away.
            "questions": ViewContent.list((room?.lounge.pendingQuestions ?? []).suffix(4).map { asked in
                Question(id: asked.id, agent: asked.from, name: host.member(asked.from)?.name ?? asked.from.rawValue, text: asked.text)
            }),
            "hands": (room.map(hands) ?? []).map { ViewContent.Entry($0.agent.rawValue, $0) }
        ])
    }
}
