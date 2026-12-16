import Combine
import Foundation
import AIROOMCore

@MainActor
final class LoungeStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    let session: LoungeSession
    private var engine: LoungeRoomEngine { session.rooms }
    let imageGeneration: LoungeImageGeneration
    private var sharedChanges: AnyCancellable?

    @Published var roomDraft = ""
    private(set) var draftGeneration = 0
    @Published private(set) var selectedRoomID: UUID?
    @Published var roomTarget: MemberID?
    /// Pending lounge question the human is answering with the next message.
    @Published var answeringQuestionID: UUID?
    /// Inline lounge progress (summaries etc.), shown without a modal alert.
    @Published var loungeActivity: String?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus, runner: any CLIRunning,
         workspace: URL, notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        var showProgress: (String?) -> Void = { _ in }
        let state = archiveStore.state
        // A restored archive can change the interface language during this session.
        func presentation() -> RoomPresentation { RoomPresentation(language: state.archive.settings.language) }
        session = LoungeSession(state: state, services: LoungeRoomServices(
            runner: runner, workspace: workspace,
            activity: activity.state,
            report: { status.message = presentation().text($0) },
            progress: { showProgress($0.map(presentation().progress)) },
            notify: { notify(presentation().title($0), $1) }))
        imageGeneration = LoungeImageGeneration(engine: session.images)
        selectedRoomID = archiveStore.archive.rooms.first?.id
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        showProgress = { [weak self] in self?.loungeActivity = $0 }
    }

    private var archive: SavedState { archiveStore.archive }
    var storageAvailable: Bool { archiveStore.storageAvailable }

    var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    var roomRunning: Bool { activity.roomRunning }
    var liveActive: Bool { activity.liveActive }
    var language: InterfaceLanguage { archive.settings.language }
    var members: [MemberCard] { archive.members }
    var memberIDs: [MemberID] { members.map(\.agent) }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }

    private func persist() { archiveStore.persist() }

    func selectInitialRoom() {
        selectedRoomID = archive.rooms.first(where: \.isLounge)?.id
    }

    // End the old editor session even if both drafts are empty or a room ID is reused.
    private func replaceDraft(with value: String = "") {
        draftGeneration += 1
        roomDraft = value
    }

    func reloadAfterRestore() {
        selectInitialRoom()
        roomTarget = nil
        replaceDraft()
        answeringQuestionID = nil
    }

    private var activeRoomIndex: Int? {
        if let selectedRoomID {
            return archive.rooms.firstIndex(where: { $0.id == selectedRoomID })
        }
        return archive.rooms.firstIndex(where: \.isLounge)
    }

    /// Lounge topics only; roundtable deliberation rooms live under the roundtable.
    var loungeRooms: [TeamRoom] { archive.rooms.filter(\.isLounge) }

    var activeRoom: TeamRoom? { activeRoomIndex.map { archive.rooms[$0] } }

    func roomEntries() -> [RoomEntry] { activeRoom?.entries ?? [] }

    private var activeRoomID: UUID? { activeRoomIndex.map { archive.rooms[$0].id } }

    /// Only a local action without a target uses the selection. The engine checks
    /// that an explicit ID still exists before it changes a room or starts work.
    private func roomID(_ roomID: UUID?) -> UUID? {
        roomID ?? activeRoomID
    }

    /// New topic. By default the previous topic's summary is carried over so
    /// members need not start from scratch ("不再延續" opens it blank).
    func createRoom(carryOver: Bool = true) {
        guard let id = engine.createRoom(after: activeRoom?.id, carryOver: carryOver) else { return }
        selectedRoomID = id
        roomTarget = nil
        replaceDraft()
        answeringQuestionID = nil
    }

    func selectRoom(_ id: UUID) {
        // Only lounge topics: the live show and roundtables have their own pages.
        guard !roomRunning, archive.rooms.contains(where: { $0.id == id && $0.isLounge }) else { return }
        selectedRoomID = id
        roomTarget = nil
        replaceDraft()
        answeringQuestionID = nil
    }

    func sendToRoom() {
        guard let room = activeRoom,
              engine.send(roomDraft, to: room.id, target: roomTarget, answering: answeringQuestionID) else { return }
        replaceDraft()
        answeringQuestionID = nil
    }

    // MARK: Lounge controls
    func setLoungeStyle(_ style: LoungeStyle) {
        guard let id = activeRoomID else { return }
        engine.setStyle(style, in: id)
    }

    func setLoungeOption(handRaise: Bool? = nil, hostPick: Bool? = nil) {
        guard let id = activeRoomID else { return }
        engine.setOption(handRaise: handRaise, hostPick: hostPick, in: id)
    }

    /// Resume a paused chat or meeting without a new human message.
    func continueLounge(in roomID: UUID? = nil) {
        guard let id = self.roomID(roomID) else { return }
        engine.resume(id)
    }

    /// Host picks who adds something after hands went up (nil = nobody).
    func pickHand(_ agent: MemberID?, in roomID: UUID? = nil) {
        guard let id = self.roomID(roomID) else { return }
        engine.pickHand(agent, in: id)
    }

    func answerQuestion(_ question: LoungeQuestion) {
        answeringQuestionID = question.id
        let name = archive.members.first(where: { $0.agent == question.from })?.name ?? question.from.rawValue
        if !roomDraft.hasPrefix("@") { replaceDraft(with: "@\(name) " + roomDraft) }
    }

    func dismissQuestion(_ id: UUID) {
        guard let room = activeRoom, room.lounge.questions.contains(where: { $0.id == id }) else { return }
        if answeringQuestionID == id { answeringQuestionID = nil }
        engine.dismissQuestion(id, in: room.id)
    }

    /// Ends the meeting: one member writes conclusions, disagreements and next steps.
    func writeMinutes(by agent: MemberID, in roomID: UUID? = nil) {
        guard let id = self.roomID(roomID) else { return }
        engine.writeMinutes(by: agent, in: id)
    }

    /// Compress context: a member summarises the topic; later prompts use the
    /// summary plus newer messages. The original messages are kept.
    func compressRoom() {
        guard let room = activeRoom else { return }
        engine.compress(room.id)
    }

    func clearRoom() {
        guard let id = activeRoomID, engine.clear(id) else { return }
        answeringQuestionID = nil
    }

    func roomMarkdown() -> String { activeRoom.map { LoungeEngine.markdown(room: $0) } ?? "" }

    func stopRoom() { session.stop() }

    func setRoomParticipant(_ agent: MemberID, included: Bool) {
        guard let id = activeRoomID, engine.setParticipant(agent, included: included, in: id) else { return }
        if !included && roomTarget == agent { roomTarget = nil }
    }

    // MARK: Daily opening and member chat

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    func handleWindowOpened(now: Date) { engine.windowOpened(now: now) }

    var canGenerateImage: Bool { session.images.availableMember(in: activeRoom) != nil }

    @discardableResult
    func generateImage(request: String, references: [LoungeImageReference], target: Int? = nil) -> Bool {
        guard target == nil || target == draftGeneration else { return false }
        return session.generateImage(request: request, references: references, in: activeRoomID) {
            replaceDraft()
        }
    }
}
