import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// What the owner can do at the roundtable. The core ignores a call that does not fit the
/// moment; the client would take that for success, so here it is refused with a reason.
@MainActor
struct RoundtableCommands {
    let host: WorkstationHost
    let reports: HostReports
    let select: @MainActor (UUID) -> Void

    private struct Topic: Decodable { let topic: UUID }
    private struct Member: Decodable { let topic: UUID, agent: MemberID }
    private struct Pick: Decodable { let topic: UUID, agent: MemberID? }
    private struct Reveal: Decodable { let topic: UUID, skipPendingReviews: Bool }
    private struct Say: Decodable { let topic: UUID, text: String }
    private struct Handoff: Decodable { let topic: UUID, project: UUID }
    private struct Files: Decodable { let files: [String], count: Int }
    private struct Material: Decodable { let material: String }
    private struct New: Decodable {
        let title: String, kind: String, material: String, files: [String], folder: String
        let members: [MemberID], lead: MemberID, peerReview: Bool
    }
    private struct Checked: Encodable { let accepted: [String], problem: String? }
    private struct Suggestion: Encodable { let folder: String? }
    private struct Opened: Encodable { let topic: UUID }

    private enum Refusal: String {
        case noSuchTopic, busy, notNow, notRunning, noSuchProject
    }

    private var words: HostWords { HostWords(host) }
    private var room: RoomPresentation { RoomPresentation(language: host.archive.settings.language) }
    private var engine: RoundtableEngine { host.roundtable }

    func add(to commands: HostCommands) {
        commands.on("roundtable.show") { (with: Topic) in
            try topic(with.topic)
            select(with.topic)
        }
        commands.onAsk("roundtable.checkFiles") { (with: Files) in try check(with) }
        commands.onAsk("roundtable.folderIn") { (with: Material) in
            Suggestion(folder: RoundtableFlow.mentionedFolders(in: with.material).first { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            })
        }
        commands.onAsk("roundtable.open") { (with: New) in try open(with) }
        commands.on("roundtable.prepare") { (with: Topic) in
            let topic = try idleTopic(with.topic)
            guard [.preparing, .prepared].contains(topic.status), !topic.pendingPreparations.isEmpty else { throw refusal(.notNow) }
            try carryOut { engine.prepare(topic.id) }
        }
        commands.on("roundtable.reveal") { (with: Reveal) in
            let topic = try idleTopic(with.topic)
            guard [.prepared, .reviewing].contains(topic.status), topic.completed >= 1 else { throw refusal(.notNow) }
            try carryOut { engine.reveal(topic.id, skipPendingReviews: with.skipPendingReviews) }
        }
        commands.on("roundtable.recompile") { (with: Topic) in
            let topic = try idleTopic(with.topic)
            try quietRoom()
            guard topic.findingsError != nil, topic.status != .reviewing else { throw refusal(.notNow) }
            try carryOut { engine.recompileFindings(topic.id) }
        }
        commands.on("roundtable.stop") { (_: Nothing) in
            guard engine.isRunning else { throw refusal(.notRunning) }
            engine.stop()
        }
        commands.on("roundtable.stopTalking") { (_: Nothing) in
            guard host.roomRunning else { throw refusal(.notRunning) }
            host.loungeSession.stop()
        }
        commands.on("roundtable.say") { (with: Say) in
            let topic = try topic(with.topic)
            try canWrite()
            try quietRoom()
            guard topic.status == .discussing, topic.roomID != nil else { throw refusal(.notNow) }
            var sent = false
            try carryOut { sent = engine.sendToDeliberation(topic.id, text: with.text) }
            guard sent else { throw refusal(.notNow) }
        }
        commands.on("roundtable.resume") { (with: Topic) in
            let room = try deliberationRoom(with.topic)
            guard room.lounge.phase == .paused else { throw refusal(.notNow) }
            try carryOut { host.lounge.resume(room.id) }
        }
        commands.on("roundtable.pickHand") { (with: Pick) in
            let room = try deliberationRoom(with.topic)
            guard room.lounge.phase == .awaitingHost else { throw refusal(.notNow) }
            if let agent = with.agent {
                guard (room.lounge.hands[agent.rawValue]?.want ?? 0) > 0, !room.lounge.supplemented.contains(agent) else { throw refusal(.notNow) }
            }
            try carryOut { host.lounge.pickHand(with.agent, in: room.id) }
        }
        commands.on("roundtable.adopt") { (with: Member) in
            let topic = try topic(with.topic)
            try host.mustBeEditable()
            guard topic.kind.hasCandidates, topic.submission(with.agent)?.succeeded == true else { throw refusal(.notNow) }
            engine.adoptCandidate(topic.id, agent: with.agent)
        }
        commands.on("roundtable.minutes") { (with: Member) in
            let topic = try topic(with.topic)
            let room = try deliberationRoom(with.topic)
            guard topic.status == .discussing else { throw refusal(.notNow) }
            let before = room.entries.count
            try carryOut { engine.conclude(topic.id, by: with.agent) }
            // The core writes nothing for someone who is not in the meeting.
            guard host.archive.rooms.first(where: { $0.id == room.id })?.entries.count != before else { throw refusal(.notNow) }
        }
        commands.on("roundtable.confirm") { (with: Topic) in
            let topic = try topic(with.topic)
            try host.mustBeEditable()
            guard topic.status == .conclusion, !topic.conclusion.isEmpty else { throw refusal(.notNow) }
            engine.confirmConclusion(topic.id)
        }
        commands.on("roundtable.handoff") { (with: Handoff) in
            let topic = try topic(with.topic)
            try host.mustBeEditable()
            guard host.archive.projectFlows.contains(where: { $0.id == with.project && $0.step != .completed }) else {
                throw refusal(.noSuchProject)
            }
            guard topic.status == .confirmed, topic.handoffProjectID == nil else { throw refusal(.notNow) }
            engine.handoff(topic.id, toFlow: with.project)
        }
        commands.on("roundtable.delete") { (with: Topic) in
            let topic = try topic(with.topic)
            try host.mustBeEditable()
            guard !engine.isRunning else { throw refusal(.busy) }
            if topic.roomID != nil { try quietRoom() }
            guard engine.delete(topic.id) else { throw refusal(.notNow) }
        }
    }

    // MARK: Checks

    private func refusal(_ why: Refusal) -> HostError {
        let text = switch why {
        case .noSuchTopic: words.pick("找不到這個議題。", "This topic is not there any more.")
        case .busy: words.pick("圓桌正在進行，請等這一步結束或按停止。", "The roundtable is working. Wait for this step to finish or click Stop.")
        case .notNow: words.pick("這個議題現在不能做這一步。", "This topic cannot do that right now.")
        case .notRunning: words.pick("現在沒有在進行的工作。", "Nothing is running right now.")
        case .noSuchProject: words.pick("找不到這個進行中的專案。", "That project is not there, or is already finished.")
        }
        return HostError(why.rawValue, text)
    }

    @discardableResult
    private func topic(_ id: UUID) throws -> RoundtableTopic {
        guard let topic = host.archive.roundtableTopics.first(where: { $0.id == id }) else { throw refusal(.noSuchTopic) }
        return topic
    }

    private func canWrite() throws {
        guard host.state.storageAvailable else { throw HostError("closed", words.deskRefusal(.closed)) }
    }

    private func idleTopic(_ id: UUID) throws -> RoundtableTopic {
        let found = try topic(id)
        try canWrite()
        guard !engine.isRunning else { throw refusal(.busy) }
        return found
    }

    private func quietRoom() throws {
        guard !host.roomRunning else { throw HostError("meetingInProgress", room.text(.rejected(.meetingInProgress))) }
    }

    private func deliberationRoom(_ id: UUID) throws -> TeamRoom {
        let topic = try topic(id)
        try canWrite()
        try quietRoom()
        guard let room = host.archive.rooms.first(where: { $0.id == topic.roomID }) else { throw refusal(.notNow) }
        return room
    }

    /// Runs one of the core's actions. What it reports as a problem is thrown.
    private func carryOut(_ body: () -> Void) throws {
        let room = room
        let said = reports.during(body) { if case .room(let report) = $0 { room.text(report) } else { nil } }
        guard said.isEmpty else { throw HostError("failed", said.joined(separator: "\n")) }
    }

    // MARK: A new topic

    private func importer() throws -> AttachmentImporter {
        guard engine.canOpenStoredTopic, let store = host.state.persistence else {
            throw HostError("cannotAttach", words.roundtablePickBlocked)
        }
        return AttachmentImporter(persistence: store)
    }

    /// Looks at files when they are chosen, so that a bad one is said then and not at the start.
    private func check(_ with: Files) throws -> Checked {
        let importer = try importer()
        var accepted: [String] = [], problems: [String] = []
        for path in with.files {
            let result = importer.pickMaterial([URL(fileURLWithPath: path)], existingCount: with.count + accepted.count)
            if !result.files.isEmpty { accepted.append(path) }
            for problem in result.problems.map({ room.failure($0) }) where !problems.contains(problem) { problems.append(problem) }
        }
        return Checked(accepted: accepted, problem: problems.isEmpty ? nil : problems.joined(separator: "\n"))
    }

    private func open(_ new: New) throws -> Opened {
        try canWrite()
        guard !engine.isRunning else { throw refusal(.busy) }
        guard let kind = RoundtableKind(rawValue: new.kind) else { throw HostError.badCall }
        var picked: [PickedMaterial] = []
        if !new.files.isEmpty {
            let result = try importer().pickMaterial(new.files.map { URL(fileURLWithPath: $0) }, existingCount: 0)
            // A file that changed or went since it was chosen is not dropped in silence.
            guard result.problems.isEmpty else {
                throw HostError("failed", result.problems.map { room.failure($0) }.joined(separator: "\n"))
            }
            picked = result.files
        }
        var id: UUID?
        let report = reports.during({
            id = engine.open(title: new.title, kind: kind, material: new.material, attachments: [], folder: new.folder,
                             members: new.members, lead: new.lead, peerReview: new.peerReview, pickedFiles: picked)
        }) { if case .room(let report) = $0 { room.text(report) } else { nil } }
        guard let id else {
            throw HostError("failed", report.isEmpty ? refusal(.notNow).message : report.joined(separator: "\n"))
        }
        select(id)
        return Opened(topic: id)
    }
}

extension HostWords {
    /// `RoundtableStore.pickBlocked` of the Mac app.
    var roundtablePickBlocked: String {
        pick("現在不能附加檔案：存檔無法使用或圓桌正在進行，這次選的檔案沒有加入。",
             "Files can't be attached right now: saving is unavailable or a roundtable is running. The files you picked were not added.")
    }
}
