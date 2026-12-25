import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// What every call on a lounge room or a schedule checks first. The core ignores a call that
/// does not fit the moment; the client would take that for success, so here it is refused.
@MainActor
struct LoungeDoor {
    struct Room: Decodable { let room: UUID }

    enum Refusal: String {
        case running, live, notRunning, notPaused, notChoosing, answered, noMembers, nothingToSummarize
        case cannotDraw, badRequest, tooManyReferences, noSuchPicture
    }

    let host: WorkstationHost
    let reports: HostReports
    var words: HostWords { HostWords(host) }

    func refusal(_ why: Refusal) -> HostError { HostError(why.rawValue, words.loungeRefusal(why)) }
    /// The desk already has words for what is the same everywhere.
    func refusal(_ why: DeskDoor.Refusal) -> HostError { HostError(why.rawValue, words.deskRefusal(why)) }

    func canEdit() throws {
        guard host.isLoaded, host.unverifiedCopy == nil, host.storage != .unavailable else { throw refusal(.closed) }
    }
    /// Whatever starts a member needs the encrypted store.
    func canSave() throws {
        try canEdit()
        guard host.storage == .saved else { throw refusal(.notSaved) }
    }
    func isIdle() throws { if host.roomRunning { throw refusal(.running) } }

    func room(_ id: UUID) throws -> TeamRoom {
        guard let room = host.archive.rooms.first(where: { $0.id == id && $0.isLounge }) else { throw HostError("noSuchRoom") }
        return room
    }

    /// Runs one of the core's actions. What it reports as a problem is thrown.
    func carryOut(_ body: () -> Void) throws {
        let words = words
        let said = reports.during(body) { if case .room(let report) = $0 { words.roomNotice(report) } else { nil } }
        let problems = said.filter(\.isProblem).map(\.text)
        guard problems.isEmpty else { throw HostError("failed", problems.joined(separator: "\n")) }
    }

    /// Runs what only starts a member's work. Nothing started: the core found no one or nothing to do.
    func start(orElse why: Refusal, _ body: () -> Void) throws {
        try canSave()
        try isIdle()
        try carryOut(body)
        guard host.roomRunning else { throw refusal(why) }
    }
}

extension HostWords {
    func roomNotice(_ report: RoomReport) -> HostNotice {
        let isReminder = if case .reminder = report { true } else { false }
        return HostNotice(text: RoomPresentation(language: language).text(report), isProblem: !isReminder)
    }

    func roomFailure(_ error: any Error) -> String { RoomPresentation(language: language).failure(error) }
    func roomProgress(_ progress: RoomProgress) -> String { RoomPresentation(language: language).progress(progress) }
    func roomTitle(_ room: TeamRoom) -> String { NamePresentation(language: language).room(room.title) }
    func waitingReason(_ saved: String) -> String { SystemNotePresentation(language: language).waitingReason(saved) }
    func scheduleOutcome(_ saved: String) -> String { SystemNotePresentation(language: language).scheduleOutcome(saved) }
    /// A vote without a hand carries the app's own note; the reason for a hand is the member's.
    func handReason(_ vote: HandVote) -> String { vote.want == 0 ? RoomPresentation(language: language).failure(vote.why) : vote.why }

    /// Only seen when the page was a moment behind; it does not offer what cannot be done.
    func loungeRefusal(_ why: LoungeDoor.Refusal) -> String {
        switch why {
        case .running: pick("成員正在發言。等這一輪結束，或先按停止。", "Members are talking. Wait for this round to finish, or stop it first.")
        case .live: pick("直播進行中，這個動作要等直播結束。", "A live show is on. This has to wait until it ends.")
        case .notRunning: pick("現在沒有成員在發言。", "Nobody is talking right now.")
        case .notPaused: pick("這個話題沒有暫停。", "This topic is not paused.")
        case .notChoosing: pick("現在沒有等你點名的舉手。", "No raised hand is waiting for your pick right now.")
        case .answered: pick("這個問題已經回答或略過了。", "This question was already answered or skipped.")
        case .noMembers: pick("這個話題沒有可以整理的在場成員。", "No member present in this topic can do this.")
        case .nothingToSummarize: pick("這個話題還沒有可以壓縮的內容，或沒有啟用的成員。", "This topic has nothing to compress yet, or no member is enabled.")
        case .cannotDraw: pick("需要 Codex 在場，且目前沒有成員正在發言", "Needs Codex in the room and nobody speaking")
        case .badRequest: pick("請寫下要畫什麼，最多 4,000 字。", "Say what to draw, in at most 4,000 characters.")
        case .tooManyReferences: pick("參考圖最多 \(LoungeImageReference.limit) 張。", "At most \(LoungeImageReference.limit) reference pictures.")
        case .noSuchPicture: pick("這張圖片已經不在了，或讀不出來。", "This picture is gone or cannot be read.")
        }
    }
}
