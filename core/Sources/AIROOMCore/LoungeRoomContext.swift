import Foundation

/// Everything a lounge room uses from outside itself, passed in so tests can use stand-ins.
public struct LoungeRoomServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// The desktop can require a durable message before clearing its editor.
    var confirmManualSends = false
    /// A result for the host, separate from persisted text.
    public var report: @MainActor (RoomReport) -> Void
    /// Inline progress (summaries), or nil when it is done.
    public var progress: @MainActor (RoomProgress?) -> Void
    /// A notification and its unmodified content.
    public var notify: @MainActor (RoomNotice, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL,
                activity: ActivityState,
                report: @escaping @MainActor (RoomReport) -> Void = { _ in },
                progress: @escaping @MainActor (RoomProgress?) -> Void = { _ in },
                notify: @escaping @MainActor (RoomNotice, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.activity = activity
        self.report = report
        self.progress = progress
        self.notify = notify
    }
}

/// What the lounge is doing right now, one thing at a time across every room: the CLI call to
/// cancel, the bubble to settle, and whether the owner stopped it.
@MainActor
final class LoungeRoomContext: SavedStateBacked {
    let state: any SavedStateHolding
    let services: LoungeRoomServices
    var runID: UUID?
    /// The owner pressed Stop: what is running winds down and nothing follows it.
    var stopped = false
    /// The member bubble currently "thinking", so Stop can settle it at once.
    var placeholder: (room: UUID, entry: UUID)?

    init(state: any SavedStateHolding, services: LoungeRoomServices) {
        self.state = state
        self.services = services
    }

    var running: Bool {
        get { services.activity.roomRunning }
        set { services.activity.roomRunning = newValue }
    }
    var ownerName: String { archive.settings.ownerName }
    func index(of roomID: UUID) -> Int? { archive.rooms.firstIndex(where: { $0.id == roomID }) }

    func presentMembers(in roomIndex: Int) -> [MemberCard] {
        let participants = archive.rooms[roomIndex].participants
        return archive.members.filter { $0.enabled && participants.contains($0.agent) }
            .sorted { participants.firstIndex(of: $0.agent)! < participants.firstIndex(of: $1.agent)! }
    }

    /// Stops the running turn and settles its bubble at once.
    func stop() {
        stopped = true
        if let id = runID { _ = services.runner.cancel(id: id) }
        // Don't leave a bubble spinning while the CLI winds down.
        if let pending = placeholder {
            archive.finishRoomReply(roomID: pending.room, entryID: pending.entry, text: SystemNote.replyStopped.text(), delivery: .interrupted)
            placeholder = nil
            persist()
        }
    }
}
